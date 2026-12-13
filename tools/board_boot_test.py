#!/usr/bin/env python3
"""Boot test of a board running the bootstrap loader (boards/qa7, target vm2_boot).

Start the bridge with the test tape first:
    tools/cpu11_mux.py run /dev/ttyUSB0 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid \\
        --lda lib/soc/tst/boot_test.tape
then:
    tools/board_boot_test.py --pidfile /tmp/cpu11.pid [--link-dir /tmp/cpu11]

The script rewinds the tape (SIGHUP) and resets the PDP-11 (SIGUSR1, warm reset). The bootstrap loader
starts, pulls the 57 byte tape through the reader on channel 1, jumps to the program and the program
prints LOADED and '@' on the console (channel 0). The test can be repeated any time.
Exit status 0 if the text arrives.
"""
import argparse
import os
import select
import signal
import sys
import time
import tty


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--pidfile", required=True)
    ap.add_argument("--link-dir", default="/tmp/cpu11")
    ap.add_argument("--timeout", type=float, default=15.0)
    ap.add_argument("--expect", default="LOADED\r\n@", help="text of the console after the load")
    args = ap.parse_args()
    with open(args.pidfile) as f:
        pid = int(f.read().strip())
    os.kill(pid, 0)
    fd = os.open(os.path.join(args.link_dir, "ch0"), os.O_RDWR | os.O_NOCTTY)
    tty.setraw(fd)
    end = time.time() + 0.3                                  # drop what is still in the pipe
    while time.time() < end:
        if select.select([fd], [], [], 0.05)[0]:
            os.read(fd, 4096)
    os.kill(pid, signal.SIGHUP)                              # rewind the tape
    time.sleep(0.3)
    t0 = time.time()
    os.kill(pid, signal.SIGUSR1)                             # warm reset: the loader starts
    want = args.expect.encode()
    got = b""
    while time.time() - t0 < args.timeout and want not in got:
        if select.select([fd], [], [], 0.05)[0]:
            got += os.read(fd, 4096)
    ok = want in got
    print("%s  console after the reset (%.1f s): %r" % ("OK  " if ok else "FAIL", time.time() - t0, got))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
