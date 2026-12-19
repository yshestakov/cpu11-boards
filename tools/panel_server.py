#!/usr/bin/env python3
"""panel_server - web server for the virtual GPIO panel (used by `cpu11_panel.py serve`).

One process owns the panel channel (DIR/ch3 of cpu11_mux.py) and serves any number of browsers:

    GET /ws            WebSocket, JSON messages (below)
    GET /api/state     the same state as one JSON document
    GET /              the WebUI: index.html of --static DIR (tools/panel_web if it exists), else a built-in page
                       that describes the protocol

Messages, server to client (sent on connect and after every change, always the whole state):
    {"type": "state", "link": true, "info": {"board": "qa7", "cpu": "vm2", "pll_mhz": 95, "leds": 8, "keys": 5,
              "memory": "DDR3", "memory_bytes": 268435456, "window_bytes": 2097152},
     "leds": [1, 0, ...], "keys": [0, 0, ...], "virtual": [false, ...], "labels": {...}}
      link      the panel answers (false: no answer to the periodic request)
      leds, keys  null for a signal not received yet; keys are the effective keys (physical OR virtual)
      virtual   the keys held by the web server
    {"type": "error", "message": "..."}

Client to server:
    {"cmd": "press", "key": 3}            {"cmd": "release", "key": 3}       {"cmd": "release"}  (all)
    {"cmd": "tap", "key": 3, "ms": 200}   {"cmd": "keys", "mask": 5}         {"cmd": "refresh"}

The server keeps the virtual presses, asks for a report of all nibbles every `refresh` seconds (it repairs
lost bytes and detects that the FPGA was reset: virtual presses it lost are sent again).
There is no authentication: the default is to listen on 127.0.0.1, use an ssh tunnel for remote access.
"""
import asyncio
import json
import os
import time

from aiohttp import WSMsgType, web

import panel_proto as pp

HERE = os.path.dirname(os.path.abspath(__file__))
MAX_TAP_MS = 5000

PLACEHOLDER = """<!doctype html>
<meta charset="utf-8"><title>cpu11 panel</title>
<body style="font-family: monospace">
<h3>cpu11 panel server</h3>
<p>The WebUI is not installed (no index.html in the static directory). The server works: WebSocket
<code>/ws</code>, state as JSON <code>/api/state</code>.</p>
<pre id="s">connecting...</pre>
<script>
const ws = new WebSocket((location.protocol == "https:" ? "wss://" : "ws://") + location.host + "/ws");
ws.onmessage = e => { document.getElementById("s").textContent = JSON.stringify(JSON.parse(e.data), null, 1); };
ws.onclose = () => { document.getElementById("s").textContent += "\\n(closed)"; };
</script>
"""


class PanelServer:
    def __init__(self, fd, static_dir=None, labels=None, refresh=5.0, answer_timeout=2.0):
        self.fd = fd
        self.state = pp.PanelState()
        self.virtual = 0
        self.labels = labels or {}
        self.refresh = refresh
        self.answer_timeout = answer_timeout
        self.static_dir = static_dir
        self.clients = set()
        self.momentary = {}                # client -> keys it pressed as momentary (released when it leaves)
        self.link = False
        self.last_req = 0.0
        self.stats_interval = 1.0          # seconds between two requests for the statistics once a record has come
        self.stats_probes = 0              # requests sent before the first record (a bitstream without statistics never answers)
        self.last_stats_req = 0.0
        self.pending_since = None          # time of the oldest request that has no answer yet
        self.loop = None
        self.tasks = []
        self.app = web.Application()
        self.app.add_routes([web.get("/ws", self.ws_handler), web.get("/api/state", self.api_state)])
        if static_dir and os.path.isdir(static_dir):
            self.app.add_routes([web.get("/", self.index)])
            self.app.router.add_static("/", static_dir)
        else:
            self.app.add_routes([web.get("/", self.placeholder)])

    # -- the panel channel ------------------------------------------------------------------
    def snapshot(self):
        st = self.state
        n_keys = st.n_keys if st.n_keys is not None else 0
        return {
            "type": "state",
            "link": self.link,
            "info": {"board": st.board_name, "cpu": st.cpu_name, "pll_mhz": st.pll_mhz, "leds": st.n_leds, "keys": st.n_keys,
                     "memory": st.mem_name, "memory_clock_mhz": st.mem_clock_mhz, "cache": st.cache_text, "cache_bytes": st.cache_bytes, "memory_bytes": st.mem_bytes, "window_bytes": st.win_bytes},
            "stats": st.stats,
            "stats_text": pp.stats_text(st.stats, pp.stats_clk_ns(st)) if st.stats else None,
            "leds": st.leds() if st.n_leds is not None else [],
            "keys": st.keys() if st.n_keys is not None else [],
            "virtual": [bool((self.virtual >> i) & 1) for i in range(n_keys)],
            "labels": self.labels,
        }

    def write(self, data):
        try:
            os.write(self.fd, data)
        except OSError:
            self.link = False

    def request(self, info=False):
        self.last_req = time.time()
        if self.pending_since is None:
            self.pending_since = self.last_req
        self.write((pp.cmd_report_info() if info else b"") + pp.cmd_report_all())

    def on_readable(self):
        try:
            data = os.read(self.fd, 4096)
        except OSError:
            data = b""
        if not data:
            self.loop.remove_reader(self.fd)
            self.link = False
            self.loop.create_task(self.broadcast())
            return
        self.pending_since = None
        events = self.state.feed(data)
        changed = bool(events)
        if not self.link:
            self.link = True
            changed = True
        if self.state.complete() and self.virtual:
            self.resync_virtual()
        if changed:
            self.loop.create_task(self.broadcast())

    def resync_virtual(self):
        """The FPGA forgot the virtual presses (it was reset): send them again."""
        keys = self.state.keys()
        lost = [i for i in range(len(keys)) if (self.virtual >> i) & 1 and keys[i] == 0]
        if lost:
            self.write(pp.cmd_keys(self.virtual, self.state.n_keys))

    async def link_task(self):
        """Ask for INFO until it comes, then for a report every `refresh` seconds; no answer - the link is down."""
        while True:
            now = time.time()
            if not self.state.complete():
                self.request(info=True)
            elif now - self.last_req >= self.refresh:
                self.request()
            if self.state.complete() and ((self.state.stats_seq and now - self.last_stats_req >= self.stats_interval) or
                                          (not self.state.stats_seq and self.stats_probes < 3 and now - self.last_stats_req >= 2.0)):
                self.last_stats_req = now                       # the first requests only find out whether there is a record at all
                self.stats_probes += 0 if self.state.stats_seq else 1
                self.write(pp.cmd_report_stats())
            await asyncio.sleep(0.5 if not self.state.complete() else min(0.5, self.refresh))
            if self.link and self.pending_since is not None and time.time() - self.pending_since > self.answer_timeout:
                self.link = False
                await self.broadcast()

    # -- keys -------------------------------------------------------------------------------
    def set_virtual(self, mask):
        n = self.state.n_keys or 0
        self.virtual = mask & ((1 << n) - 1)
        self.write(pp.cmd_keys(self.virtual, n))

    async def command(self, msg, owner=None):
        """Run one command of a client, return an error text or None."""
        cmd = msg.get("cmd")
        n = self.state.n_keys
        if cmd == "refresh":
            self.request(info=True)
            return None
        if n is None:
            return "the panel has not answered yet"

        def key_of(m):
            k = m.get("key")
            if not isinstance(k, int) or isinstance(k, bool) or not 0 <= k < n:
                raise ValueError("key must be a number 0..%d" % (n - 1))
            return k

        try:
            if cmd == "press":
                k = key_of(msg)
                mom = msg.get("momentary", False)
                if not isinstance(mom, bool):
                    raise ValueError("momentary must be true or false")
                self.set_virtual(self.virtual | (1 << k))
                if mom and owner is not None:
                    self.momentary.setdefault(owner, set()).add(k)
            elif cmd == "release":
                if "key" in msg and msg["key"] != "all":
                    k = key_of(msg)
                    self.set_virtual(self.virtual & ~(1 << k))
                    for keys in self.momentary.values():
                        keys.discard(k)
                else:
                    self.set_virtual(0)
                    self.momentary.clear()
            elif cmd == "tap":
                k = key_of(msg)
                ms = msg.get("ms", 100)
                if not isinstance(ms, (int, float)) or isinstance(ms, bool) or not 0 < ms <= MAX_TAP_MS:
                    raise ValueError("ms must be 1..%d" % MAX_TAP_MS)
                self.set_virtual(self.virtual | (1 << k))
                self.loop.create_task(self.release_later(k, ms / 1000.0))
            elif cmd == "keys":
                mask = msg.get("mask")
                if not isinstance(mask, int) or isinstance(mask, bool) or mask < 0:
                    raise ValueError("mask must be a non-negative number")
                self.set_virtual(mask)
                self.momentary.clear()
            else:
                return "unknown command %r" % (cmd,)
        except ValueError as e:
            return str(e)
        await self.broadcast()
        return None

    async def release_later(self, key, seconds):
        await asyncio.sleep(seconds)
        self.set_virtual(self.virtual & ~(1 << key))
        await self.broadcast()

    # -- web --------------------------------------------------------------------------------
    async def broadcast(self):
        if not self.clients:
            return
        text = json.dumps(self.snapshot())
        for ws in list(self.clients):
            try:
                await ws.send_str(text)
            except (ConnectionResetError, RuntimeError):
                self.clients.discard(ws)

    async def ws_handler(self, request):
        ws = web.WebSocketResponse(heartbeat=20)
        await ws.prepare(request)
        self.clients.add(ws)
        try:
            await ws.send_str(json.dumps(self.snapshot()))
            async for m in ws:
                if m.type != WSMsgType.TEXT:
                    continue
                try:
                    msg = json.loads(m.data)
                    if not isinstance(msg, dict):
                        raise ValueError("a JSON object is expected")
                except ValueError as e:
                    await ws.send_str(json.dumps({"type": "error", "message": "bad message: %s" % e}))
                    continue
                err = await self.command(msg, ws)
                if err:
                    await ws.send_str(json.dumps({"type": "error", "message": err}))
        finally:
            self.clients.discard(ws)
            await self.release_momentary(ws)
        return ws

    async def release_momentary(self, ws):
        """A client left: the push buttons it still held are released (a held reset key would hold the reset)."""
        keys = self.momentary.pop(ws, set())
        mine = 0
        for k in keys:
            if not any(k in other for other in self.momentary.values()):
                mine |= 1 << k
        if mine & self.virtual:
            self.set_virtual(self.virtual & ~mine)
            await self.broadcast()

    async def api_state(self, request):
        return web.json_response(self.snapshot())

    async def index(self, request):
        return web.FileResponse(os.path.join(self.static_dir, "index.html"))

    async def placeholder(self, request):
        return web.Response(text=PLACEHOLDER, content_type="text/html")

    # -- life cycle -------------------------------------------------------------------------
    async def start(self, host="127.0.0.1", port=8080):
        self.loop = asyncio.get_running_loop()
        self.loop.add_reader(self.fd, self.on_readable)
        self.runner = web.AppRunner(self.app)
        await self.runner.setup()
        site = web.TCPSite(self.runner, host, port)
        await site.start()
        self.port = site._server.sockets[0].getsockname()[1]
        if host in ("127.0.0.1", "localhost"):
            # a browser may resolve "localhost" to ::1 first (macOS, ssh tunnels): listen there too, if there is IPv6
            try:
                await web.TCPSite(self.runner, "::1", self.port).start()
            except OSError:
                pass
        self.tasks.append(self.loop.create_task(self.link_task()))
        return self.port

    async def stop(self):
        for t in self.tasks:
            t.cancel()
        for ws in list(self.clients):
            await ws.close()
        try:
            self.loop.remove_reader(self.fd)
        except Exception:
            pass
        await self.runner.cleanup()


def default_static():
    d = os.path.join(HERE, "panel_web")
    return d if os.path.isfile(os.path.join(d, "index.html")) else None


async def serve_forever(fd, host, port, static_dir=None, labels=None, refresh=5.0):
    srv = PanelServer(fd, static_dir or default_static(), labels, refresh)
    port = await srv.start(host, port)
    print("panel server on http://%s:%d/  (WebSocket /ws, JSON /api/state)" % (host, port), flush=True)
    if host in ("127.0.0.1", "localhost", "::1"):
        import socket
        print("reachable from this machine only; from another machine use an ssh tunnel:\n"
              "  ssh -L %d:localhost:%d %s\nand open http://localhost:%d/" % (port, port, socket.gethostname(), port), flush=True)
    else:
        print("WARNING: listening on %s, there is no authentication: anyone who can reach this address can press the keys "
              "(and the reset buttons) of the board" % host, flush=True)
    try:
        await asyncio.Event().wait()
    finally:
        await srv.stop()
