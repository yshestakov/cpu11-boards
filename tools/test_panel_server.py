#!/usr/bin/env python3
"""Tests of the web server of the panel (tools/panel_server.py): a real aiohttp server on a free port, real
WebSocket clients, and the model of the panel from test_panel_proto.py on the other end of a socket pair.

Run:  .venv/bin/python -m unittest tools/test_panel_server.py -v     (needs aiohttp)
"""
import asyncio
import json
import os
import socket
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

try:
    import aiohttp
    import panel_server
    HAVE_AIOHTTP = True
except ImportError:
    HAVE_AIOHTTP = False
from test_panel_proto import FakePanel                          # noqa: E402


async def until(ws, pred, timeout=3.0):
    """Read messages of the WebSocket until `pred(message)` is true, return it."""
    end = time.time() + timeout
    last = None
    while time.time() < end:
        try:
            m = await ws.receive(timeout=max(0.05, end - time.time()))
        except asyncio.TimeoutError:
            break
        if m.type != aiohttp.WSMsgType.TEXT:
            break
        last = json.loads(m.data)
        if pred(last):
            return last
    raise AssertionError("no matching message, last: %r" % (last,))


@unittest.skipUnless(HAVE_AIOHTTP, "aiohttp is not installed")
class ServerTest(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self, **kw):
        a, b = socket.socketpair()
        self.sock_a, self.sock_b = a, b
        self.panel = FakePanel(b.fileno(), **kw)
        self.panel.leds = 0xA5
        self.server = panel_server.PanelServer(a.fileno(), refresh=0.4, answer_timeout=0.6, **self.static())
        self.port = await self.server.start("127.0.0.1", 0)
        self.session = aiohttp.ClientSession()
        self.url = "http://127.0.0.1:%d" % self.port

    def static(self):
        return {}

    async def asyncTearDown(self):
        await self.session.close()
        await self.server.stop()
        self.panel.stop = True
        self.panel.thread.join(1)
        self.sock_a.close()
        self.sock_b.close()

    async def connect(self):
        ws = await self.session.ws_connect(self.url + "/ws")
        st = await until(ws, lambda m: m["type"] == "state" and m["link"] and m["leds"] and None not in m["leds"] + m["keys"])
        return ws, st

    async def test_state_on_connect(self):
        ws, st = await self.connect()
        self.assertEqual(st["info"], {"board": "qa7", "cpu": "vm2", "pll_mhz": 95, "leds": 8, "keys": 5,
                                      "memory": None, "memory_clock_mhz": None, "cache": None, "cache_bytes": None, "memory_bytes": None, "window_bytes": None})       # this FPGA does not send the memory record
        self.assertEqual(st["leds"], [1, 0, 1, 0, 0, 1, 0, 1])
        self.assertEqual(st["keys"], [0] * 5)
        self.assertEqual(st["virtual"], [False] * 5)
        await ws.close()

    async def test_led_change_reaches_every_client(self):
        ws1, _ = await self.connect()
        ws2, _ = await self.connect()
        self.panel.set_led(0x3C)
        for ws in (ws1, ws2):
            st = await until(ws, lambda m: m["type"] == "state" and m["leds"] == [0, 0, 1, 1, 1, 1, 0, 0])
        await ws1.close()
        await ws2.close()

    async def test_press_release_tap(self):
        ws, _ = await self.connect()
        await ws.send_str(json.dumps({"cmd": "press", "key": 3}))
        st = await until(ws, lambda m: m["type"] == "state" and m["keys"] == [0, 0, 0, 1, 0])
        self.assertEqual(st["virtual"], [False, False, False, True, False])
        self.assertEqual(self.panel.effective(), 8)
        await ws.send_str(json.dumps({"cmd": "press", "key": 4}))
        await until(ws, lambda m: m["type"] == "state" and m["keys"] == [0, 0, 0, 1, 1])
        await ws.send_str(json.dumps({"cmd": "release", "key": 3}))
        await until(ws, lambda m: m["type"] == "state" and m["keys"] == [0, 0, 0, 0, 1])
        await ws.send_str(json.dumps({"cmd": "tap", "key": 1, "ms": 150}))
        await until(ws, lambda m: m["type"] == "state" and m["keys"] == [0, 1, 0, 0, 1])
        await until(ws, lambda m: m["type"] == "state" and m["keys"] == [0, 0, 0, 0, 1])      # key 4 still held
        await ws.send_str(json.dumps({"cmd": "release"}))
        await until(ws, lambda m: m["type"] == "state" and m["keys"] == [0] * 5)
        self.assertEqual(self.panel.effective(), 0)
        await ws.close()

    async def test_virtual_press_of_a_key_that_is_already_down_is_reported(self):
        ws, _ = await self.connect()
        self.panel.phys = 1 << 2                              # physically pressed: the effective keys do not change
        self.panel.report_all()
        await until(ws, lambda m: m["type"] == "state" and m["keys"][2] == 1)
        await ws.send_str(json.dumps({"cmd": "press", "key": 2}))
        st = await until(ws, lambda m: m["type"] == "state" and m["virtual"][2] is True)
        self.assertEqual(st["keys"][2], 1)
        await ws.close()

    async def test_momentary_press_is_released_when_the_client_leaves(self):
        ws1, _ = await self.connect()
        ws2, _ = await self.connect()
        await ws1.send_str(json.dumps({"cmd": "press", "key": 0, "momentary": True}))     # a push button
        await ws1.send_str(json.dumps({"cmd": "press", "key": 3}))                        # a switch: stays
        await until(ws2, lambda m: m["type"] == "state" and m["keys"] == [1, 0, 0, 1, 0])
        await ws1.close()
        st = await until(ws2, lambda m: m["type"] == "state" and m["keys"][0] == 0)
        self.assertEqual(st["keys"], [0, 0, 0, 1, 0])
        self.assertEqual(self.panel.effective(), 8)
        await ws2.close()

    async def test_a_key_two_clients_hold_is_released_when_the_last_one_leaves(self):
        ws1, _ = await self.connect()
        ws2, _ = await self.connect()
        await ws1.send_str(json.dumps({"cmd": "press", "key": 1, "momentary": True}))
        await ws2.send_str(json.dumps({"cmd": "press", "key": 1, "momentary": True}))
        await until(ws2, lambda m: m["type"] == "state" and m["keys"][1] == 1)
        await asyncio.sleep(0.2)
        await ws1.close()
        await asyncio.sleep(0.5)
        self.assertEqual(self.panel.effective(), 2, "client 2 still holds it")
        await ws2.close()
        deadline = time.time() + 3
        while self.panel.effective() and time.time() < deadline:
            await asyncio.sleep(0.1)
        self.assertEqual(self.panel.effective(), 0)

    async def test_release_by_the_client_ends_the_ownership(self):
        ws, _ = await self.connect()
        await ws.send_str(json.dumps({"cmd": "press", "key": 2, "momentary": True}))
        await until(ws, lambda m: m["type"] == "state" and m["keys"][2] == 1)
        await ws.send_str(json.dumps({"cmd": "release", "key": 2}))
        await until(ws, lambda m: m["type"] == "state" and m["keys"][2] == 0)
        await ws.send_str(json.dumps({"cmd": "press", "key": 2}))                         # now a switch press
        await until(ws, lambda m: m["type"] == "state" and m["keys"][2] == 1)
        await ws.close()
        await asyncio.sleep(0.5)
        self.assertEqual(self.panel.effective(), 4, "the release removed the momentary mark, the later press stays")

    async def test_momentary_must_be_a_boolean(self):
        ws, _ = await self.connect()
        await ws.send_str(json.dumps({"cmd": "press", "key": 1, "momentary": "yes"}))
        err = await until(ws, lambda m: m["type"] == "error")
        self.assertIn("momentary", err["message"])
        self.assertEqual(self.panel.effective(), 0)
        await ws.close()

    async def test_keys_mask(self):
        ws, _ = await self.connect()
        await ws.send_str(json.dumps({"cmd": "keys", "mask": 0b10110}))
        await until(ws, lambda m: m["type"] == "state" and m["keys"] == [0, 1, 1, 0, 1])
        self.assertEqual(self.panel.effective(), 0b10110)
        await ws.close()

    async def test_bad_commands_give_errors_and_change_nothing(self):
        ws, _ = await self.connect()
        for bad in ('{"cmd": "press", "key": 5}', '{"cmd": "press", "key": -1}', '{"cmd": "press", "key": true}',
                    '{"cmd": "press"}', '{"cmd": "fly"}', '{"cmd": "tap", "key": 1, "ms": 99999}',
                    '{"cmd": "keys", "mask": "x"}', "not json", "[1, 2]"):
            await ws.send_str(bad)
            err = await until(ws, lambda m: m["type"] == "error")
            self.assertTrue(err["message"], bad)
        self.assertEqual(self.panel.effective(), 0)
        await ws.send_str(json.dumps({"cmd": "press", "key": 0}))               # still works afterwards
        await until(ws, lambda m: m["type"] == "state" and m["keys"][0] == 1)
        await ws.close()

    async def test_api_state_and_placeholder(self):
        await self.connect()
        async with self.session.get(self.url + "/api/state") as r:
            self.assertEqual(r.status, 200)
            js = await r.json()
        self.assertEqual(js["info"]["keys"], 5)
        self.assertTrue(js["link"])
        async with self.session.get(self.url + "/") as r:
            self.assertEqual(r.status, 200)
            self.assertIn("/ws", await r.text())

    async def test_fpga_reset_loses_virtual_presses_and_the_server_sends_them_again(self):
        ws, _ = await self.connect()
        await ws.send_str(json.dumps({"cmd": "press", "key": 2}))
        await until(ws, lambda m: m["type"] == "state" and m["keys"][2] == 1)
        self.panel.virt = 0                                                     # the FPGA was reset
        deadline = time.time() + 4
        while self.panel.virt != 4 and time.time() < deadline:                  # the periodic report brings it back
            await asyncio.sleep(0.1)
        self.assertEqual(self.panel.virt, 4)
        await ws.close()

    async def test_link_down_is_reported(self):
        ws, _ = await self.connect()
        self.panel.stop = True
        self.panel.thread.join(1)
        await until(ws, lambda m: m["type"] == "state" and m["link"] is False, timeout=4)
        await ws.close()

    async def test_loopback_is_served_on_ipv4_and_ipv6(self):
        try:
            probe = socket.socket(socket.AF_INET6)
            probe.bind(("::1", 0))
            probe.close()
        except OSError:
            self.skipTest("no IPv6 loopback on this machine")
        for base in ("http://127.0.0.1:%d" % self.port, "http://[::1]:%d" % self.port):
            async with self.session.get(base + "/api/state") as r:
                self.assertEqual(r.status, 200, base)

    async def test_a_client_that_leaves_does_not_hurt(self):
        ws1, _ = await self.connect()
        ws2, _ = await self.connect()
        await ws1.close()
        self.panel.set_led(0x01)
        await until(ws2, lambda m: m["type"] == "state" and m["leds"][0] == 1)
        await ws2.close()


@unittest.skipUnless(HAVE_AIOHTTP, "aiohttp is not installed")
class StaticTest(ServerTest):
    def static(self):
        self.tmp = tempfile.mkdtemp()
        with open(os.path.join(self.tmp, "index.html"), "w") as f:
            f.write("<title>my webui</title>")
        with open(os.path.join(self.tmp, "app.js"), "w") as f:
            f.write("var x = 1;")
        return {"static_dir": self.tmp}

    async def test_api_state_and_placeholder(self):
        async with self.session.get(self.url + "/") as r:
            self.assertEqual(r.status, 200)
            self.assertIn("my webui", await r.text())
        async with self.session.get(self.url + "/app.js") as r:
            self.assertEqual(r.status, 200)
            self.assertIn("var x", await r.text())
        async with self.session.get(self.url + "/../secret") as r:
            self.assertIn(r.status, (403, 404))


@unittest.skipUnless(HAVE_AIOHTTP, "aiohttp is not installed")
class CommandLineTest(unittest.IsolatedAsyncioTestCase):
    async def test_serve_command(self):
        import subprocess
        import tty
        master, slave = os.openpty()
        tty.setraw(master)
        panel = FakePanel(master, n_leds=15, n_keys=10, cpu=6, pll=100)
        proc = subprocess.Popen([sys.executable, os.path.join(HERE, "cpu11_panel.py"), "--dev", os.ttyname(slave),
                                 "serve", "--port", "0", "--refresh", "0.5"], stdout=subprocess.PIPE, text=True)
        try:
            line = await asyncio.get_running_loop().run_in_executor(None, proc.stdout.readline)
            self.assertIn("panel server on http://127.0.0.1:", line)
            port = int(line.split("127.0.0.1:")[1].split("/")[0])
            async with aiohttp.ClientSession() as session:
                for _ in range(40):
                    async with session.get("http://127.0.0.1:%d/api/state" % port) as r:
                        js = await r.json()
                    if js["link"] and js["info"]["keys"] == 10:
                        break
                    await asyncio.sleep(0.1)
                self.assertTrue(js["link"])
                self.assertEqual(js["info"], {"board": "qa7", "cpu": "f11", "pll_mhz": 100, "leds": 15, "keys": 10,
                                         "memory": None, "memory_clock_mhz": None, "cache": None, "cache_bytes": None, "memory_bytes": None, "window_bytes": None})
        finally:
            proc.terminate()
            proc.wait(5)
            panel.stop = True
            panel.thread.join(1)
            os.close(master)
            os.close(slave)


@unittest.skipUnless(HAVE_AIOHTTP, "aiohttp is not installed")
class StatsServerTest(unittest.IsolatedAsyncioTestCase):
    """The counters of the DDR3 cache: the server asks for the record, repeats the request and passes it on; a board without them stays quiet."""

    async def start(self, stats):
        import panel_demo
        self.panel, fd = panel_demo.DemoPanel.create("qa7_ddr3" if stats else "qa7", animate=False)
        self.server = panel_server.PanelServer(fd, refresh=0.4, answer_timeout=1.0)
        self.server.stats_interval = 0.3
        port = await self.server.start("127.0.0.1", 0)
        self.session = aiohttp.ClientSession()
        self.ws = await self.session.ws_connect("http://127.0.0.1:%d/ws" % port)

    async def asyncTearDown(self):
        await self.session.close()
        await self.server.stop()
        self.panel.stop = True
        for t in self.panel.threads:
            t.join(2)

    async def test_the_record_is_passed_on_and_repeated(self):
        await self.start(True)
        st = await until(self.ws, lambda m: m["type"] == "state" and m.get("stats"), timeout=5.0)
        self.assertEqual(st["info"]["memory"], "DDR3")
        self.assertEqual(st["stats"].keys(), {"hits", "misses", "evictions", "slow", "lat_max"})
        self.assertIn("hit rate", st["stats_text"])
        self.panel.stats["hits"] += 5000000                       # the counters run: a later message has the new value
        first = st["stats"]["hits"]
        st2 = await until(self.ws, lambda m: m["type"] == "state" and m.get("stats") and m["stats"]["hits"] >= first + 5000000, timeout=5.0)
        self.assertGreater(st2["stats"]["hits"], first)

    async def test_a_board_without_counters_reports_none(self):
        await self.start(False)
        st = await until(self.ws, lambda m: m["type"] == "state" and m["link"] and m["leds"] and None not in m["leds"] + m["keys"], timeout=5.0)
        self.assertIsNone(st["stats"])
        self.assertIsNone(st["stats_text"])
        await asyncio.sleep(2.5)                                  # the probes are over, the board never answered
        self.assertGreaterEqual(self.server.stats_probes, 1)
        self.assertEqual(self.server.state.stats_seq, 0)


@unittest.skipUnless(HAVE_AIOHTTP, "aiohttp is not installed")
class BusyPortTest(unittest.TestCase):
    def test_a_busy_port_gives_a_message_not_a_traceback(self):
        import subprocess
        busy = socket.socket()
        busy.bind(("127.0.0.1", 0))
        busy.listen(1)
        port = busy.getsockname()[1]
        try:
            r = subprocess.run([sys.executable, os.path.join(HERE, "cpu11_panel.py"), "serve", "--demo", "qa7",
                                "--port", str(port)], capture_output=True, text=True, timeout=30)
        finally:
            busy.close()
        self.assertEqual(r.returncode, 1)
        self.assertIn("cannot listen on 127.0.0.1:%d" % port, r.stderr)
        self.assertNotIn("Traceback", r.stderr)


if __name__ == "__main__":
    unittest.main()
