#!/usr/bin/env python3
"""Echo soak of the console of a board running the t11 test program (target t11_mux or t11_mux_dbg), with the panel.

Start the bridge first (cpu11_mux.py run PORT --link-dir DIR). The script sends all 256 byte values over and over to the
console (channel 0) in chunks of 16 (the console takes one character per 87 us) and checks the echo, with no reset in
between. If the echo stops it reports the round and, if the board has the panel, the state of the LEDs and the last LED
changes before the stall. With the bitstream t11_mux_dbg the panel LEDs 8..14 are the state of the console UART:

    LED8 tx IE   LED9 tx ready   LED10 rx IE   LED11 rx ready   LED12 tx interrupt request   LED13 rx request
    LED14 the request memory of the transmitter (edge detector, cleared by the acknowledge)

Exit status 0: no stall in the limits, 1: a stall (the state is printed), 2: usage or connection problem.
"""
import argparse
import collections
import os
import select
import sys
import time
import tty

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import panel_proto as pp                                      # noqa: E402

LED_NAMES = ["TMR", "SLOW", "HALT", "ACLO", "DCLO", "RST", "PWR", "INT7",
             "txIE", "txRDY", "rxIE", "rxRDY", "txREQ", "rxREQ", "txMEM"]


def open_raw(path):
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY)
    tty.setraw(fd)
    return fd


def read_for(fd, n, timeout):
    got = b""
    end = time.time() + timeout
    while len(got) < n and time.time() < end:
        if select.select([fd], [], [], 0.02)[0]:
            got += os.read(fd, 4096)
    return got


def led_line(state):
    bits = state.leds()
    return " ".join("%s=%s" % (LED_NAMES[i] if i < len(LED_NAMES) else "LED%d" % i, "?" if b is None else b)
                    for i, b in enumerate(bits))


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0], formatter_class=argparse.RawDescriptionHelpFormatter,
                                 epilog=__doc__)
    ap.add_argument("--link-dir", default="/tmp/cpu11")
    ap.add_argument("--rounds", type=int, default=2000, help="rounds of 256 characters (default 2000, about 8 minutes)")
    ap.add_argument("--seconds", type=float, default=0, help="stop after this time (default: no limit)")
    ap.add_argument("--no-panel", action="store_true", help="do not read the panel")
    ap.add_argument("--timeout", type=float, default=2.0, help="seconds to wait for the echo of a chunk")
    args = ap.parse_args(argv)

    try:
        ch0 = open_raw(os.path.join(args.link_dir, "ch0"))
    except OSError as e:
        print("cannot open the console channel: %s" % e, file=sys.stderr)
        return 2
    panel = None
    events = collections.deque(maxlen=80)
    t0 = time.time()
    try:
        if not args.no_panel:
            try:
                panel = pp.PanelClient.open(os.path.join(args.link_dir, "ch3"))
                panel.listeners.append(lambda ev: events.append((time.time() - t0, ev)))
                panel.connect(timeout=3.0)
                print("panel: board %s, CPU %s, %s LEDs" % (panel.state.board_name, panel.state.cpu_name, panel.state.n_leds))
                print("       " + led_line(panel.state))
            except (OSError, TimeoutError) as e:
                print("no panel (%s), going on without it" % e)
                panel = None
        read_for(ch0, 4096, 0.3)                              # drop what is in the pipe
        data = bytes(range(256))
        total = 0
        for rnd in range(args.rounds):
            for i in range(0, 256, 16):
                chunk = data[i:i + 16]
                os.write(ch0, chunk)
                got = read_for(ch0, len(chunk), args.timeout)
                total += len(got)
                if panel:
                    panel.pump(0.0)
                if got != chunk:
                    print("\nSTALL in round %d, chunk %d, after %d characters (%.0f s): echoed %d of %d, %r"
                          % (rnd, i // 16, total, time.time() - t0, len(got), len(chunk), got))
                    # does it recover?
                    os.write(ch0, chunk)
                    again = read_for(ch0, len(chunk), args.timeout)
                    print("the same chunk again: echoed %d of %d (%s)" % (len(again), len(chunk),
                          "recovered" if again == chunk else "no recovery"))
                    if panel:
                        for k in range(3):
                            panel.pump(0.5)
                        print("panel state at the stall:\n  " + led_line(panel.state))
                        print("last LED changes (time since start, event):")
                        for t, ev in list(events)[-30:]:
                            if ev[0] == "led":
                                nib, val = ev[1], ev[2]
                                names = ["%s=%d" % (LED_NAMES[4 * nib + b] if 4 * nib + b < len(LED_NAMES) else "LED%d" % (4 * nib + b),
                                                     (val >> b) & 1) for b in range(4)]
                                print("  %7.2f  nibble %d = %x  (%s)" % (t, nib, val, " ".join(names)))
                    return 1
            if rnd % 100 == 0:
                print("round %d ok, %d characters, %.0f s" % (rnd, total, time.time() - t0), flush=True)
            if args.seconds and time.time() - t0 > args.seconds:
                break
        print("no stall in %d characters (%.0f s)" % (total, time.time() - t0))
        return 0
    finally:
        os.close(ch0)
        if panel:
            panel.close()


if __name__ == "__main__":
    sys.exit(main())
