#!/usr/bin/env python3
"""Host side of the DDR3 bring-up of the QA7 (boards/qa7/ddr3, target qa7_ddr3_top).

The bridge cpu11_mux.py serves the channels of the link as PTYs in --link-dir; the bring-up design has two:
channel 0 is wb_hostmem (commands I, W, R, T, see boards/qa7/ddr3/rtl/wb_hostmem.v), channel 1 an echo.

  .venv/bin/python tools/cpu11_mux.py run /dev/ttyUSB0 --channels 2 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid &
  .venv/bin/python tools/ddr3_test.py info
  .venv/bin/python tools/ddr3_test.py write 0x100 0x1234 0x5678
  .venv/bin/python tools/ddr3_test.py read 0x100 4
  .venv/bin/python tools/ddr3_test.py test 0 0x100000 [--stride 1] [--seed 1]      # 1M words: write, read back, compare
  .venv/bin/python tools/ddr3_test.py suite [--full]                                # the standard bring-up tests

For the SDRAM bring-up of the Nano 20K (boards/nano20k, target sdram_test): --id SD --clock 54 --mem-bytes 0x400000 (MHz, bytes), for example
  .venv/bin/python tools/ddr3_test.py --id SD --clock 54 --mem-bytes 0x400000 suite

Addresses are byte addresses (even), counts are words (16 bit); the memory is 256 MB = 0x10000000 bytes = 0x8000000 words.
"""
import argparse
import os
import select
import struct
import sys
import time
import tty

CLOCK = 100e6                 # clock of the bridge (ui_clk of the MIG), Hz: --clock
MEM_BYTES = 1 << 28           # size of the memory: --mem-bytes
ID = b"D3"                    # the first two bytes of the reply to I (wb_hostmem parameter ID): --id (SD for wb_sdram)


class HostMem:
    def __init__(self, dev):
        self.fd = os.open(dev, os.O_RDWR | os.O_NOCTTY)
        tty.setraw(self.fd)
        self.drain()

    def drain(self, t=0.3):
        end = time.time() + t
        while time.time() < end:
            if select.select([self.fd], [], [], 0.05)[0]:
                os.read(self.fd, 4096)

    def recv(self, n, timeout):
        buf = b""
        end = time.time() + timeout
        while len(buf) < n and time.time() < end:
            if select.select([self.fd], [], [], 0.05)[0]:
                buf += os.read(self.fd, n - len(buf))
        if len(buf) < n:
            raise TimeoutError("%d of %d reply bytes in %.1f s: %r" % (len(buf), n, timeout, buf))
        return buf

    def send(self, data):
        view = memoryview(data)
        while view:
            n = os.write(self.fd, view)
            view = view[n:]

    def info(self):
        self.send(b"I")
        r = self.recv(23, 5)
        assert r[:2] == ID and r[22:] == b"k", r
        hit, miss, evict, lat, slow = struct.unpack("<IIIHI", r[4:22])
        return {"calibrated": bool(r[2]), "addr_w": r[3], "hits": hit, "misses": miss, "evictions": evict,
                "latency_max_clocks": lat, "slow_over_62": slow}

    def write(self, addr, words):
        for i in range(0, len(words), 4096):
            chunk = words[i:i + 4096]
            self.send(b"W" + struct.pack("<IH", addr + 2 * i, len(chunk)) + struct.pack("<%dH" % len(chunk), *chunk))
            assert self.recv(1, 10 + len(chunk) * 0.001) == b"k"

    def read(self, addr, n):
        out = []
        for i in range(0, n, 4096):
            m = min(4096, n - i)
            self.send(b"R" + struct.pack("<IH", addr + 2 * i, m))
            r = self.recv(2 * m + 1, 10 + m * 0.03)
            assert r[-1:] == b"k"
            out += list(struct.unpack("<%dH" % m, r[:-1]))
        return out

    def test(self, addr, count, stride=1, seed=1, flags=0, timeout=None):
        if timeout is None:
            timeout = 20 + count * 2e-6 * (1 + (4 if stride % 8 == 0 and stride else 0)) * 3
        self.send(b"T" + struct.pack("<IIIHB", addr, count, stride, seed, flags))
        r = self.recv(20, timeout)
        assert r[0:1] == b"T" and r[19:] == b"k", r
        errors, first_adr, first_val, wclk, rclk = struct.unpack("<IIHII", r[1:19])
        return {"errors": errors, "first_error_addr": first_adr, "first_error_value": first_val,
                "write_clocks": wclk, "read_clocks": rclk}


def rate(words, clocks):
    if not clocks:
        return "-"
    return "%6.1f MB/s %5.0f ns/word" % (2 * words / (clocks / CLOCK) / 1e6, clocks / words / CLOCK * 1e9)


def show(name, words, r, skip_w=False, skip_r=False):
    ok = r["errors"] == 0
    print("%-34s %s  errors %d   write %s   read %s" % (
        name, "OK  " if ok else "FAIL", r["errors"], "-" if skip_w else rate(words, r["write_clocks"]),
        "-" if skip_r else rate(words, r["read_clocks"])))
    if not ok:
        print("    first error at %#x: read %#06x" % (r["first_error_addr"], r["first_error_value"]))
    return ok


def suite(hm, full):
    ok = True
    inf = hm.info()
    print("info:", inf)
    if not inf["calibrated"]:
        print("FAIL: the DDR3 is not calibrated")
        return False
    # spot checks: words at addresses all over the 256 MB (address lines)
    spots = [0x0, 0x100, 0x3FFFF0, 0x400000, 0x1000000, 0x8000000, MEM_BYTES - 0x20]
    spots += [1 << b for b in range(4, 28)]
    spots = [a for a in dict.fromkeys(spots) if a + 16 <= MEM_BYTES]    # every address once (a later pattern would overwrite an earlier one), inside the memory
    bad = 0
    for i, a in enumerate(spots):
        w = [(0xA000 + i * 16 + k) & 0xFFFF for k in range(8)]
        hm.write(a, w)
    for i, a in enumerate(spots):
        w = [(0xA000 + i * 16 + k) & 0xFFFF for k in range(8)]
        r = hm.read(a, 8)
        if r != w:
            bad += 1
            print("    spot %#x: wrote %s read %s" % (a, ["%04x" % x for x in w], ["%04x" % x for x in r]))
    print("%-34s %s  (%d addresses, 8 words each, one per address bit)" % ("spot checks over the %d MB" % (MEM_BYTES >> 20), "OK  " if not bad else "FAIL", len(spots)))
    ok &= not bad
    # self tests: sequential, one word per line, and the conflict pattern of the cache
    n = 1 << 20
    ok &= show("sequential 1M words (2 MB)", n, hm.test(0x0, n, 1, 0x1111))
    ok &= show("stride 8 words (a miss per word)", 1 << 18, hm.test(0x0, 1 << 18, 8, 0x2222), False, False)
    ok &= show("stride 4096 words (8 KB: conflicts)", 1 << 16, hm.test(0x0, 1 << 16, 4096, 0x3333))
    if MEM_BYTES > 0x8000000 + 2 * n:
        ok &= show("sequential 1M words at 128 MB", n, hm.test(0x8000000, n, 1, 0x4444))
    else:
        ok &= show("sequential 1M words at the top", n, hm.test(MEM_BYTES - 2 * n, n, 1, 0x4444))
    if full:
        total = MEM_BYTES // 2
        ok &= show("whole memory, 128M words", total, hm.test(0x0, total, 1, 0x5555, timeout=600))
        # retention: write, wait, read
        r = hm.test(0x0, 1 << 24, 1, 0x6666, flags=2)
        print("retention: wrote 32 MB, waiting 10 s ...")
        time.sleep(10)
        ok &= show("retention read after 10 s", 1 << 24, hm.test(0x0, 1 << 24, 1, 0x6666, flags=1), True, False)
    print("final:", hm.info())
    print("ALL OK" if ok else "SOME FAILED")
    return ok


def num(s):
    return int(s, 0)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--dev", default="/tmp/cpu11/ch0", help="channel 0 of the link")
    ap.add_argument("--id", default="D3", help="the first two bytes of the reply to I: D3 (DDR3), SD (SDRAM)")
    ap.add_argument("--clock", type=float, default=100.0, help="clock of the bridge, MHz (for the rates)")
    ap.add_argument("--mem-bytes", type=num, default=1 << 28, help="size of the memory (the suite stays inside it)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("info")
    w = sub.add_parser("write"); w.add_argument("addr", type=num); w.add_argument("words", type=num, nargs="+")
    r = sub.add_parser("read");  r.add_argument("addr", type=num); r.add_argument("count", type=num)
    t = sub.add_parser("test");  t.add_argument("addr", type=num); t.add_argument("count", type=num)
    t.add_argument("--stride", type=num, default=1); t.add_argument("--seed", type=num, default=1)
    t.add_argument("--flags", type=num, default=0, help="1 skip the write phase, 2 skip the read phase")
    s = sub.add_parser("suite"); s.add_argument("--full", action="store_true", help="also the whole 256 MB and a retention test")
    a = ap.parse_args()
    global CLOCK, MEM_BYTES, ID
    CLOCK, MEM_BYTES, ID = a.clock * 1e6, a.mem_bytes, a.id.encode()
    hm = HostMem(a.dev)
    if a.cmd == "info":
        print(hm.info())
    elif a.cmd == "write":
        hm.write(a.addr, a.words)
        print("ok")
    elif a.cmd == "read":
        words = hm.read(a.addr, a.count)
        for i in range(0, len(words), 8):
            print("%08x: %s" % (a.addr + 2 * i, " ".join("%04x" % x for x in words[i:i + 8])))
    elif a.cmd == "test":
        r = hm.test(a.addr, a.count, a.stride, a.seed, a.flags)
        show("test", a.count, r, bool(a.flags & 1), bool(a.flags & 2))
        return 0 if r["errors"] == 0 else 1
    elif a.cmd == "suite":
        return 0 if suite(hm, a.full) else 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
