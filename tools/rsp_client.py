#!/usr/bin/env python3
"""rsp_client - a light client of the GDB Remote Serial Protocol (docs/gdb-plan.md, appendix A).

It speaks the same packets GDB would to `cpu11_gdb.py`: it is a client of the protocol, not GDB (no symbols, no expressions). Used by
the tests of the server and by the command line tool `cpu11_dbg.py`.
"""
import socket
import time

import rsp

REG_NAMES = ["r0", "r1", "r2", "r3", "r4", "r5", "sp", "pc", "ps"]


class RspError(Exception):
    pass


class RemoteError(RspError):
    """The server answered `Exx`."""

    def __init__(self, code):
        self.code = code
        super().__init__("remote error %s" % code)


def parse_stop(reply):
    """A stop reply -> {"signal": n, "kind": None | "watch" | "rwatch" | "awatch" | "hwbreak", "addr": n or None}."""
    text = reply.decode("latin-1") if isinstance(reply, bytes) else reply
    if text[:1] == "S" and len(text) == 3:
        return {"signal": int(text[1:3], 16), "kind": None, "addr": None}
    if text[:1] == "T" and len(text) >= 3:
        out = {"signal": int(text[1:3], 16), "kind": None, "addr": None}
        for item in text[3:].split(";"):
            if ":" not in item:
                continue
            key, val = item.split(":", 1)
            if key in ("watch", "rwatch", "awatch"):
                out["kind"], out["addr"] = key, int(val, 16)
            elif key == "hwbreak":
                out["kind"] = "hwbreak"
        return out
    raise RspError("not a stop reply: %r" % text)


class RspClient:
    def __init__(self, sock, timeout=5.0):
        self.sock = sock
        self.timeout = timeout
        self.parser = rsp.PacketParser()
        self.events = []

    @classmethod
    def connect(cls, host, port, timeout=5.0):
        s = socket.create_connection((host, port), timeout=timeout)
        return cls(s, timeout)

    def close(self):
        self.sock.close()

    # ------------------------------------------------------------------ packets
    def _next_event(self, timeout):
        end = time.time() + timeout
        while not self.events:
            left = end - time.time()
            if left <= 0:
                raise TimeoutError("no answer from the server")
            self.sock.settimeout(left)
            try:
                data = self.sock.recv(4096)
            except socket.timeout:
                raise TimeoutError("no answer from the server")
            if not data:
                raise RspError("the server closed the connection")
            self.events += self.parser.feed(data)
        return self.events.pop(0)

    def send(self, payload):
        self.sock.sendall(rsp.encode(payload))

    def wait_packet(self, timeout=None):
        """The next packet (acknowledged with +), bytes."""
        timeout = self.timeout if timeout is None else timeout
        while True:
            ev = self._next_event(timeout)
            if ev[0] == "packet":
                self.sock.sendall(b"+")
                return ev[1]
            if ev[0] == "badsum":
                self.sock.sendall(b"-")

    def transact(self, payload, timeout=None, retries=3):
        """Send a packet, wait for the acknowledgement and the reply packet."""
        for _ in range(retries):
            self.send(payload)
            ev = self._next_event(self.timeout if timeout is None else timeout)
            if ev[0] == "nack":
                continue
            if ev[0] == "ack":
                return self.wait_packet(timeout)
            if ev[0] == "packet":                         # a server that does not acknowledge
                self.sock.sendall(b"+")
                return ev[1]
        raise RspError("the server did not acknowledge")

    def request(self, payload):
        """transact() for a command whose reply `Exx` is an error."""
        r = self.transact(payload)
        if len(r) == 3 and r[:1] == b"E" and all(c in b"0123456789abcdefABCDEF" for c in r[1:]):
            raise RemoteError(r.decode())
        return r

    def interrupt(self):
        self.sock.sendall(b"\x03")

    # ------------------------------------------------------------------ the commands
    def supported(self):
        return self.transact("qSupported:hwbreak+").decode()

    def target_xml(self):
        out, off = b"", 0
        while True:
            r = self.transact("qXfer:features:read:target.xml:%x,%x" % (off, 0x400))
            out += r[1:]
            off += len(r) - 1
            if r[:1] == b"l":
                return out.decode()
            if r[:1] != b"m":
                raise RspError("bad qXfer reply %r" % r)

    def stop_reason(self):
        return parse_stop(self.transact("?"))

    def regs(self):
        r = self.request("g").decode()
        if len(r) != 36:
            raise RspError("g reply of %d characters" % len(r))
        return {n: rsp.parse_u16_le_hex(r[4 * i:4 * i + 4]) for i, n in enumerate(REG_NAMES)}

    def set_regs(self, regs):
        if self.request("G" + "".join(rsp.u16_le_hex(regs[n]) for n in REG_NAMES)) != b"OK":
            raise RspError("G failed")

    def set_reg(self, name, value):
        regs = self.regs()
        regs[name] = value & 0xFFFF
        self.set_regs(regs)

    def read_mem(self, addr, length):
        out = b""
        while len(out) < length:
            n = min(1024, length - len(out))
            out += bytes.fromhex(self.request("m%x,%x" % (addr + len(out), n)).decode())
        return out

    def write_mem(self, addr, data):
        data = bytes(data)
        for i in range(0, len(data), 1024):
            chunk = data[i:i + 1024]
            if self.request("M%x,%x:%s" % (addr + i, len(chunk), chunk.hex())) != b"OK":
                raise RspError("M failed")

    def set_break(self, addr):
        self._z("Z1", addr, 2)

    def clear_break(self, addr):
        self._z("z1", addr, 2)

    def set_watch(self, addr, kind="w", length=2):
        self._z("Z" + {"w": "2", "r": "3", "a": "4"}[kind], addr, length)

    def clear_watch(self, addr, kind="w", length=2):
        self._z("z" + {"w": "2", "r": "3", "a": "4"}[kind], addr, length)

    def _z(self, pkt, addr, kind):
        if self.request("%s,%x,%x" % (pkt, addr, kind)) != b"OK":
            raise RspError("%s failed" % pkt)

    def cont_nowait(self, addr=None):
        self.send("c" if addr is None else "c%x" % addr)
        ev = self._next_event(self.timeout)
        if ev[0] != "ack":
            raise RspError("c was not acknowledged")

    def step_nowait(self, addr=None):
        self.send("s" if addr is None else "s%x" % addr)
        ev = self._next_event(self.timeout)
        if ev[0] != "ack":
            raise RspError("s was not acknowledged")

    def wait_stop(self, timeout=5.0):
        r = self.wait_packet(timeout)
        if r[:1] == b"E":
            raise RemoteError(r.decode())
        return parse_stop(r)

    def cont(self, addr=None, timeout=5.0):
        self.cont_nowait(addr)
        return self.wait_stop(timeout)

    def step(self, addr=None, timeout=5.0):
        self.step_nowait(addr)
        return self.wait_stop(timeout)

    def detach(self):
        return self.transact("D")
