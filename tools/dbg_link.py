#!/usr/bin/env python3
"""dbg_link - the host side of the transport of wb_dbg (docs/wb-dbg.md, section 2).

    request:   STX cmd len payload[len] cks          response: STX st len payload[len] cks
    cks = two's complement of the sum of cmd/st, len and the payload (the sum with cks is 0 modulo 256)

`FrameParser` is pure; `DebugLink` sends requests on a file descriptor (the PTY of mux channel 4, or a socket in the tests), waits for
the response with a timeout, repeats a request that got no valid answer (a byte lost on the link) and drains stale bytes first.
"""
import os
import select
import time

STX = 0x02

CMD_READ_REG = 0x01
CMD_WRITE_REG = 0x02
CMD_READ_MEM = 0x03
CMD_WRITE_MEM = 0x04
CMD_ID = 0x7F

ST_OK = 0x00
ST_BADCMD = 0x01
ST_BUSY = 0x02
ST_BUSERR = 0x03
ST_NOCPU = 0x04
ST_BADREG = 0x05

ST_NAMES = {ST_OK: "OK", ST_BADCMD: "bad command", ST_BUSY: "the CPU is not parked", ST_BUSERR: "bus error (no slave answered)",
            ST_NOCPU: "the CPU did not respond", ST_BADREG: "bad register"}

MAX_PAYLOAD = 64
MAX_WRITE = 60                                            # addr:3 + data <= 64

# registers (docs/wb-dbg.md, section 3)
REG_ID, REG_CTRL, REG_STATUS, REG_PC, REG_PSW, REG_SP = 0x00, 0x01, 0x02, 0x03, 0x04, 0x05
REG_R0 = 0x08                                             # R0..R5 = 0x08..0x0D
REG_CMP_ADDR = 0x10                                       # + 2 * i
REG_CMP_CTRL = 0x11                                       # + 2 * i
REG_HIT_ADDR, REG_FRAME_PSW_RAW, REG_FRAME_SP_RAW = 0x20, 0x21, 0x22

CTRL_ENABLE, CTRL_HALT, CTRL_RESUME, CTRL_STEP, CTRL_RUN, CTRL_CLEAR = 1, 2, 4, 8, 16, 32

ST_PARKED = 1 << 0
ST_RUNNING = 1 << 1
ST_BUSYBIT = 1 << 5
ST_TIMEOUT = 1 << 31

REASON_NONE, REASON_HALT, REASON_STEP, REASON_BPT, REASON_BREAK, REASON_WATCH = 0, 1, 2, 3, 4, 5

CMP_TYPE_EXEC, CMP_TYPE_WRITE, CMP_TYPE_READ, CMP_TYPE_ACCESS = 0, 1, 2, 3


class DebugError(Exception):
    """A response with a status other than OK, or no valid response."""

    def __init__(self, status, text=None):
        self.status = status
        super().__init__(text or ST_NAMES.get(status, "status 0x%02x" % status))


class LinkTimeout(DebugError):
    def __init__(self, text="no response from the debug module"):
        super().__init__(-1, text)


def make_cks(body):
    return (-sum(body)) & 0xFF


def frame(cmd, payload=b""):
    payload = bytes(payload)
    if len(payload) > MAX_PAYLOAD:
        raise ValueError("payload longer than %d" % MAX_PAYLOAD)
    body = bytes([cmd, len(payload)]) + payload
    return bytes([STX]) + body + bytes([make_cks(body)])


class FrameParser:
    """Length driven parser. feed() returns a list of (code, payload) for the frames with a good checksum. A bad frame is dropped and the
    parser looks for the next STX; reset() is called after a gap (the device does it after 4 ms)."""

    def __init__(self):
        self.reset()

    def reset(self):
        self.state = 0                                    # 0 wait STX, 1 code, 2 len, 3 payload, 4 cks
        self.code = 0
        self.length = 0
        self.payload = bytearray()

    def feed(self, data):
        out = []
        for b in bytes(data):
            if self.state == 0:
                if b == STX:
                    self.state = 1
            elif self.state == 1:
                self.code = b
                self.state = 2
            elif self.state == 2:
                self.length = b
                self.payload = bytearray()
                if b > MAX_PAYLOAD:
                    self.state = 0
                else:
                    self.state = 3 if b else 4
            elif self.state == 3:
                self.payload.append(b)
                if len(self.payload) == self.length:
                    self.state = 4
            else:
                body = bytes([self.code, self.length]) + bytes(self.payload)
                if make_cks(body) == b:
                    out.append((self.code, bytes(self.payload)))
                self.state = 0
        return out


class DebugLink:
    """Requests to the debug module over a file descriptor."""

    def __init__(self, fd, reg_timeout=0.1, mem_timeout=0.25, retries=3, close_fd=False):
        self.fd = fd
        self.reg_timeout = reg_timeout
        self.mem_timeout = mem_timeout
        self.retries = retries
        self.close_fd = close_fd
        self.parser = FrameParser()

    @classmethod
    def open(cls, path, **kw):
        import tty
        fd = os.open(path, os.O_RDWR | os.O_NOCTTY)
        try:
            tty.setraw(fd)
        except Exception:
            pass
        return cls(fd, close_fd=True, **kw)

    def close(self):
        if self.close_fd:
            os.close(self.fd)

    def drain(self):
        while select.select([self.fd], [], [], 0)[0]:
            try:
                if not os.read(self.fd, 4096):
                    break
            except OSError:
                break
        self.parser.reset()

    def _send(self, data):
        while data:
            n = os.write(self.fd, data)
            data = data[n:]

    def _wait(self, timeout):
        end = time.time() + timeout
        while True:
            left = end - time.time()
            if left <= 0:
                return None
            if select.select([self.fd], [], [], left)[0]:
                try:
                    chunk = os.read(self.fd, 4096)
                except OSError:
                    return None
                if not chunk:
                    return None
                got = self.parser.feed(chunk)
                if got:
                    return got[0]

    def request(self, cmd, payload=b"", timeout=None, repeat=True):
        """Send a request, return (status, payload). Repeats on a timeout when `repeat` is true; a request that starts the CPU
        must not be repeated blindly (docs/wb-dbg.md, 2.3), so those pass repeat=False."""
        if timeout is None:
            timeout = self.mem_timeout if cmd in (CMD_READ_MEM, CMD_WRITE_MEM) else self.reg_timeout
        data = frame(cmd, payload)
        attempts = self.retries if repeat else 1
        for attempt in range(attempts):
            self.drain()                                  # a late response to an earlier request must not be taken for this one
            self._send(data)
            got = self._wait(timeout)
            if got is not None:
                return got
        raise LinkTimeout()

    def _ok(self, cmd, payload=b"", **kw):
        st, data = self.request(cmd, payload, **kw)
        if st != ST_OK:
            raise DebugError(st)
        return data

    # -- registers and memory ------------------------------------------------------------------------
    def id(self):
        data = self._ok(CMD_ID)
        return {"magic": data[0:4].decode("ascii", "replace"), "version": data[4], "ncomp": data[5], "flags": data[6] | (data[7] << 8)}

    def read_reg(self, a):
        data = self._ok(CMD_READ_REG, bytes([a]))
        return int.from_bytes(data[:4], "little")

    def write_reg(self, a, value, repeat=True):
        self._ok(CMD_WRITE_REG, bytes([a]) + (value & 0xFFFFFFFF).to_bytes(4, "little"), repeat=repeat)

    def read_mem(self, addr, count):
        """Physical read of `count` bytes, in blocks of 64."""
        out = bytearray()
        while count > 0:
            n = min(count, MAX_PAYLOAD)
            out += self._ok(CMD_READ_MEM, addr.to_bytes(3, "little") + bytes([n]))
            addr += n
            count -= n
        return bytes(out)

    def write_mem(self, addr, data):
        data = bytes(data)
        for i in range(0, len(data), MAX_WRITE):
            chunk = data[i:i + MAX_WRITE]
            self._ok(CMD_WRITE_MEM, (addr + i).to_bytes(3, "little") + chunk)

    # -- the module -------------------------------------------------------------------------------------
    def status(self):
        v = self.read_reg(REG_STATUS)
        return {"raw": v, "parked": bool(v & ST_PARKED), "running": bool(v & ST_RUNNING), "busy": bool(v & ST_BUSYBIT),
                "reason": (v >> 2) & 7, "cmp": (v >> 8) & 0xFF, "timeout": bool(v & ST_TIMEOUT)}

    def command(self, bits):
        """A CTRL write that starts or stops the CPU: never repeated after a timeout."""
        self.write_reg(REG_CTRL, bits, repeat=False)
