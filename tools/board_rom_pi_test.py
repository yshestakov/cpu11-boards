#!/usr/bin/env python3
"""Test of a board that starts from the boot ROM and loads the PI program from an absolute tape (docs/bootrom.md), for example
the QA7 target f11_ddr3_rom. Start the bridge first, the tape is served by it (a read-ahead reader rewinds it by itself after every reset):

  tools/cpu11_mux.py run /dev/ttyUSB0 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid --lda lib/soc/tst/pi_f11.lda
  tools/board_rom_pi_test.py [--link-dir /tmp/cpu11] [--pidfile /tmp/cpu11.pid] [--pi-digits 100] [--loads 3]

For every load (a warm reset, then a power reset, then warm again) it measures the time to the banner, which includes the load of
the tape over the link, types 0 and the number of digits and checks the digits of PI. Exit status 0 if all passed.

--program t11 (the tape lib/soc/tst/t11.lda, the t11 test program): the banner is "Interrupt test..." and "T-11 started, echo test...@",
then the console echoes every byte value typed (in chunks of 16: the console takes one character per 87 us). The T-11 model does not
restart reliably when a reset catches it in the middle of a bus cycle (docs/bootloader.md): a reset is repeated up to --attempts times.
"""
import argparse
import os
import signal
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from board_link_test import PI, bridge_pid, opn, rd, show                       # noqa: E402


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--link-dir", default="/tmp/cpu11")
    ap.add_argument("--pidfile")
    ap.add_argument("--pi-digits", type=int, default=100)
    ap.add_argument("--loads", type=int, default=3, help="number of resets, each loads the tape again")
    ap.add_argument("--banner-timeout", type=float, default=120.0)
    ap.add_argument("--program", choices=("pi", "t11"), default="pi", help="the program on the tape")
    ap.add_argument("--attempts", type=int, default=6, help="t11: how often a reset is repeated until the CPU restarts")
    args = ap.parse_args()
    pid = bridge_pid(args.pidfile)
    ch0 = opn(os.path.join(args.link_dir, "ch0"))
    failed = 0
    for n in range(args.loads):
        kind, sig = (("warm", signal.SIGUSR1), ("power", signal.SIGUSR2))[n % 2]
        if args.program == "t11":
            b, tries, t0 = b"", 0, time.time()
            while tries < args.attempts:
                tries += 1
                rd(ch0, t=0.3)
                t0 = time.time()
                os.kill(pid, sig)
                b = rd(ch0, t=args.banner_timeout, until=b"echo test...@")
                if b"T-11 started, echo test...@" in b:
                    break
            dt = time.time() - t0
            ok = b"Interrupt test..." in b and b"T-11 started, echo test...@" in b
            print("%s reset %d: both messages after %.1f s (the tape was loaded, %d attempt%s): %s"
                  % (kind, n + 1, dt, tries, "" if tries == 1 else "s", "ok" if ok else "MISSING " + show(b).decode("ascii", "replace")))
            failed += not ok
            if ok:
                rd(ch0, t=0.3)
                data, got = bytes(range(256)), b""
                for i in range(0, 256, 16):
                    os.write(ch0, data[i:i + 16])
                    got += rd(ch0, 16, t=2)
                print("  the console echoes all 256 byte values: %s (%d of 256 bytes)" % ("ok" if got == data else "WRONG", len(got)))
                failed += got != data
            continue
        rd(ch0, t=0.3)
        t0 = time.time()
        os.kill(pid, sig)
        b = rd(ch0, t=args.banner_timeout, until=b"calculation")
        dt = time.time() - t0
        ok = b"Press zero to start PI calculation" in b
        print("%s reset %d: banner after %.1f s (the tape was loaded): %s" % (kind, n + 1, dt, "ok" if ok else "MISSING " + show(b).decode("ascii", "replace")))
        failed += not ok
        if not ok:
            continue
        os.write(ch0, b"0")
        p = rd(ch0, t=5, until=b"calculate:")
        if b"Enter the number of PI-digits" not in p:
            print("  no prompt: " + show(p).decode("ascii", "replace"))
            failed += 1
            continue
        for c in b"%d\r" % args.pi_digits:
            os.write(ch0, bytes([c]))
            time.sleep(0.05)
        t1 = time.time()
        out = rd(ch0, t=40, until=PI[:min(args.pi_digits, len(PI))])
        ok = PI[:min(args.pi_digits, len(PI))] in out
        print("  PI, %d digits: %s, %.1f s" % (args.pi_digits, "ok" if ok else "WRONG " + show(out).decode("ascii", "replace")[:120], time.time() - t1))
        failed += not ok
    print("RESULT:", "all passed" if not failed else "%d FAILED" % failed)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
