#!/usr/bin/env python3
"""board_console_check - reset the CPU of a board over the link several times and check what the console (channel 0) prints.

For the memory test programs (lib/soc/tst/vm2_memtest.s prints M W V OK, the MMU test of the vm3 / f11 prints M W V OK too) that run from the SDRAM or the DDR3:

    tools/cpu11_mux.py run /dev/ttyUSB2 --channels 4 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid &
    tools/board_console_check.py --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid --expect MWVOK --runs 4

Each run: a warm reset request (SIGUSR1 to the bridge), then the console is read for up to --timeout seconds until the expected text arrives.
Prints one line per run and `ALL OK` or `SOME FAILED`; exit status 0 if every run found the text.
"""
import argparse
import os
import select
import signal
import sys
import time
import tty


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--link-dir", default="/tmp/cpu11")
    ap.add_argument("--pidfile", required=True, help="pid file of the bridge (cpu11_mux.py run --pidfile)")
    ap.add_argument("--expect", required=True, help="the text the console must print after a reset (for example MWVOK)")
    ap.add_argument("--runs", type=int, default=4)
    ap.add_argument("--timeout", type=float, default=20.0, help="seconds to wait for the text in each run")
    ap.add_argument("--power", action="store_true", help="a power reset request (SIGUSR2) instead of a warm one")
    a = ap.parse_args()
    fd = os.open(os.path.join(a.link_dir, "ch0"), os.O_RDWR | os.O_NOCTTY)
    tty.setraw(fd)
    pid = int(open(a.pidfile).read().split()[0])
    want = a.expect.encode()
    ok = True
    for run in range(1, a.runs + 1):
        while select.select([fd], [], [], 0.3)[0]:        # drop what is left
            os.read(fd, 4096)
        os.kill(pid, signal.SIGUSR2 if a.power else signal.SIGUSR1)
        got, t0 = b"", time.time()
        while time.time() - t0 < a.timeout and want not in got:
            if select.select([fd], [], [], 0.1)[0]:
                got += os.read(fd, 4096)
        found = want in got
        ok &= found
        print("%s run %d: %.1f s, console %r" % ("ok  " if found else "FAIL", run, time.time() - t0, got[-60:]))
    print("ALL OK" if ok else "SOME FAILED")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
