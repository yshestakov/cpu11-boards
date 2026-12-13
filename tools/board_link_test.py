#!/usr/bin/env python3
"""Link test of a board running wb_soc with MUX = 1 (for example boards/qa7, target vm2_mux).

Start the bridge first:   tools/cpu11_mux.py run /dev/ttyUSB0 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid
then:                     tools/board_link_test.py [--link-dir /tmp/cpu11] [--pidfile /tmp/cpu11.pid] [--pi-digits 30]

The pid file is used to send the reset requests (signals) to the bridge. Without --pidfile the
bridge is looked up by its command line (a process started as `python .../cpu11_mux.py run`), which
fails if there are several.

Checks (the board must run the vm2 test program, see lib/soc/tst):
  1. channel 2 is an echo (qa7 bring-up top): text, ESC/0xFF/0x80 bytes, all 256 byte values, 20000 random bytes
  2. a warm reset request over the link restarts the PDP-11, its banner appears on channel 0
  3. typing 0 gives the next prompt, a number of digits makes the PDP-11 calculate and print PI
  4. a power reset request restarts it again
  5. channel 1 does not send anything back
Exit status 0 if all checks pass.
"""
import argparse
import os
import random
import select
import signal
import subprocess
import sys
import time
import tty

PI = b"31415926535897932384626433832795028841971693993751"


def opn(path):
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY)
    tty.setraw(fd)
    return fd


def rd(fd, n=None, t=2.0, until=None):
    got, end = b"", time.time() + t
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            got += os.read(fd, 4096)
            if n is not None and len(got) >= n:
                break
            if until and until in got:
                break
    return got


def show(b):
    return b.replace(b"\r", b"").replace(b"\n", b"|")


def bridge_pid(pidfile):
    if pidfile:
        with open(pidfile) as f:
            pid = int(f.read().strip())
        os.kill(pid, 0)                              # raises if it is gone
        return pid
    # the command line must START with the interpreter, so a shell that merely mentions the name does not match
    out = subprocess.run(["pgrep", "-f", r"^[^ ]*python[0-9.]* [^ ]*cpu11_mux\.py run"],
                         capture_output=True, text=True).stdout.split()
    pids = [int(x) for x in out if int(x) != os.getpid()]
    if len(pids) != 1:
        sys.exit("board_link_test: found %d bridge processes, use --pidfile" % len(pids))
    return pids[0]


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--link-dir", default="/tmp/cpu11")
    ap.add_argument("--pidfile", help="pid file of the bridge (cpu11_mux.py run --pidfile)")
    ap.add_argument("--pi-digits", type=int, default=30)
    args = ap.parse_args()
    ch0, ch1, ch2 = (opn(os.path.join(args.link_dir, "ch%d" % i)) for i in range(3))
    pid = bridge_pid(args.pidfile)
    failed = []

    def check(name, ok, detail=""):
        print("%-4s %s %s" % ("OK" if ok else "FAIL", name, detail))
        if not ok:
            failed.append(name)

    rd(ch0, t=0.3)
    rd(ch2, t=0.3)
    for name, data in (("text", b"hello supervisor"),
                       ("ESC, 0xFF, 0x80", bytes([0x10, 0xFF, 0x80, 0x10, 0x10, 0x41])),
                       ("all 256 values", bytes(range(256)))):
        os.write(ch2, data)
        got = rd(ch2, len(data))
        check("ch2 echo: " + name, got == data, "(%d of %d bytes)" % (len(got), len(data)))
    random.seed(1)
    data = bytes(random.randrange(256) for _ in range(20000))
    got, t0 = b"", time.time()
    for i in range(0, len(data), 200):
        os.write(ch2, data[i:i + 200])
        got += rd(ch2, 200, t=2)
    check("ch2 echo: 20000 random bytes", got == data, "(%d bytes back, %.1f s)" % (len(got), time.time() - t0))

    for kind, sig in (("warm", signal.SIGUSR1), ("power", signal.SIGUSR2)):
        rd(ch0, t=0.3)
        os.kill(pid, sig)
        b = rd(ch0, t=5, until=b"calculation")
        check("%s reset over the link: banner" % kind, b"Press zero to start PI calculation" in b, show(b).decode("ascii", "replace"))
        if kind == "warm":
            os.write(ch0, b"0")
            p = rd(ch0, t=5, until=b"calculate:")
            check("typing 0: next prompt", b"Enter the number of PI-digits" in p, show(p).decode("ascii", "replace"))
            for c in b"%d\r" % args.pi_digits:
                os.write(ch0, bytes([c]))
                time.sleep(0.05)
            out = rd(ch0, t=20, until=PI[:args.pi_digits] + b"|")
            check("PI calculated by the PDP-11 (%d digits)" % args.pi_digits, PI[:args.pi_digits] in out, show(out).decode("ascii", "replace"))

    os.write(ch1, b"reader data")
    check("ch1 sends nothing back", rd(ch1, t=0.5) == b"")
    print("RESULT:", "all checks passed" if not failed else "FAILED: " + ", ".join(failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
