#!/usr/bin/env python3
"""Tests of the WebUI (tools/panel_web): the logic of panel.js in an embedded JavaScript engine (quickjs, no browser
needed), the board files, the page against the script, and the page served by the server.

The DOM glue of panel.js (building the elements, the pointer events) is NOT run here: it needs a browser.
Try it with `cpu11_panel.py serve --demo qa7` (or de0) and open http://127.0.0.1:8080/.

Run:  .venv/bin/python -m unittest tools/test_panel_web.py -v     (needs quickjs and aiohttp)
"""
import asyncio
import json
import os
import re
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
WEB = os.path.join(HERE, "panel_web")
sys.path.insert(0, HERE)

try:
    import quickjs
    HAVE_JS = True
except ImportError:
    HAVE_JS = False
try:
    import aiohttp
    import panel_server
    import panel_demo
    HAVE_AIOHTTP = True
except ImportError:
    HAVE_AIOHTTP = False


@unittest.skipUnless(HAVE_JS, "quickjs is not installed")
class LogicTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ctx = quickjs.Context()
        with open(os.path.join(WEB, "panel.js")) as f:
            cls.ctx.eval(f.read())

    def call(self, fn, *args):
        js = "JSON.stringify(PanelLogic.%s(%s))" % (fn, ",".join(json.dumps(a) for a in args))
        out = self.ctx.eval(js)
        return None if out is None else json.loads(out)

    def test_board_url_only_for_safe_names(self):
        self.assertEqual(self.call("boardUrl", {"board": "qa7"}), "boards/qa7.json")
        self.assertEqual(self.call("boardUrl", {"board": "de0"}), "boards/de0.json")
        for bad in ("../x", "QA7", "a/b", "", "a b", None):
            self.assertIsNone(self.call("boardUrl", {"board": bad}), bad)
        self.assertIsNone(self.call("boardUrl", None))
        self.assertIsNone(self.call("boardUrl", {}))

    def test_generic_layout(self):
        lay = self.call("mergeLayout", {"leds": 3, "keys": 2, "board": "x"}, None, None)
        self.assertEqual([l["name"] for l in lay["leds"]], ["LED0", "LED1", "LED2"])
        self.assertEqual([(k["name"], k["kind"]) for k in lay["keys"]], [("KEY0", "push"), ("KEY1", "push")])
        self.assertEqual(lay["name"], "x")

    def test_board_file_and_labels(self):
        bf = {"name": "B", "leds": [{"name": "A", "color": "red"}, {"name": "B", "color": "nonsense"}],
              "keys": [{"name": "S", "kind": "slide"}, {"name": "P", "warn": "reset"}]}
        lay = self.call("mergeLayout", {"leds": 3, "keys": 2}, bf, {"leds": {"0": "mine"}, "keys": {"1": {"name": "Q", "kind": "slide"}}})
        self.assertEqual(lay["name"], "B")
        self.assertEqual([(l["name"], l["color"]) for l in lay["leds"]], [("mine", "red"), ("B", "green"), ("LED2", "green")])
        self.assertEqual([(k["name"], k["kind"], k["warn"]) for k in lay["keys"]], [("S", "slide", ""), ("Q", "slide", "reset")])

    def test_the_layout_has_exactly_the_signals_of_the_board_whatever_the_file_says(self):
        bf = {"leds": [{"name": "a"}] * 20, "keys": [{"name": "k"}] * 20}
        lay = self.call("mergeLayout", {"leds": 8, "keys": 6}, bf, None)
        self.assertEqual((len(lay["leds"]), len(lay["keys"])), (8, 6))

    def test_display_order(self):
        self.assertEqual(self.call("displayOrder", 4, False), [3, 2, 1, 0])
        self.assertEqual(self.call("displayOrder", 4, True), [0, 1, 2, 3])
        self.assertEqual(self.call("displayOrder", 0, False), [])

    def test_key_view_forced_by_hardware(self):
        st = {"keys": [1, 1, 0, None], "virtual": [True, False, False, False]}
        self.assertEqual(self.call("keyView", st, 0), {"on": True, "held": True, "known": True, "forced": False})
        self.assertEqual(self.call("keyView", st, 1), {"on": True, "held": False, "known": True, "forced": True})
        self.assertEqual(self.call("keyView", st, 2), {"on": False, "held": False, "known": True, "forced": False})
        self.assertFalse(self.call("keyView", st, 3)["known"])

    def test_led_view(self):
        st = {"leds": [1, 0, None]}
        self.assertEqual([self.call("ledView", st, i) for i in range(3)], ["on", "off", "unknown"])
        self.assertEqual(self.call("ledView", {}, 0), "unknown")

    def test_commands(self):
        self.assertEqual(self.call("command", "press", 3, "push"), {"cmd": "press", "key": 3, "momentary": True})
        self.assertEqual(self.call("command", "press", 3, "slide"), {"cmd": "press", "key": 3})
        self.assertEqual(self.call("command", "release", 3, "push"), {"cmd": "release", "key": 3})
        self.assertEqual(self.call("command", "releaseAll"), {"cmd": "release"})

    def test_link_status(self):
        self.assertEqual(self.call("linkStatus", False, None)["level"], "danger")
        self.assertEqual(self.call("linkStatus", True, None)["level"], "secondary")
        self.assertEqual(self.call("linkStatus", True, {"link": False})["level"], "warning")
        self.assertEqual(self.call("linkStatus", True, {"link": True}), {"text": "connected", "level": "success"})

    def test_info_badges(self):
        self.assertEqual(self.call("infoBadges", {"board": "qa7", "cpu": "vm2", "pll_mhz": 95}), ["qa7", "CPU vm2", "95 MHz"])
        self.assertEqual(self.call("infoBadges", {"board": None, "cpu": None, "pll_mhz": None}), [])
        self.assertEqual(self.call("infoBadges", None), [])
        self.assertEqual(self.call("infoBadges", {"board": "qa7", "memory": "DDR3", "memory_bytes": 268435456, "window_bytes": 2097152}),
                         ["qa7", "DDR3 256 MB, window 2 MB"])
        self.assertEqual(self.call("infoBadges", {"memory": "SDRAM", "memory_bytes": 8388608, "window_bytes": 65536, "memory_clock_mhz": 27, "cache": "256 bytes, 16 lines of 16 bytes, BL 4"}),
                         ["SDRAM 8 MB, window 64 KB, 27 MHz", "cache 256 bytes, 16 lines of 16 bytes, BL 4"])
        self.assertEqual(self.call("infoBadges", {"memory": "block RAM", "memory_bytes": 16384, "window_bytes": 16384}), ["block RAM 16 KB"])
        self.assertEqual(self.call("infoBadges", {"memory": None, "memory_bytes": None, "window_bytes": None}), [])

    def test_stats_line(self):
        self.assertIsNone(self.call("statsLine", None))
        self.assertEqual(self.call("statsLine", {"hits": 970, "misses": 30, "evictions": 10, "slow": 2, "lat_max": 57}),
                         "cache: 97.0 % hits (970 of 1000), 10 write-backs, longest access 570 ns, 2 slow")
        self.assertEqual(self.call("statsLine", {"hits": 0, "misses": 0, "evictions": 0, "slow": 0, "lat_max": 0}),
                         "cache: - hits (0 of 0), 0 write-backs, longest access 0 ns, 0 slow")


class StaticFilesTest(unittest.TestCase):
    def test_board_files(self):
        for name, leds, keys in (("qa7", 8, 6), ("de0", 10, 13)):
            with open(os.path.join(WEB, "boards", name + ".json")) as f:
                b = json.load(f)
            self.assertEqual(len(b["leds"]), leds, name)
            self.assertEqual(len(b["keys"]), keys, name)
            for item in b["leds"] + b["keys"]:
                self.assertTrue(item["name"])
            for led in b["leds"]:
                self.assertIn(led["color"], ["green", "red", "yellow", "blue", "orange", "white"])
            for k in b["keys"]:
                self.assertIn(k.get("kind", "push"), ("push", "slide"))
            self.assertEqual(len({k["name"] for k in b["keys"]}), keys, "key names are unique")

    def test_de0_has_ten_slide_switches_and_three_push_buttons(self):
        with open(os.path.join(WEB, "boards", "de0.json")) as f:
            keys = json.load(f)["keys"]
        self.assertEqual([k["kind"] for k in keys], ["slide"] * 10 + ["push"] * 3)

    def test_page_has_every_element_the_script_looks_up(self):
        js = open(os.path.join(WEB, "panel.js")).read()
        html = open(os.path.join(WEB, "index.html")).read()
        ids = set(re.findall(r'\$\("([\w-]+)"\)', js))
        self.assertGreaterEqual(len(ids), 6)
        for i in ids:
            self.assertIn('id="%s"' % i, html, "element %s is missing in index.html" % i)

    def test_bootstrap_comes_from_the_cdn_with_an_integrity_hash(self):
        html = open(os.path.join(WEB, "index.html")).read()
        m = re.search(r'<link rel="stylesheet" href="(https://cdn\.jsdelivr\.net/npm/bootstrap@5\.3\.\d+/dist/css/bootstrap\.min\.css)"\s+integrity="(sha384-[A-Za-z0-9+/=]+)"\s+crossorigin="anonymous"', html)
        self.assertIsNotNone(m, "pinned Bootstrap 5.3 CSS with integrity and crossorigin")
        self.assertIn('<script src="panel.js"></script>', html)
        self.assertNotIn("http://", html)

    def test_script_has_no_eval_or_inline_html_from_the_board(self):
        js = open(os.path.join(WEB, "panel.js")).read()
        self.assertNotIn("eval(", js)
        # the only innerHTML is a constant string; names from the board or the server go through textContent
        for m in re.finditer(r"innerHTML\s*=\s*([^;]+);", js):
            self.assertNotIn("d.name", m.group(1))
            self.assertNotIn("msg", m.group(1))


@unittest.skipUnless(HAVE_AIOHTTP, "aiohttp is not installed")
class ServedTest(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.demo, fd = panel_demo.DemoPanel.create("de0", animate=False)
        self.server = panel_server.PanelServer(fd, static_dir=WEB, refresh=0.5)
        self.port = await self.server.start("127.0.0.1", 0)
        self.session = aiohttp.ClientSession()
        self.url = "http://127.0.0.1:%d" % self.port

    async def asyncTearDown(self):
        await self.session.close()
        await self.server.stop()
        self.demo.stop = True

    async def get(self, path):
        async with self.session.get(self.url + path) as r:
            return r.status, r.headers.get("Content-Type", ""), await r.text()

    async def test_page_script_and_board_files_are_served(self):
        st, ct, body = await self.get("/")
        self.assertEqual(st, 200)
        self.assertIn("cpu11 panel", body)
        st, ct, body = await self.get("/panel.js")
        self.assertEqual(st, 200)
        self.assertIn("PanelLogic", body)
        st, ct, body = await self.get("/boards/de0.json")
        self.assertEqual(st, 200)
        self.assertEqual(len(json.loads(body)["keys"]), 13)

    async def test_missing_file_and_no_traversal(self):
        self.assertEqual((await self.get("/nothing.js"))[0], 404)
        self.assertIn((await self.get("/../panel_server.py"))[0], (403, 404))
        self.assertIn((await self.get("/boards/../../panel_server.py"))[0], (403, 404))

    async def test_the_demo_board_reports_what_the_layout_file_describes(self):
        ws = await self.session.ws_connect(self.url + "/ws")
        for _ in range(30):
            m = json.loads((await ws.receive(timeout=3)).data)
            if m["type"] == "state" and m["link"] and m["info"]["keys"] == 13 and None not in m["keys"] + m["leds"]:
                break
        self.assertEqual(m["info"], {"board": "de0", "cpu": "vm3", "pll_mhz": 100, "leds": 10, "keys": 13,
                                       "memory": "block RAM", "memory_clock_mhz": None, "cache": None, "cache_bytes": None, "memory_bytes": 32768, "window_bytes": 32768})
        with open(os.path.join(WEB, "boards", "de0.json")) as f:
            b = json.load(f)
        self.assertEqual((len(b["leds"]), len(b["keys"])), (m["info"]["leds"], m["info"]["keys"]))
        await ws.close()


if __name__ == "__main__":
    unittest.main()
