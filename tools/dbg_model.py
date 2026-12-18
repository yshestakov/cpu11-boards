#!/usr/bin/env python3
"""dbg_model - a Python model of the debug module wb_dbg and of a tiny PDP-11 behind it (docs/wb-dbg.md).

For the tests of the host side and for `cpu11_gdb.py --demo`: it answers the frames of section 2 of the specification on a file descriptor
and implements the register map of section 3 and the stop semantics of section 4.3 for a small instruction set (no model of any real core):

    NOP 000240   BPT 000003   BR 0004xx   BNE 0010xx   BEQ 0014xx   CLR/INC/DEC Rn (0050nn, 0052nn, 0053nn)
    MOV Rs,Rd (01ssdd, mode 0)   MOV #imm,Rn (0127nn)   MOV Rn,@#addr (010n37)   MOV @#addr,Rn (0137nn)
    ADD #imm,Rn (0627nn)   SOB Rn,off (077nxx)

Anything else parks the CPU like a BPT (the model has no trap to 10). The CPU runs in a thread, a few thousand instructions per
millisecond, so a test can send a halt request to a running program.
"""
import os
import select
import threading
import time

import dbg_link as dl

IO_BASE = 0o17600000                                      # 16 bit address of the I/O page + IO_BASE = the 22 bit address


def phys16(addr):
    return addr if addr < 0o160000 else IO_BASE + addr


class DebugModel:
    def __init__(self, ram_size=0o40000, n_cmp=4, batch=200):
        self.ram = bytearray(ram_size)
        self.n_cmp = n_cmp
        self.r = [0] * 6
        self.sp = 0o1000
        self.pc = 0
        self.psw = 0
        self.enable = False
        self.parked = False
        self.reason = dl.REASON_NONE
        self.cmp_hit = 0
        self.hit_addr = 0
        self.timeout_flag = False
        self.cmp_addr = [0] * n_cmp
        self.cmp_ctrl = [0] * n_cmp
        self.mode = "free"                                # free, step, run: how the CPU was resumed
        self.halt_req = False
        self.lock = threading.RLock()
        self.batch = batch
        self.device_reads = 0                             # reads of the device register (side effects)
        self.drop_responses = 0                           # fault injection: skip this many responses
        self.corrupt_responses = 0                        # fault injection: damage this many responses
        self.requests = []                                # (cmd, payload) of every request that reached the model
        self.stop = False
        self.threads = []
        self.load_words(0, [0o000777])                    # the idle program: BR .

    # ------------------------------------------------------------------ memory
    def _ram(self, addr):
        return 0 <= addr < len(self.ram)

    def _iodev(self, addr):
        return addr in (0o17777562, 0o17777563)           # a device register that counts the reads

    def read_phys(self, addr, count):
        out = bytearray()
        for a in range(addr, addr + count):
            if self._ram(a):
                out.append(self.ram[a])
            elif self._iodev(a):
                self.device_reads += 1
                out.append(0x5A)
            else:
                raise IndexError(a)
        return bytes(out)

    def write_phys(self, addr, data):
        for i, b in enumerate(data):
            a = addr + i
            if self._ram(a):
                self.ram[a] = b
            elif self._iodev(a):
                pass
            else:
                raise IndexError(a)

    def load_words(self, addr, words):
        for i, w in enumerate(words):
            self.ram[addr + 2 * i] = w & 0xFF
            self.ram[addr + 2 * i + 1] = (w >> 8) & 0xFF

    def word(self, addr):
        return self.ram[addr] | (self.ram[addr + 1] << 8)

    # ------------------------------------------------------------------ the CPU
    def _cmp_hit(self, a, kind):
        """The index of a data comparator that fires for an access of `kind` ('r' or 'w') at the address a, or None."""
        for i in range(self.n_cmp):
            c = self.cmp_ctrl[i]
            if not c & 1:
                continue
            typ = (c >> 1) & 3
            if typ == dl.CMP_TYPE_EXEC:
                continue
            if typ == dl.CMP_TYPE_WRITE and kind != "w":
                continue
            if typ == dl.CMP_TYPE_READ and kind != "r":
                continue
            k = (c >> 4) & 15
            if (phys16(a) ^ self.cmp_addr[i]) >> k == 0:
                return i
        return None

    def _flags(self, v):
        v &= 0xFFFF
        self.psw = (self.psw & ~0o14) | (0o10 if v & 0x8000 else 0) | (0o04 if v == 0 else 0)
        return v

    def _trap(self, pc):
        """BPT, an illegal opcode or a fetch outside the RAM: parked when the module is armed, a no-op step of the program otherwise."""
        if not self.enable:
            self.pc = (pc + 2) & 0xFFFF if self._ram(pc + 1) else 0
            return None
        self._park(dl.REASON_BPT)
        return dl.REASON_BPT

    def _park(self, reason, cmp_index=0):
        self.parked = True
        self.reason = reason
        self.cmp_hit = cmp_index

    def step_instruction(self):
        """Execute one instruction. Returns a stop reason or None; the watch hit (index) is stored."""
        pc = self.pc
        if not self._ram(pc + 1):
            return self._trap(pc)
        op = self.word(pc)
        nxt = pc + 2
        hit = None
        if op == 0o000003:                                # BPT: park at the address of the BPT (the module reports PC - 2)
            return self._trap(pc)
        elif op == 0o000240:
            pass
        elif (op & 0o177400) in (0o000400, 0o001000, 0o001400):
            off = op & 0xFF
            off = off - 256 if off > 127 else off
            z = bool(self.psw & 0o04)
            take = (op & 0o177400) == 0o000400 or ((op & 0o177400) == 0o001000 and not z) or ((op & 0o177400) == 0o001400 and z)
            if take:
                nxt = pc + 2 + 2 * off
        elif (op & 0o177770) == 0o005000:
            self.r[op & 7] = self._flags(0)
        elif (op & 0o177770) == 0o005200:
            self.r[op & 7] = self._flags(self.r[op & 7] + 1)
        elif (op & 0o177770) == 0o005300:
            self.r[op & 7] = self._flags(self.r[op & 7] - 1)
        elif (op & 0o177000) == 0o010000 and (op & 0o7070) == 0o0000 and (op & 0o77) < 6:
            self.r[op & 7] = self._flags(self.r[(op >> 6) & 7])
        elif (op & 0o177770) == 0o012700:
            self.r[op & 7] = self._flags(self.word(pc + 2))
            nxt = pc + 4
        elif (op & 0o177077) == 0o010037:                 # MOV Rn,@#addr
            addr = self.word(pc + 2)
            val = self.r[(op >> 6) & 7]
            if self._ram(addr + 1):
                self.ram[addr] = val & 0xFF
                self.ram[addr + 1] = val >> 8
            hit = self._cmp_hit(addr, "w")
            if hit is not None:
                self.hit_addr = phys16(addr)
            nxt = pc + 4
        elif (op & 0o177770) == 0o013700:                 # MOV @#addr,Rn
            addr = self.word(pc + 2)
            self.r[op & 7] = self._flags(self.word(addr) if self._ram(addr + 1) else 0)
            hit = self._cmp_hit(addr, "r")
            if hit is not None:
                self.hit_addr = phys16(addr)
            nxt = pc + 4
        elif (op & 0o177770) == 0o062700:
            self.r[op & 7] = self._flags(self.r[op & 7] + self.word(pc + 2))
            nxt = pc + 4
        elif (op & 0o177000) == 0o077000:                 # SOB
            n = (op >> 6) & 7
            self.r[n] = (self.r[n] - 1) & 0xFFFF
            if self.r[n]:
                nxt = pc + 2 - 2 * (op & 0o77)
        else:
            return self._trap(pc)
        self.pc = nxt & 0xFFFF
        if not self.enable:                               # the module is not armed: the program just runs
            return None
        if hit is not None:
            self._park(dl.REASON_WATCH, hit)
            return dl.REASON_WATCH
        if self.halt_req:
            self.halt_req = False
            self._park(dl.REASON_HALT)
            return dl.REASON_HALT
        if self.mode == "step":
            self._park(dl.REASON_STEP)
            return dl.REASON_STEP
        if self.mode == "run":                            # step and compare: the PC after the instruction against the execution comparators
            for i in range(self.n_cmp):
                c = self.cmp_ctrl[i]
                if c & 1 and ((c >> 1) & 3) == dl.CMP_TYPE_EXEC and ((self.cmp_addr[i] ^ self.pc) >> ((c >> 4) & 15)) == 0:
                    self._park(dl.REASON_BREAK, i)
                    return dl.REASON_BREAK
        return None

    def _cpu_thread(self):
        while not self.stop:
            with self.lock:
                if self.parked:
                    pass
                else:
                    for _ in range(self.batch):
                        if self.step_instruction() is not None:
                            break
            time.sleep(0.001)

    # ------------------------------------------------------------------ registers
    def status_word(self):
        v = 0
        if self.parked:
            v |= dl.ST_PARKED
        elif self.enable:
            v |= dl.ST_RUNNING
        v |= (self.reason & 7) << 2
        v |= (self.cmp_hit & 0xFF) << 8
        if self.timeout_flag:
            v |= dl.ST_TIMEOUT
        return v

    def read_reg(self, a):
        if a == dl.REG_ID:
            return 0x44424731
        if a == dl.REG_CTRL:
            return 1 if self.enable else 0
        if a == dl.REG_STATUS:
            return self.status_word()
        if a in (dl.REG_PC, dl.REG_PSW, dl.REG_SP) or dl.REG_R0 <= a < dl.REG_R0 + 6:
            if not self.parked:
                return None                               # busy
            if a == dl.REG_PC:
                return self.pc
            if a == dl.REG_PSW:
                return self.psw
            if a == dl.REG_SP:
                return self.sp
            return self.r[a - dl.REG_R0]
        if dl.REG_CMP_ADDR <= a < dl.REG_CMP_ADDR + 2 * self.n_cmp:
            i = (a - dl.REG_CMP_ADDR) // 2
            return self.cmp_addr[i] if (a - dl.REG_CMP_ADDR) % 2 == 0 else self.cmp_ctrl[i]
        if a == dl.REG_HIT_ADDR:
            return self.hit_addr
        if a == dl.REG_FRAME_PSW_RAW:
            return self.psw | (0o20 if self.mode != "free" else 0)
        if a == dl.REG_FRAME_SP_RAW:
            return (self.sp - 4) & 0xFFFF
        raise KeyError(a)

    def write_reg(self, a, v):
        if a == dl.REG_CTRL:
            return self._ctrl(v)
        if a in (dl.REG_PC, dl.REG_PSW, dl.REG_SP) or dl.REG_R0 <= a < dl.REG_R0 + 6:
            if not self.parked:
                return dl.ST_BUSY
            if a == dl.REG_PC:
                self.pc = v & 0xFFFF
            elif a == dl.REG_PSW:
                self.psw = v & 0xFFEF
            elif a == dl.REG_SP:
                self.sp = v & 0xFFFF
            else:
                self.r[a - dl.REG_R0] = v & 0xFFFF
            return dl.ST_OK
        if dl.REG_CMP_ADDR <= a < dl.REG_CMP_ADDR + 2 * self.n_cmp:
            i = (a - dl.REG_CMP_ADDR) // 2
            if (a - dl.REG_CMP_ADDR) % 2 == 0:
                self.cmp_addr[i] = v & 0x3FFFFF
            else:
                self.cmp_ctrl[i] = v & 0xFF
            return dl.ST_OK
        return dl.ST_BADREG

    def _ctrl(self, v):
        self.enable = bool(v & dl.CTRL_ENABLE)
        if not self.enable:
            if self.parked:                               # disabling lets the program go on
                self.parked = False
                self.mode = "free"
            return dl.ST_OK
        if v & dl.CTRL_CLEAR and not self.parked:
            self.reason = dl.REASON_NONE
        if self.parked:
            if v & dl.CTRL_RESUME:
                self.mode = "free"
            elif v & dl.CTRL_STEP:
                self.mode = "step"
            elif v & dl.CTRL_RUN:
                self.mode = "run"
            if v & (dl.CTRL_RESUME | dl.CTRL_STEP | dl.CTRL_RUN):
                self.parked = False
                self.reason = dl.REASON_NONE
                self.cmp_hit = 0
        elif v & dl.CTRL_HALT:
            self.halt_req = True
        return dl.ST_OK

    # ------------------------------------------------------------------ frames
    def handle(self, cmd, payload):
        """One request -> (status, payload)."""
        with self.lock:
            self.requests.append((cmd, bytes(payload)))
            if cmd == dl.CMD_ID:
                return dl.ST_OK, b"DBG1" + bytes([1, self.n_cmp, 0, 0])
            if cmd == dl.CMD_READ_REG:
                if len(payload) != 1:
                    return dl.ST_BADCMD, b""
                try:
                    v = self.read_reg(payload[0])
                except KeyError:
                    return dl.ST_BADREG, b""
                if v is None:
                    return dl.ST_BUSY, b""
                return dl.ST_OK, (v & 0xFFFFFFFF).to_bytes(4, "little")
            if cmd == dl.CMD_WRITE_REG:
                if len(payload) != 5:
                    return dl.ST_BADCMD, b""
                return self.write_reg(payload[0], int.from_bytes(payload[1:5], "little")), b""
            if cmd == dl.CMD_READ_MEM:
                if len(payload) != 4 or not 1 <= payload[3] <= 64:
                    return dl.ST_BADCMD, b""
                if not self.parked:
                    return dl.ST_BUSY, b""
                try:
                    data = self.read_phys(int.from_bytes(payload[0:3], "little"), payload[3])
                except IndexError:
                    self.timeout_flag = True
                    return dl.ST_BUSERR, b""
                return dl.ST_OK, data
            if cmd == dl.CMD_WRITE_MEM:
                if len(payload) < 4 or len(payload) > 63:
                    return dl.ST_BADCMD, b""
                if not self.parked:
                    return dl.ST_BUSY, b""
                try:
                    self.write_phys(int.from_bytes(payload[0:3], "little"), payload[3:])
                except IndexError:
                    self.timeout_flag = True
                    return dl.ST_BUSERR, b""
                return dl.ST_OK, b""
            return dl.ST_BADCMD, b""

    def _serve(self, fd):
        parser = dl.FrameParser()
        last = time.time()
        while not self.stop:
            try:
                ready = select.select([fd], [], [], 0.02)[0]
            except (OSError, ValueError):
                return
            if not ready:
                if time.time() - last > 0.004:
                    parser.reset()                        # the 4 ms rule of the device parser
                continue
            try:
                data = os.read(fd, 4096)
            except OSError:
                return
            if not data:
                return
            last = time.time()
            for cmd, payload in parser.feed(data):
                st, out = self.handle(cmd, payload)
                resp = dl.frame(st, out)
                if self.drop_responses:
                    self.drop_responses -= 1
                    continue
                if self.corrupt_responses:
                    self.corrupt_responses -= 1
                    resp = resp[:-1] + bytes([resp[-1] ^ 0xFF])
                try:
                    os.write(fd, resp)
                except OSError:
                    return

    @classmethod
    def create(cls, **kw):
        """A model and the host side file descriptor of a socket pair connected to it."""
        import socket
        a, b = socket.socketpair()
        m = cls(**kw)
        m.sock_dev, m.sock_host = b, a
        m.threads = [threading.Thread(target=m._serve, args=(b.fileno(),), daemon=True),
                     threading.Thread(target=m._cpu_thread, daemon=True)]
        for t in m.threads:
            t.start()
        return m, a.fileno()

    def close(self):
        self.stop = True
        for t in self.threads:
            t.join(1)
        for name in ("sock_dev", "sock_host"):
            sock = getattr(self, name, None)
            if sock is not None:
                sock.close()
