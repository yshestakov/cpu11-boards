#!/usr/bin/env python3
"""cpu11_gdb - GDB Remote Serial Protocol server for the debug module wb_dbg of the PDP-11 SoCs (docs/gdb-plan.md, docs/wb-dbg.md).

    cpu11_gdb.py --dev /tmp/cpu11/ch4 [--listen 127.0.0.1:3333] [--allow-io] [-v]     a board (mux channel 4 of cpu11_mux.py)
    cpu11_gdb.py --demo                                                                the Python model of the module, no hardware

Packets: ? g G m M c s Z1..Z4 z1..z4 qSupported qXfer:features:read (target.xml) D, Ctrl-C (0x03). Every other packet gets the empty reply `$#00`.
Registers (`g`/`G`): R0..R5, SP, PC, PSW, 16 bit each, low byte first, 36 hex digits. Addresses are the 16 bit addresses of the program;
the I/O page 160000..177777 is the 22 bit physical page 17760000.. and is refused unless --allow-io (a read of a device register has
side effects). Errors: E01 bad request, E02 bus error (nothing answers at the address), E03 the CPU is not stopped, E04 no answer from
the debug module or the CPU, E05 the I/O page without --allow-io, E06 no free comparator (Z packets).

Stop replies: S05 (step, BPT, breakpoint), S02 (Ctrl-C), T05watch:addr; / T05rwatch: / T05awatch: (a data comparator),
T05hwbreak:; (a hardware breakpoint, if the client sent hwbreak+ in qSupported).
"""
import argparse
import select
import socket
import sys
import time

import dbg_link as dl
import rsp

TARGET_XML = """<?xml version="1.0"?>
<!DOCTYPE target SYSTEM "gdb-target.dtd">
<target version="1.0">
  <architecture>pdp11</architecture>
  <feature name="org.gnu.gdb.pdp11.core">
    <reg name="r0" bitsize="16" type="int" regnum="0"/>
    <reg name="r1" bitsize="16" type="int" regnum="1"/>
    <reg name="r2" bitsize="16" type="int" regnum="2"/>
    <reg name="r3" bitsize="16" type="int" regnum="3"/>
    <reg name="r4" bitsize="16" type="int" regnum="4"/>
    <reg name="r5" bitsize="16" type="int" regnum="5"/>
    <reg name="sp" bitsize="16" type="data_ptr" regnum="6"/>
    <reg name="pc" bitsize="16" type="code_ptr" regnum="7"/>
    <reg name="ps" bitsize="16" type="int" regnum="8"/>
  </feature>
</target>
"""

IO_BASE = 0o17600000                                      # 16 bit I/O page address + IO_BASE = the 22 bit address
IO_PAGE16 = 0o160000
PACKET_SIZE = 0x1000
ERR_REQUEST, ERR_BUS, ERR_NOT_STOPPED, ERR_LINK, ERR_IO, ERR_NO_CMP = ("E%02x" % n for n in (1, 2, 3, 4, 5, 6))

RESUMED = object()                                        # handle() result: the target runs, call poll_stop()

# the order of the registers in g / G: R0..R5, SP, PC, PSW
REG_ORDER = [dl.REG_R0 + i for i in range(6)] + [dl.REG_SP, dl.REG_PC, dl.REG_PSW]


def err_for(exc):
    if isinstance(exc, dl.LinkTimeout):
        return ERR_LINK
    if isinstance(exc, dl.DebugError):
        return {dl.ST_BUSERR: ERR_BUS, dl.ST_BUSY: ERR_NOT_STOPPED}.get(exc.status, ERR_LINK)
    raise exc


def phys(addr16):
    return addr16 if addr16 < IO_PAGE16 else IO_BASE + addr16


def prog_addr(phys22):
    return phys22 - IO_BASE if phys22 >= IO_BASE + IO_PAGE16 else phys22


class Translator:
    """RSP packets to the operations of the debug module. handle() is pure packet logic over the link, no sockets."""

    def __init__(self, link, allow_io=False, n_cmp=4, poll=0.005, log=None, attach_timeout=2.0, watch_via_run=False):
        self.link = link
        self.allow_io = allow_io
        self.n_cmp = n_cmp
        self.watch_via_run = watch_via_run                # True: watchpoints are evaluated by single stepping (RUN), for a program at priority 7 that cannot take the debug interrupt
        self.attach_timeout = attach_timeout              # seconds the CPU may need to take the debug interrupt (a slow simulated CPU needs more)
        self.n_cmp_fixed = n_cmp != 4                      # a number asked for explicitly is an upper limit
        self.poll = poll
        self.log = log or (lambda *a: None)
        self.cmp = [None] * n_cmp                         # (type, phys address, log2 length) of the comparators in use
        self.last_stop = "S05"
        self.hwbreak = False                              # the client understands T05hwbreak
        self.running = False
        self.detached = False
        self.interrupted = False

    # ------------------------------------------------------------------ attach
    def attach(self, timeout=None):
        """Arm the module and stop the CPU. Raises DebugError when the CPU does not stop."""
        if timeout is None:
            timeout = self.attach_timeout
        self.link.write_reg(dl.REG_CTRL, dl.CTRL_ENABLE)
        ncomp = self.link.id()["ncomp"]                   # the module says how many comparators it has
        if ncomp:
            self.n_cmp = min(self.n_cmp, ncomp) if self.n_cmp_fixed else ncomp
        for i in range(self.n_cmp):
            self.link.write_reg(dl.REG_CMP_CTRL + 2 * i, 0)
        self.cmp = [None] * self.n_cmp
        if not self.link.status()["parked"]:
            self.link.command(dl.CTRL_ENABLE | dl.CTRL_HALT)
            end = time.time() + timeout
            while not self.link.status()["parked"]:
                if time.time() > end:
                    raise dl.DebugError(dl.ST_NOCPU, "the CPU did not stop")
                time.sleep(self.poll)
        self.last_stop = "S05"
        self.running = False

    # ------------------------------------------------------------------ packets
    def handle(self, pkt):
        """One packet (bytes, decoded) -> the reply payload (bytes), or RESUMED."""
        try:
            return self._handle(pkt)
        except (dl.DebugError, OSError) as e:
            if isinstance(e, OSError):
                return ERR_LINK.encode()
            return err_for(e).encode()

    def _handle(self, pkt):
        text = pkt.decode("latin-1")
        c = text[:1]
        if text == "?":
            return self.last_stop.encode()
        if c == "g":
            return self._read_regs()
        if c == "G":
            return self._write_regs(text[1:])
        if c == "m":
            return self._read_mem(text[1:])
        if c == "M":
            return self._write_mem(text[1:])
        if c in ("c", "s"):
            return self._resume(c, text[1:])
        if c in ("Z", "z"):
            return self._zpacket(c, text[1:])
        if text.startswith("qSupported"):
            self.hwbreak = "hwbreak+" in text
            return ("PacketSize=%x;qXfer:features:read+;hwbreak+" % PACKET_SIZE).encode()
        if text.startswith("qXfer:features:read:target.xml:"):
            return self._xfer(text.split(":")[-1])
        if text == "D":
            self.detached = True
            self.link.command(dl.CTRL_ENABLE | dl.CTRL_RESUME)
            return b"OK"
        return b""                                        # not supported: the empty packet

    def _read_regs(self):
        vals = {a: self.link.read_reg(a) & 0xFFFF for a in (dl.REG_SP, dl.REG_PC, dl.REG_PSW)}
        for i in range(6):
            vals[dl.REG_R0 + i] = self.link.read_reg(dl.REG_R0 + i) & 0xFFFF
        return "".join(rsp.u16_le_hex(vals[a]) for a in REG_ORDER).encode()

    def _write_regs(self, hexdata):
        if len(hexdata) != 36:
            return ERR_REQUEST.encode()
        try:
            vals = [rsp.parse_u16_le_hex(hexdata[4 * i:4 * i + 4]) for i in range(9)]
        except ValueError:
            return ERR_REQUEST.encode()
        by_reg = dict(zip(REG_ORDER, vals))
        for a in (dl.REG_SP, dl.REG_PC, dl.REG_PSW) + tuple(dl.REG_R0 + i for i in range(6)):   # the injected ones last
            self.link.write_reg(a, by_reg[a])
        return b"OK"

    def _parse_addr_len(self, text):
        try:
            a, n = text.split(",")
            addr, length = int(a, 16), int(n, 16)
        except ValueError:
            return None
        if length < 0 or addr < 0 or addr + length > 0x10000:
            return None
        return addr, length

    def _io_refused(self, addr, length):
        return not self.allow_io and addr + length > IO_PAGE16 and length > 0

    def _read_mem(self, text):
        al = self._parse_addr_len(text)
        if al is None:
            return ERR_REQUEST.encode()
        addr, length = al
        if length == 0:
            return b""
        if self._io_refused(addr, length):
            return ERR_IO.encode()
        out = bytearray()
        while len(out) < length:                          # 64 bytes per request; a read may run into the I/O page
            n = min(64, length - len(out))
            out += self.link.read_mem(phys(addr + len(out)), n)
        return rsp.hex_bytes(out).encode()

    def _write_mem(self, text):
        try:
            head, data = text.split(":", 1)
            a, n = head.split(",")
            addr, length = int(a, 16), int(n, 16)
            payload = bytes.fromhex(data)
        except ValueError:
            return ERR_REQUEST.encode()
        if len(payload) != length or addr + length > 0x10000:
            return ERR_REQUEST.encode()
        if self._io_refused(addr, length):
            return ERR_IO.encode()
        if length:
            self.link.write_mem(phys(addr), payload)
        return b"OK"

    def _xfer(self, spec):
        try:
            off, ln = (int(x, 16) for x in spec.split(","))
        except ValueError:
            return ERR_REQUEST.encode()
        data = TARGET_XML.encode()
        chunk = data[off:off + ln]
        return (b"m" if off + ln < len(data) else b"l") + chunk

    # ------------------------------------------------------------------ comparators
    def _zpacket(self, c, text):
        try:
            typ, addr_s, kind_s = text.split(",")[:3]
            typ, addr, kind = int(typ), int(addr_s, 16), int(kind_s.split(";")[0], 16)
        except ValueError:
            return ERR_REQUEST.encode()
        if typ == 0:
            return b""                                    # software breakpoints: GDB writes BPT itself
        if typ not in (1, 2, 3, 4):
            return b""
        if kind < 1 or kind > 32 or kind & (kind - 1) or addr % kind or addr + kind > 0x10000:
            return ERR_REQUEST.encode()
        ctype = {1: dl.CMP_TYPE_EXEC, 2: dl.CMP_TYPE_WRITE, 3: dl.CMP_TYPE_READ, 4: dl.CMP_TYPE_ACCESS}[typ]
        log2 = kind.bit_length() - 1
        entry = (ctype, phys(addr), log2)
        if c == "Z":
            if None not in self.cmp:
                return ERR_NO_CMP.encode()
            i = self.cmp.index(None)
            self.link.write_reg(dl.REG_CMP_ADDR + 2 * i, entry[1])
            self.link.write_reg(dl.REG_CMP_CTRL + 2 * i, 1 | (ctype << 1) | (log2 << 4))
            self.cmp[i] = entry
            return b"OK"
        if entry not in self.cmp:
            return ERR_REQUEST.encode()
        i = self.cmp.index(entry)
        self.link.write_reg(dl.REG_CMP_CTRL + 2 * i, 0)
        self.cmp[i] = None
        return b"OK"

    # ------------------------------------------------------------------ run control
    def _resume(self, c, text):
        if text:
            try:
                self.link.write_reg(dl.REG_PC, int(text.split(";")[0], 16))
            except ValueError:
                return ERR_REQUEST.encode()
        if c == "s":
            bits = dl.CTRL_STEP
        elif any(e is not None and (e[0] == dl.CMP_TYPE_EXEC or self.watch_via_run) for e in self.cmp):
            bits = dl.CTRL_RUN                            # a breakpoint (or, with watch_via_run, a watchpoint) is set: step and compare (docs/wb-dbg.md, 4.3)
        else:
            bits = dl.CTRL_RESUME
        self.link.command(dl.CTRL_ENABLE | bits)
        self.running = True
        self.interrupted = False
        return RESUMED

    def interrupt(self):
        """Ctrl-C: ask the module to stop the CPU."""
        self.interrupted = True
        self.link.command(dl.CTRL_ENABLE | dl.CTRL_HALT)

    def poll_stop(self):
        """If the CPU has stopped, the stop reply (bytes), else None."""
        try:
            st = self.link.status()
            if not st["parked"]:
                return None
            self.running = False
            reply = self._stop_reply(st)
        except (dl.DebugError, OSError):
            self.running = False
            reply = ERR_LINK.encode()
        self.last_stop = reply.decode()
        return reply

    def _stop_reply(self, st):
        r = st["reason"]
        if r == dl.REASON_HALT:
            return b"S02" if self.interrupted else b"S05"
        if r == dl.REASON_WATCH:
            entry = self.cmp[st["cmp"]] if st["cmp"] < self.n_cmp else None
            kind = {dl.CMP_TYPE_WRITE: "watch", dl.CMP_TYPE_READ: "rwatch", dl.CMP_TYPE_ACCESS: "awatch"}.get(entry[0] if entry else None, "watch")
            addr = prog_addr(self.link.read_reg(dl.REG_HIT_ADDR))
            return ("T05%s:%x;" % (kind, addr)).encode()
        if r == dl.REASON_BREAK and self.hwbreak:
            return b"T05hwbreak:;"
        return b"S05"


class GdbServer:
    """One TCP client at a time, the protocol loop of the RSP: acks, checksums, resend, Ctrl-C while the target runs."""

    def __init__(self, translator, log=None):
        self.t = translator
        self.log = log or (lambda *a: None)

    def serve_connection(self, conn):
        t = self.t
        parser = rsp.PacketParser()
        last = None                                       # the last reply sent, for a resend after `-`
        t.attach()
        conn.setblocking(False)
        while not t.detached:
            timeout = t.poll if t.running else 0.2
            ready = select.select([conn], [], [], timeout)[0]
            if ready:
                try:
                    data = conn.recv(4096)
                except BlockingIOError:
                    data = None
                except OSError:
                    break
                if data == b"":
                    break
                for ev in parser.feed(data or b""):
                    kind = ev[0]
                    if kind == "interrupt":
                        if t.running:
                            t.interrupt()
                    elif kind == "nack":
                        if last is not None:
                            conn.sendall(last)
                    elif kind == "badsum":
                        conn.sendall(b"-")
                    elif kind == "packet":
                        conn.sendall(b"+")
                        self.log("<-", ev[1])
                        reply = t.handle(ev[1])
                        if reply is RESUMED:
                            continue
                        last = rsp.encode(reply)
                        self.log("->", reply)
                        conn.sendall(last)
            if t.running:
                stop = t.poll_stop()
                if stop is not None:
                    last = rsp.encode(stop)
                    self.log("->", stop)
                    conn.sendall(last)

    def serve_forever(self, host, port, ready=None):
        srv = socket.socket()
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind((host, port))
        srv.listen(1)
        if ready:
            ready(srv.getsockname()[1])
        while True:
            conn, _ = srv.accept()
            try:
                self.t.detached = False
                self.serve_connection(conn)
            except (dl.DebugError, OSError) as e:
                print("cpu11_gdb: %s" % e, file=sys.stderr)
            finally:
                conn.close()


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0], formatter_class=argparse.RawDescriptionHelpFormatter, epilog=__doc__)
    ap.add_argument("--dev", help="the PTY of mux channel 4 (cpu11_mux.py --link-dir DIR gives DIR/ch4)")
    ap.add_argument("--demo", action="store_true", help="use the Python model of the module instead of a board")
    ap.add_argument("--listen", default="127.0.0.1:3333", help="host:port (default 127.0.0.1:3333; there is no authentication)")
    ap.add_argument("--allow-io", action="store_true", help="allow m and M in the I/O page (reads of device registers have side effects)")
    ap.add_argument("--watch-run", action="store_true",
                    help="evaluate watchpoints by single stepping (slow): for a program at priority 7 that cannot take the debug interrupt")
    ap.add_argument("-v", "--verbose", action="store_true", help="log the packets to stderr")
    args = ap.parse_args(argv)
    if bool(args.dev) == bool(args.demo):
        ap.error("exactly one of --dev and --demo")
    host, _, port = args.listen.rpartition(":")
    model = None
    if args.demo:
        import dbg_model
        model, fd = dbg_model.DebugModel.create()
        model.load_words(0o1000, [0o012700, 0, 0o005200, 0o010037, 0o2000, 0o000774])   # MOV #0,R0; INC R0; MOV R0,@#2000; BR to the INC
        model.pc = 0o1000
        link = dl.DebugLink(fd)
    else:
        link = dl.DebugLink.open(args.dev)
    log = (lambda d, p: print(d, p.decode("latin-1")[:100], file=sys.stderr)) if args.verbose else None
    srv = GdbServer(Translator(link, allow_io=args.allow_io, log=log, watch_via_run=args.watch_run), log=log)
    print("cpu11_gdb: listening on %s:%s%s" % (host or "127.0.0.1", port, " (demo model)" if model else ""), flush=True)
    if host in ("", "0.0.0.0", "::"):
        print("WARNING: no authentication, anyone who can reach this address controls the target", file=sys.stderr)
    try:
        srv.serve_forever(host or "127.0.0.1", int(port))
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
