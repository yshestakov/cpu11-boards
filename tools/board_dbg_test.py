#!/usr/bin/env python3
"""board_dbg_test - the test of the debug module on a board that runs the counting loop of the demo images
(lib/soc/tst/dbg_demo_*.mem: INC R0 at 1006, MOV R0,@#3000 at 1010, BR at 1014, priority 0, SP 2000).

Needs the bridge with the debug channel (cpu11_mux.py run ... --channels 5 --link-dir /tmp/cpu11) and cpu11_gdb.py on it:

    .venv/bin/python tools/cpu11_gdb.py --dev /tmp/cpu11/ch4 --listen 127.0.0.1:3367 &
    .venv/bin/python tools/board_dbg_test.py [--port 3367] [--soak]

Checks (all over the GDB protocol): attach, Ctrl-C of a free run, a hardware breakpoint (RUN: single stepping with compare), a write watchpoint
in free run (the debug interrupt, no stepping), memory and register access; --soak adds 300 Ctrl-C stops, 200 breakpoint stops, 100 free run
watchpoint stops and 40 random memory blocks. Prints one line per check and `ALL OK` or `SOME FAILED`; exit status 0 on success.
"""
import argparse
import os
import random
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rsp_client  # noqa: E402

LOOP = (0o1006, 0o1010, 0o1014)
ok = True


def check(what, cond):
    global ok
    print(("ok   " if cond else "FAIL ") + what)
    ok = ok and bool(cond)


def in_loop(r):
    return 0o1006 <= r["pc"] <= 0o1014 and r["sp"] == 0o2000


def basic(c):
    r = c.regs()
    check("attached: stopped in the loop, SP 2000", in_loop(r))
    bad = 0
    for i in range(10):
        c.cont_nowait()
        time.sleep(0.05)
        c.interrupt()
        st = c.wait_stop(timeout=5)
        if st["signal"] != 2 or not in_loop(c.regs()):
            bad += 1
    check("10 free runs stopped by Ctrl-C, SP 2000 and the PC in the loop each time", bad == 0)
    c.set_break(0o1010)
    prev, bad = None, 0
    for i in range(5):
        st = c.cont(timeout=10)
        r = c.regs()
        if (st["signal"], st["kind"], r["pc"]) != (5, "hwbreak", 0o1010) or (prev is not None and r["r0"] != (prev + 1) & 0xFFFF):
            bad += 1
        prev = r["r0"]
        c.step(timeout=10)                                 # off the breakpoint address, as GDB does
    check("5 breakpoint stops at 1010 with R0 counting every iteration", bad == 0)
    c.clear_break(0o1010)
    c.set_watch(0o3000, "w", 2)
    st = c.cont(timeout=10)
    r = c.regs()
    check("write watchpoint at 3000 in free run: %s pc %o" % (st, r["pc"]), (st["kind"], st["addr"]) == ("watch", 0o3000) and r["pc"] in (0o1014, 0o1006, 0o1010))
    w = int.from_bytes(c.read_mem(0o3000, 2), "little")
    check("the watched word equals R0 (%o %o)" % (w, r["r0"]), w == r["r0"])
    c.clear_watch(0o3000, "w", 2)
    c.write_mem(0o4000, bytes(range(64)))
    check("64 bytes of memory write and read", c.read_mem(0o4000, 64) == bytes(range(64)))
    r = c.regs()
    r["r3"] = 0o123456
    c.set_regs(r)
    check("register write", c.regs()["r3"] == 0o123456)


def soak(c):
    t0, bad = time.time(), 0
    for i in range(300):
        c.cont_nowait()
        time.sleep(random.uniform(0.0, 0.08))
        c.interrupt()
        st = c.wait_stop(timeout=5)
        if st["signal"] != 2 or not in_loop(c.regs()):
            bad += 1
    check("300 Ctrl-C stops at random moments: %d bad (%.0f s)" % (bad, time.time() - t0), bad == 0)
    c.set_break(0o1010)
    t0, bad, prev = time.time(), 0, None
    for i in range(200):
        st = c.cont(timeout=10)
        r = c.regs()
        if (st["kind"], r["pc"]) != ("hwbreak", 0o1010) or (prev is not None and r["r0"] != (prev + 1) & 0xFFFF):
            bad += 1
        prev = r["r0"]
        c.step(timeout=10)
    c.clear_break(0o1010)
    check("200 breakpoint stops: %d bad (%.0f s)" % (bad, time.time() - t0), bad == 0)
    c.set_watch(0o3000, "w", 2)
    t0, bad, prev = time.time(), 0, None
    for i in range(100):
        st = c.cont(timeout=10)
        r = c.regs()
        if (st["kind"], st["addr"]) != ("watch", 0o3000) or (prev is not None and r["r0"] != (prev + 1) & 0xFFFF):
            bad += 1
        prev = r["r0"]
    c.clear_watch(0o3000, "w", 2)
    check("100 free run write watchpoint stops, R0 +1 each time: %d bad (%.0f s)" % (bad, time.time() - t0), bad == 0)
    t0, bad = time.time(), 0
    for i in range(40):
        n = random.choice([1, 2, 7, 63, 64, 65, 200, 1024])
        a = random.randrange(0o4000, 0o4000 + 0o4000 - n)
        data = bytes(random.randrange(256) for _ in range(n))
        c.write_mem(a, data)
        if c.read_mem(a, n) != data:
            bad += 1
    check("40 random memory blocks of 1..1024 bytes: %d bad (%.0f s)" % (bad, time.time() - t0), bad == 0)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=3367)
    ap.add_argument("--soak", action="store_true", help="the long runs as well")
    args = ap.parse_args()
    c = rsp_client.RspClient.connect(args.host, args.port, timeout=10)
    c.supported()
    c.stop_reason()
    basic(c)
    if args.soak:
        soak(c)
    c.detach()
    print("ALL OK" if ok else "SOME FAILED")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
