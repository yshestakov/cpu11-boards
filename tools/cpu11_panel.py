#!/usr/bin/env python3
"""cpu11_panel - the virtual GPIO panel (LEDs and keys) of a board, for remote work.

Needs cpu11_mux.py running with --channels 4 --link-dir DIR (the panel is channel 3, DIR/ch3) and a
bitstream with the panel channel. The numbers of LEDs and keys and the CPU/PLL are read from the board.

    cpu11_panel.py [--link-dir DIR | --dev PTY] info              CPU, PLL, numbers of LEDs and keys
    cpu11_panel.py show                                          LEDs and keys once
    cpu11_panel.py watch [--seconds N]                           follow the changes
    cpu11_panel.py tap KEY [--ms 100]                            press a key for a while (SW1 = key 0, ...)
    cpu11_panel.py hold KEY                                      press and keep it pressed
    cpu11_panel.py release [KEY|all]                             release a held key (or all)
    cpu11_panel.py keys MASK                                     set all virtual keys, MASK is a number
    cpu11_panel.py serve [--host 127.0.0.1] [--port 8080]        web server: WebUI at /, WebSocket /ws, JSON /api/state
                         [--static DIR] [--refresh 5]            (index.html of DIR, default tools/panel_web)
    cpu11_panel.py serve --demo qa7|de0|nano20k|nano9k|qa7_ddr3        the same with a simulated board, no hardware needed
    cpu11_panel.py stats [--watch SECONDS] [--interval 1]       the counters of the DDR3 cache (hits, misses, longest access)

The FPGA keeps the virtual presses until they change, also after this script ended. It cannot tell
which presses are virtual, so the mask of the held keys is kept in the file DIR/ch3.virtual (or --state FILE);
after reprogramming the FPGA run `release all`. Labels of the signals: --labels FILE with
{"leds": {"0": "LED1"}, "keys": {"0": "SW1"}}.
"""
import argparse
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import panel_proto as pp                                      # noqa: E402


def fmt_bits(bits, on="*", off=".", unknown="?"):
    """MSB first, groups of four."""
    chars = [unknown if b is None else (on if b else off) for b in reversed(bits)]
    groups = []
    while chars:
        groups.insert(0, "".join(chars[-4:]))
        chars = chars[:-4]
    return " ".join(groups)


def describe(state, labels=None):
    labels = labels or {}
    lines = []
    cpu = state.cpu_name or "unknown"
    pll = "%g MHz" % state.pll_mhz if state.pll_mhz else "unknown"
    lines.append("board %s, CPU %s, system clock %s, %s LEDs, %s keys" % (state.board_name or "unknown", cpu, pll, state.n_leds, state.n_keys))
    lines.append("memory %s" % (state.mem_text or "not reported"))
    if state.cache_text:
        lines.append("cache %s" % state.cache_text)
    return "\n".join(lines)


def show(state, labels=None):
    leds, keys = state.leds(), state.keys()
    out = ["LEDs  %s   (LED%d..LED0, * = lit)" % (fmt_bits(leds), len(leds) - 1),
           "keys  %s   (KEY%d..KEY0, * = pressed)" % (fmt_bits(keys), len(keys) - 1)]
    names = (labels or {})
    for kind, bits in (("leds", leds), ("keys", keys)):
        for i, b in enumerate(bits):
            name = names.get(kind, {}).get(str(i))
            if name:
                out.append("  %s%d %s: %s" % (kind[:-1].upper(), i, name, "on" if b else "off"))
    return "\n".join(out)


def state_path(args):
    if args.state:
        return args.state
    if args.link_dir:
        return os.path.join(args.link_dir, "ch%d.virtual" % args.channel)
    return None


def load_mask(path):
    try:
        with open(path) as f:
            return int(f.read().strip() or "0", 0) & 0xFFFF
    except (OSError, ValueError):
        return 0


def save_mask(path, mask):
    if path:
        with open(path, "w") as f:
            f.write("0x%x\n" % mask)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0], formatter_class=argparse.RawDescriptionHelpFormatter,
                                 epilog=__doc__)
    ap.add_argument("--link-dir", default="/tmp/cpu11", help="directory of cpu11_mux.py --link-dir (default /tmp/cpu11)")
    ap.add_argument("--channel", type=int, default=3, help="channel of the panel (default 3)")
    ap.add_argument("--dev", help="the PTY or device of the panel channel instead of --link-dir")
    ap.add_argument("--state", help="file with the mask of the held virtual keys")
    ap.add_argument("--labels", help="JSON file with names of the signals")
    ap.add_argument("--timeout", type=float, default=3.0)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("info")
    sub.add_parser("show")
    st = sub.add_parser("stats")
    st.add_argument("--watch", type=float, default=0, help="repeat for N seconds and print the rates since the last line")
    st.add_argument("--interval", type=float, default=1.0)
    w = sub.add_parser("watch")
    w.add_argument("--seconds", type=float, default=0, help="stop after N seconds (default: until interrupted)")
    t = sub.add_parser("tap")
    t.add_argument("key", type=int)
    t.add_argument("--ms", type=int, default=100)
    h = sub.add_parser("hold")
    h.add_argument("key", type=int)
    r = sub.add_parser("release")
    r.add_argument("key", nargs="?", default="all")
    k = sub.add_parser("keys")
    k.add_argument("mask", type=lambda s: int(s, 0))
    sv = sub.add_parser("serve", help="web server for a WebUI (needs aiohttp)")
    sv.add_argument("--host", default="127.0.0.1", help="listen address (default 127.0.0.1, there is no authentication)")
    sv.add_argument("--port", type=int, default=8080)
    sv.add_argument("--static", help="directory with the WebUI (index.html), default tools/panel_web if present")
    sv.add_argument("--refresh", type=float, default=5.0, help="seconds between two requests for the full state")
    sv.add_argument("--demo", choices=("qa7", "de0", "nano20k", "nano9k", "qa7_ddr3"), help="serve a simulated board instead of the panel channel (to try the WebUI)")
    args = ap.parse_args(argv)

    labels = None
    if args.labels:
        with open(args.labels) as f:
            labels = json.load(f)
    if args.cmd == "serve" and args.demo:
        try:
            import asyncio
            import panel_server
            import panel_demo
        except ImportError as e:
            print("serve needs aiohttp (pip install aiohttp): %s" % e, file=sys.stderr)
            return 2
        demo, fd = panel_demo.DemoPanel.create(args.demo)
        try:
            asyncio.run(panel_server.serve_forever(fd, args.host, args.port, args.static, labels, args.refresh))
        except KeyboardInterrupt:
            pass
        except OSError as e:
            print("cannot listen on %s:%d: %s (try another --port)" % (args.host, args.port, e.strerror or e), file=sys.stderr)
            demo.stop = True
            return 1
        demo.stop = True
        return 0
    dev = args.dev or os.path.join(args.link_dir, "ch%d" % args.channel)
    try:
        client = pp.PanelClient.open(dev)
    except OSError as e:
        print("cannot open %s: %s" % (dev, e), file=sys.stderr)
        return 2
    if args.cmd == "serve":
        try:
            import asyncio
            import panel_server
        except ImportError as e:
            print("serve needs aiohttp (pip install aiohttp): %s" % e, file=sys.stderr)
            return 2
        try:
            asyncio.run(panel_server.serve_forever(client.fd, args.host, args.port, args.static, labels, args.refresh))
        except KeyboardInterrupt:
            pass
        except OSError as e:
            print("cannot listen on %s:%d: %s (try another --port)" % (args.host, args.port, e.strerror or e), file=sys.stderr)
            client.close()
            return 1
        client.close()
        return 0
    spath = None if args.dev and not args.state else state_path(args)
    client.virtual = load_mask(spath) if spath else 0
    try:
        state = client.connect(timeout=args.timeout)
    except TimeoutError as e:
        print(e, file=sys.stderr)
        return 1

    def key_ok(n):
        if not 0 <= n < (state.n_keys or 0):
            print("this board has %s keys (0..%s)" % (state.n_keys, (state.n_keys or 1) - 1), file=sys.stderr)
            return False
        return True

    if args.cmd == "info":
        print(describe(state, labels))
    elif args.cmd == "show":
        print(show(state, labels))
    elif args.cmd == "stats":
        try:
            cur = client.read_stats()
        except TimeoutError as e:
            print(e, file=sys.stderr)
            return 1
        ns = pp.stats_clk_ns(client.state)
        print(pp.stats_text(cur, ns))
        end = time.time() + args.watch
        while time.time() < end:
            t0 = time.time()
            time.sleep(args.interval)
            new = client.read_stats()
            dt = max(time.time() - t0, 1e-3)
            hits, misses = new["hits"] - cur["hits"], new["misses"] - cur["misses"]
            rate = "%.1f %%" % (100.0 * hits / (hits + misses)) if hits + misses else "-"
            print("%6.0f accesses/s, hit rate %s, %d misses/s, %d write-backs/s, longest access %d ns, %d slow" % (
                (hits + misses) / dt, rate, misses / dt, (new["evictions"] - cur["evictions"]) / dt, new["lat_max"] * ns, new["slow"]))
            cur = new
    elif args.cmd == "watch":
        end = time.time() + args.seconds if args.seconds else None
        last = None
        tty = sys.stdout.isatty()
        try:
            while end is None or time.time() < end:
                client.pump(0.2)
                line = "LEDs %s  keys %s" % (fmt_bits(state.leds()), fmt_bits(state.keys()))
                if line != last:
                    if tty:
                        print("\r" + line + "   ", end="", flush=True)
                    else:
                        print("%.2f %s" % (time.time() % 1000, line), flush=True)
                    last = line
        except KeyboardInterrupt:
            pass
        if tty:
            print()
    elif args.cmd == "tap":
        if not key_ok(args.key):
            return 2
        client.tap(args.key, args.ms)
        save_mask(spath, client.virtual)
        print(show(state, labels))
    elif args.cmd == "hold":
        if not key_ok(args.key):
            return 2
        client.press(args.key)
        save_mask(spath, client.virtual)
        client.pump(0.3)
        print(show(state, labels))
    elif args.cmd == "release":
        if args.key == "all":
            client.release()
        else:
            if not key_ok(int(args.key)):
                return 2
            client.release(int(args.key))
        save_mask(spath, client.virtual)
        client.pump(0.3)
        print(show(state, labels))
    elif args.cmd == "keys":
        client.set_virtual(args.mask)
        save_mask(spath, client.virtual)
        client.pump(0.3)
        print(show(state, labels))
    client.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
