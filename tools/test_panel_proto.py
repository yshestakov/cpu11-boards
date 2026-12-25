#!/usr/bin/env python3
"""Tests of the host side of wb_panel (tools/panel_proto.py, tools/cpu11_panel.py):

  - codec unit tests (decoding, lost bytes, garbage, encoding of key presses)
  - the client and the command line tool against a Python model of the panel (a PTY as the channel)
  - cross check against the Verilog: set CPU11_PANEL_SIM_DIR to the sim_dump-icarus directory written by
    `fusesoc run --target=sim_dump yshestakov:wb:wb_panel` (panel_from_fpga.hex, panel_to_fpga.hex, panel_expect.txt)

Run:  .venv/bin/python -m unittest tools/test_panel_proto.py -v
"""
import contextlib
import io
import os
import sys
import tempfile
import threading
import time
import tty
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import panel_proto as pp                                      # noqa: E402
import cpu11_panel                                            # noqa: E402


class FakePanel:
    """The behaviour of wb_panel as seen from the host (not its timing), on a file descriptor."""

    def __init__(self, fd, n_leds=8, n_keys=5, cpu=2, pll=95, board=1, drop=None):
        self.fd, self.n_leds, self.n_keys, self.cpu, self.pll, self.board = fd, n_leds, n_keys, cpu, pll, board
        self.leds = 0
        self.phys = 0
        self.virt = 0
        self.drop = drop or (lambda b: False)             # lose some bytes on the way to the host
        self.stop = False
        self.lock = threading.Lock()
        self.thread = threading.Thread(target=self.run, daemon=True)
        self.thread.start()

    def effective(self):
        return (self.phys | self.virt) & ((1 << self.n_keys) - 1)

    def emit(self, data):
        out = bytes(b for b in data if not self.drop(b))
        if out:
            os.write(self.fd, out)

    def nibbles(self, cls):
        n = self.n_keys if cls else self.n_leds
        val = self.effective() if cls else self.leds
        return [bytes([(cls << 6) | (i << 4) | ((val >> (4 * i)) & 0xF)]) for i in range((n + 3) // 4)]

    def report_all(self):
        self.emit(b"".join(self.nibbles(0) + self.nibbles(1)))

    def info(self):
        out = bytes([0x80 | (1 << 4) | self.n_leds, 0x80 | (2 << 4) | self.n_keys])
        if self.cpu:
            out += bytes([0x80 | (4 << 4) | self.cpu])
        if self.pll >= 50:
            out += bytes([0x80 | (5 << 4) | pp.pll_to_arg(self.pll)])
        if self.board:
            out += bytes([0x80 | (6 << 4) | self.board])
        self.emit(out)

    def set_led(self, mask):
        with self.lock:
            old = self.leds
            self.leds = mask
            for i in range((self.n_leds + 3) // 4):
                if (old >> 4 * i) & 0xF != (mask >> 4 * i) & 0xF:
                    self.emit(self.nibbles(0)[i])

    def run(self):
        import select
        while not self.stop:
            if not select.select([self.fd], [], [], 0.05)[0]:
                continue
            try:
                data = os.read(self.fd, 256)
            except OSError:
                return
            for b in data:
                with self.lock:
                    if b & 0x80:
                        if b == 0x80:
                            self.report_all()
                        elif b == 0x81:
                            self.info()
                    elif b & 0x40:
                        nib = (b >> 4) & 3
                        if 4 * nib < self.n_keys:
                            old = self.effective()
                            self.virt = (self.virt & ~(0xF << 4 * nib)) | ((b & 0xF) << 4 * nib)
                            if self.effective() != old:
                                for i in range((self.n_keys + 3) // 4):
                                    if (old >> 4 * i) & 0xF != (self.effective() >> 4 * i) & 0xF:
                                        self.emit(self.nibbles(1)[i])


class CodecTest(unittest.TestCase):
    def test_data_bytes(self):
        s = pp.PanelState()
        ev = s.feed(bytes([0x05, 0x1A, 0x41, 0x52]))
        self.assertEqual(ev, [("led", 0, 5), ("led", 1, 0xA), ("key", 0, 1), ("key", 1, 2)])
        self.assertEqual(s.led_nib[:2], [5, 0xA])
        self.assertEqual(s.key_nib[:2], [1, 2])

    def test_unchanged_nibble_gives_no_event(self):
        s = pp.PanelState()
        s.feed(bytes([0x05]))
        self.assertEqual(s.feed(bytes([0x05])), [])

    def test_led10(self):
        s = pp.PanelState()
        s.n_leds = 15
        s.feed(bytes([0x00, 0x10, 0x24, 0x30]))               # LED 10 is bit 2 of nibble 2
        leds = s.leds()
        self.assertEqual([i for i, b in enumerate(leds) if b], [10])

    def test_info(self):
        s = pp.PanelState()
        s.feed(bytes([0x98, 0xA5, 0xC5, 0xDB, 0xE1]))
        self.assertEqual((s.n_leds, s.n_keys, s.cpu_name, s.pll_mhz, s.board_name), (8, 5, "t11", 105, "qa7"))

    def test_clock_record(self):
        s = pp.PanelState()
        s.feed(bytes([0xD2]))                                            # op 5 only: 60 MHz, rounded
        self.assertEqual(s.pll_mhz, 60)
        ev = s.feed(pp.clock_record(60.75))
        self.assertEqual(s.pll_mhz, 60.75)                               # the record wins and is exact
        self.assertEqual(ev, [("info", "clock", 6075)])
        self.assertEqual(s.feed(pp.clock_record(60.75)), [])             # no change, no event
        self.assertEqual(pp.clock_record(60.75), bytes([0xFA, 0xF0, 0xF6, 0xF0, 0xF7, 0xF5, 0xFB]))
        s.feed(pp.clock_record(54))
        self.assertEqual((s.pll_mhz, type(s.pll_mhz)), (54, int))        # a whole number of MHz is an int
        s.feed(pp.clock_record(27))                                      # below 50 MHz op 5 does not exist
        self.assertEqual(s.pll_mhz, 27)
        s.feed(pp.clock_record(999.99))
        self.assertEqual(s.pll_mhz, 999.99)

    def test_clock_record_alone_and_in_pieces(self):
        s = pp.PanelState()
        rec = pp.clock_record(85.5)
        for i in range(0, len(rec), 2):                                  # the record split over several reads
            s.feed(rec[i:i + 2])
        self.assertEqual(s.pll_mhz, 85.5)
        self.assertIsNone(s.pll_arg)

    def test_damaged_clock_record_is_dropped(self):
        s = pp.PanelState()
        s.feed(pp.clock_record(60.75))
        rec = pp.clock_record(85.5)
        for bad in (rec[:3] + rec[4:],                                   # a digit lost
                    rec[:3] + bytes([0xF1]) + rec[3:],                   # a digit too many
                    rec[:-1],                                            # no end: the next start drops it
                    rec[1:]):                                            # no start
            s.feed(bad)
            self.assertEqual(s.pll_mhz, 60.75, bad.hex())
        s.feed(rec[:-1] + pp.clock_record(54))                           # an unfinished record, then a good one
        self.assertEqual(s.pll_mhz, 54)

    def test_clock_record_other_bytes_around_it(self):
        s = pp.PanelState()
        s.feed(bytes([0xE3]) + pp.clock_record(100) + bytes([0x24, 0xC7]))
        self.assertEqual((s.pll_mhz, s.board_name, s.cpu_id), (100, "nano20k", 7))

    def test_clock_record_range(self):
        for bad in (0, -1, 1000, 1000.0):
            with self.assertRaises(ValueError):
                pp.clock_record(bad)
        self.assertEqual(pp.clock_record(0.01), bytes([0xFA, 0xF0, 0xF0, 0xF0, 0xF0, 0xF1, 0xFB]))

    def test_memory_record(self):
        s = pp.PanelState()
        self.assertEqual((s.mem_type, s.mem_name, s.mem_text, s.mem_bytes, s.win_bytes), (None, None, None, None, None))
        ev = s.feed(pp.memory_record(3, 18, 11))
        self.assertEqual(ev, [("info", "memory", (3, 18, 11))])
        self.assertEqual((s.mem_name, s.mem_bytes, s.win_bytes), ("DDR3", 256 << 20, 2 << 20))
        self.assertEqual(s.mem_text, "DDR3 256 MB, window 2 MB")
        self.assertEqual(pp.memory_record(3, 18, 11), bytes([0xFC, 0xF3, 0xF1, 0xF8, 0xF1, 0xF1, 0xFD]))
        self.assertEqual(s.feed(pp.memory_record(3, 18, 11)), [])                  # no change, no event
        s.feed(pp.memory_record(1, 4, 4))
        self.assertEqual(s.mem_text, "block RAM 16 KB")                              # the window is all of it
        s.feed(pp.memory_record(2, 13, 5))
        self.assertEqual(s.mem_text, "SDRAM 8 MB, window 32 KB")
        s.feed(pp.memory_record(4, 12, 6))
        self.assertEqual((s.mem_name, s.mem_text), ("PSRAM", "PSRAM 4 MB, window 64 KB"))
        s.feed(pp.memory_record(9, 0, 0))
        self.assertEqual(s.mem_text, "memory9 1 KB")

    def test_memory_record_does_not_disturb_the_clock_record(self):
        s = pp.PanelState()
        s.feed(pp.clock_record(60.75) + pp.memory_record(3, 18, 11))
        self.assertEqual((s.pll_mhz, s.mem_type), (60.75, 3))
        s.feed(pp.memory_record(1, 4, 4) + pp.clock_record(85.5))                    # the other way round
        self.assertEqual((s.pll_mhz, s.mem_type), (85.5, 1))
        s.feed(bytes([0xFC, 0xF3, 0xF1]) + pp.clock_record(100) + pp.memory_record(2, 12, 12))   # an unfinished memory record, a clock record, a good one
        self.assertEqual((s.pll_mhz, s.mem_type, s.mem_log2_kb), (100, 2, 12))

    def test_damaged_memory_record_is_dropped(self):
        s = pp.PanelState()
        s.feed(pp.memory_record(3, 18, 11))
        rec = pp.memory_record(1, 4, 4)
        s.feed(rec[:3] + rec[4:])                                                     # a digit lost
        s.feed(rec[:2] + bytes([0xF0]) + rec[2:])                                     # one too many
        s.feed(bytes([0xFA]) + rec[1:])                                               # started as a clock record, ended by the memory end marker
        s.feed(bytes([0xFC, 0xF1, 0xF0, 0xF4, 0xF0, 0xF4, 0xFB]))                     # started as a memory record, ended by the clock end marker
        s.feed(rec[1:])                                                               # no start
        self.assertEqual((s.mem_type, s.mem_log2_kb, s.win_log2_kb), (3, 18, 11))     # the old value is kept
        self.assertIsNone(s.clock_10khz)
        s.feed(rec)
        self.assertEqual((s.mem_type, s.mem_log2_kb), (1, 4))

    def test_memory_record_range(self):
        for bad in ((0, 4, 4), (10, 4, 4), (1, 100, 4), (1, 4, 100), (1, -1, 4)):
            with self.assertRaises(ValueError):
                pp.memory_record(*bad)

    def test_size_text(self):
        self.assertEqual([pp.size_text(n) for n in (0, 4, 9, 10, 11, 18, 19, 20, 30)],
                         ["1 KB", "16 KB", "512 KB", "1 MB", "2 MB", "256 MB", "512 MB", "1 GB", "1 TB"])

    def test_memory_digits_without_a_start_are_ignored(self):
        # digits of op 7 outside a record (a lost start byte) are ignored; the host does not need to know the memory record for this
        s = pp.PanelState()
        s.feed(pp.clock_record(95))
        s.feed(pp.memory_record(3, 18, 11)[1:-1])                                     # digits only, no clock record open: ignored
        self.assertEqual((s.pll_mhz, s.mem_type), (95, None))

    def test_stats_record(self):
        s = pp.PanelState()
        self.assertIsNone(s.stats)
        want = {"hits": 1000, "misses": 50, "evictions": 20, "slow": 0, "lat_max": 57}
        rec = pp.stats_record(want)
        self.assertEqual(len(rec), 39)                                               # start, type, 36 nibbles, end
        self.assertEqual(rec[:2], bytes([0xFE, 0xB1]))
        self.assertEqual(rec[-1], 0xFF)
        ev = s.feed(rec)
        self.assertEqual(ev, [("stats", want)])
        self.assertEqual((s.stats, s.stats_seq), (want, 1))
        s.feed(rec)
        self.assertEqual(s.stats_seq, 2)                                             # every record is an event, the counters run
        big = {"hits": 0xFFFFFFFF, "misses": 0x80000000, "evictions": 1, "slow": 0x12345678, "lat_max": 0xFFFF}
        s.feed(pp.stats_record(big))
        self.assertEqual(s.stats, big)
        self.assertEqual(pp.cmd_report_stats(), bytes([0x82]))

    def test_stats_record_pieces_and_neighbours(self):
        s = pp.PanelState()
        want = {"hits": 7, "misses": 3, "evictions": 1, "slow": 0, "lat_max": 12}
        rec = pp.clock_record(95) + pp.memory_record(3, 18, 11) + pp.stats_record(want) + bytes([0x24])
        for i in range(0, len(rec), 3):                                              # split over several reads
            s.feed(rec[i:i + 3])
        self.assertEqual((s.stats, s.pll_mhz, s.mem_type), (want, 95, 3))
        s.feed(bytes([0x24]) + pp.stats_record(want)[:10] + bytes([0x23]) + pp.stats_record(want)[10:])      # a data byte inside is a data byte
        self.assertEqual(s.stats_seq, 2)

    def test_damaged_stats_record_is_dropped(self):
        s = pp.PanelState()
        want = {"hits": 7, "misses": 3, "evictions": 1, "slow": 0, "lat_max": 12}
        rec = pp.stats_record(want)
        s.feed(rec)
        for bad in (rec[:5] + rec[6:],                                               # a nibble lost
                    rec[:5] + bytes([0xB0]) + rec[5:],                               # one too many
                    bytes([0xFE, 0xB2]) + rec[2:],                                   # another type
                    rec[:-1],                                                        # no end
                    rec[1:]):                                                        # no start
            s.feed(bad)
        self.assertEqual((s.stats, s.stats_seq), (want, 1))
        s.feed(rec[:-1] + pp.clock_record(50) + rec[-1:])                            # a clock record starting inside discards it
        self.assertEqual(s.stats_seq, 1)
        s.feed(bytes([0xB1, 0xB2]))                                                  # nibbles outside a record are ignored
        s.feed(rec)
        self.assertEqual(s.stats_seq, 2)

    def test_stats_text(self):
        t = pp.stats_text({"hits": 970, "misses": 30, "evictions": 10, "slow": 2, "lat_max": 57})
        self.assertEqual(t, "cache: 970 hits, 30 misses (hit rate 97.0 %), 10 write-backs, longest access 57 clocks = 570 ns, 2 slow")
        self.assertIn("hit rate -", pp.stats_text({"hits": 0, "misses": 0, "evictions": 0, "slow": 0, "lat_max": 0}))

    def test_stats_clk_ns(self):
        s = pp.PanelState()
        self.assertEqual(pp.stats_clk_ns(s), pp.UI_CLK_NS)                      # no records: the DDR3 clock
        s.mem_type = 3; s.clock_10khz = 5000
        self.assertEqual(pp.stats_clk_ns(s), pp.UI_CLK_NS)                      # DDR3: ui_clk, not the system clock
        s.mem_type = 2; s.clock_10khz = 2700                                    # SDRAM: the system clock, 27 MHz
        self.assertAlmostEqual(pp.stats_clk_ns(s), 37.037, places=2)
        s.mem_type = 4                                                          # PSRAM: the same
        self.assertAlmostEqual(pp.stats_clk_ns(s), 37.037, places=2)
        s.mem_type = 2
        self.assertIn("86 clocks = 3185 ns", pp.stats_text({"hits": 1, "misses": 1, "evictions": 0, "slow": 0, "lat_max": 86}, pp.stats_clk_ns(s)))
        s.clock_10khz = None
        self.assertEqual(pp.stats_clk_ns(s), pp.UI_CLK_NS)

    def test_memory_clock_record(self):
        s = pp.PanelState()
        rec = bytes([0xFA, 0xF1, 0xF0, 0xF2, 0xF7, 0xF0, 0xF0, 0xFB])      # kind 1, 27.00 MHz
        mem = pp.memory_record(2, 13, 6)
        ev = s.feed(bytes([0xFA, 0xF0, 0xF2, 0xF7, 0xF0, 0xF0, 0xFB]) + mem + rec)
        self.assertEqual(s.pll_mhz, 27)
        self.assertEqual((s.mem_clock_10khz, s.mem_clock_mhz), (2700, 27))
        self.assertIn(("info", "memclock", 2700), ev)
        self.assertEqual(s.mem_text, "SDRAM 8 MB, window 64 KB, clock 27 MHz")
        self.assertAlmostEqual(pp.stats_clk_ns(s), 37.037, places=2)
        s.mem_clock_10khz = 10000                                           # DDR3 ui_clk 100 MHz
        self.assertEqual(pp.stats_clk_ns(s), 10)
        # an old host: the record has six digits, the decoder of the clock drops it and keeps the old value
        t = pp.PanelState(); t.feed(bytes([0xFA, 0xF0, 0xF5, 0xF0, 0xF0, 0xF0, 0xFB, 0xFA, 0xF1, 0xF0, 0xF2, 0xF7, 0xF0, 0xF0, 0xFB]))
        self.assertEqual(t.clock_10khz, 5000)

    def test_cache_record(self):
        s = pp.PanelState()
        s.feed(pp.memory_record(2, 13, 6))
        self.assertIsNone(s.cache_text)
        ev = s.feed(bytes([0xFA, 0xF2, 0xF0, 0xF4, 0xF0, 0xF4, 0xF2, 0xFB]))      # 16 lines, BL 4, 32 bit words
        self.assertIn(("info", "cache", (4, 4, 2)), ev)
        self.assertEqual((s.cache_lines, s.cache_line_bytes, s.cache_bytes), (16, 16, 256))
        self.assertEqual(s.cache_text, "256 bytes, 16 lines of 16 bytes, BL 4")
        s.feed(bytes([0xFA, 0xF2, 0xF1, 0xF1, 0xF0, 0xF8, 0xF1, 0xFB]))           # DDR3: 2048 lines, BL 8, 16 bit
        self.assertEqual(s.cache_text, "32 KB, 2048 lines of 16 bytes, BL 8")

    def test_client_read_stats(self):
        import socket
        import panel_demo
        for stats in (True, False):
            a, b = socket.socketpair()
            panel = panel_demo.DemoPanel(b.fileno(), 8, 6, 6, 100, 1, animate=False, mem=(3, 18, 11), stats=stats)
            try:
                c = pp.PanelClient(a.fileno())
                c.connect()
                self.assertEqual(c.state.mem_text, "DDR3 256 MB, window 2 MB")
                if stats:
                    panel.stats["hits"] = 123
                    self.assertEqual(c.read_stats()["hits"], 123)
                else:                                                                # a bitstream without statistics ignores the request
                    with self.assertRaises(TimeoutError):
                        c.read_stats(timeout=0.3, retries=2)
            finally:
                panel.stop = True
                for t in panel.threads:                                              # a thread that still runs would answer on a reused fd
                    t.join(2)
                a.close()
                b.close()

    def test_board_names(self):
        self.assertEqual((pp.BOARD_NAMES[1], pp.BOARD_NAMES[2], pp.BOARD_NAMES[3], pp.BOARD_NAMES[4]), ("qa7", "de0", "nano20k", "nano9k"))

    def test_unknown_board_number(self):
        s = pp.PanelState()
        self.assertIsNone(s.board_name)
        s.feed(bytes([0xEF]))
        self.assertEqual(s.board_name, "board15")
        self.assertEqual(s.feed(bytes([0xEF])), [])                     # no change, no event

    def test_unknown_cpu_number_and_reserved_opcodes(self):
        s = pp.PanelState()
        self.assertEqual(s.feed(bytes([0xBF, 0xB3, 0xF0, 0xF7, 0x80])), [])      # reserved (3, 7) and host-only: ignored
        s.feed(bytes([0xCF]))
        self.assertEqual(s.cpu_name, "cpu15")

    def test_pll_mapping(self):
        self.assertEqual([pp.pll_to_arg(m) for m in (50, 75, 95, 100, 105, 125)], [0, 5, 9, 10, 11, 15])
        self.assertIsNone(pp.pll_to_arg(49))
        self.assertIsNone(pp.pll_to_arg(96))
        for m in range(50, 126, 5):
            self.assertEqual(pp.arg_to_pll(pp.pll_to_arg(m)), m)

    def test_lost_byte_damages_one_nibble_and_report_repairs_it(self):
        s = pp.PanelState()
        full = bytes([0x05, 0x1A, 0x41, 0x50])
        s.feed(full[:1] + full[2:])                           # nibble LED1 lost
        self.assertEqual(s.led_nib[:2], [5, None])
        self.assertEqual(s.key_nib[:2], [1, 0])               # the others are fine
        s.feed(full)                                          # the next report
        self.assertEqual(s.led_nib[:2], [5, 0xA])

    def test_complete_needs_info_and_all_nibbles(self):
        s = pp.PanelState()
        self.assertFalse(s.complete())
        s.feed(bytes([0x98, 0xA5, 0x05, 0x1A, 0x40]))
        self.assertFalse(s.complete())                        # key nibble 1 missing
        s.feed(bytes([0x50]))
        self.assertTrue(s.complete())

    def test_views_have_the_size_from_info(self):
        s = pp.PanelState()
        s.feed(bytes([0x98, 0xA5, 0x05, 0x1A, 0x41, 0x50]))
        self.assertEqual(len(s.leds()), 8)
        self.assertEqual(len(s.keys()), 5)
        self.assertEqual(s.keys(), [1, 0, 0, 0, 0])

    def test_encoding(self):
        self.assertEqual(pp.cmd_report_all(), b"\x80")
        self.assertEqual(pp.cmd_report_info(), b"\x81")
        self.assertEqual(pp.cmd_key_nibble(0, 0xA), b"\x4A")
        self.assertEqual(pp.cmd_key_nibble(2, 3), b"\x63")
        self.assertEqual(pp.cmd_keys(0b11010, 5), b"\x4A\x51")
        self.assertEqual(pp.cmd_keys(0x3FF, 10), b"\x4F\x5F\x63")
        for bad in ((4, 0), (0, 16), (-1, 0)):
            with self.assertRaises(ValueError):
                pp.cmd_key_nibble(*bad)

    def test_encoded_bytes_are_data_bytes_of_key_class(self):
        for n in range(4):
            for v in range(16):
                b = pp.cmd_key_nibble(n, v)[0]
                self.assertEqual((b & 0x80, b >> 6 & 1, b >> 4 & 3, b & 15), (0, 1, n, v))


class ClientTest(unittest.TestCase):
    def setUp(self):
        import socket
        a, b = socket.socketpair()
        self.sock_a, self.sock_b = a, b
        self.panel = FakePanel(b.fileno())
        self.client = pp.PanelClient(a.fileno())

    def tearDown(self):
        self.panel.stop = True
        self.panel.thread.join(1)
        self.sock_a.close()
        self.sock_b.close()

    def test_connect_learns_everything(self):
        self.panel.leds = 0xA5
        st = self.client.connect(timeout=2)
        self.assertEqual((st.n_leds, st.n_keys, st.cpu_name, st.pll_mhz, st.board_name), (8, 5, "vm2", 95, "qa7"))
        self.assertEqual(st.leds(), [1, 0, 1, 0, 0, 1, 0, 1])
        self.assertEqual(st.keys(), [0, 0, 0, 0, 0])

    def test_led_change_arrives(self):
        self.client.connect(timeout=2)
        self.panel.set_led(0x3C)
        self.client.pump(0.3)
        self.assertEqual(self.client.state.leds(), [0, 0, 1, 1, 1, 1, 0, 0])

    def test_press_and_release(self):
        self.client.connect(timeout=2)
        self.client.press(3)
        self.client.pump(0.3)
        self.assertEqual(self.client.state.keys(), [0, 0, 0, 1, 0])
        self.client.press(0)
        self.client.pump(0.3)
        self.assertEqual(self.client.state.keys(), [1, 0, 0, 1, 0])
        self.client.release(3)
        self.client.pump(0.3)
        self.assertEqual(self.client.state.keys(), [1, 0, 0, 0, 0])
        self.client.release()
        self.client.pump(0.3)
        self.assertEqual(self.client.state.keys(), [0] * 5)

    def test_key_in_the_second_nibble(self):
        self.client.connect(timeout=2)
        self.client.press(4)
        self.client.pump(0.3)
        self.assertEqual(self.client.state.keys(), [0, 0, 0, 0, 1])

    def test_physical_key_stays_when_virtual_released(self):
        self.client.connect(timeout=2)
        self.panel.phys = 1
        self.client.press(2)
        self.client.release(2)
        self.client.pump(0.3)
        self.assertEqual(self.panel.effective(), 1)

    def test_tap(self):
        self.client.connect(timeout=2)
        seen = []
        self.client.listeners.append(lambda ev: seen.append(ev))
        self.client.tap(1, ms=100)
        self.client.pump(0.3)
        self.assertIn(("key", 0, 2), seen)
        self.assertIn(("key", 0, 0), seen)
        self.assertEqual(self.client.state.keys(), [0] * 5)

    def test_connect_survives_lost_bytes(self):
        self.panel.drop = lambda b, n=[0]: (n.__setitem__(0, n[0] + 1) or n[0] in (2, 5))   # two bytes of the first reports lost
        st = self.client.connect(timeout=4, retries=4)
        self.assertTrue(st.complete())

    def test_no_answer_is_reported(self):
        self.panel.stop = True
        self.panel.thread.join(1)
        with self.assertRaises(TimeoutError):
            self.client.connect(timeout=0.6, retries=2)


class CliTest(unittest.TestCase):
    def setUp(self):
        self.master, self.slave = os.openpty()
        tty.setraw(self.master)
        self.slave_name = os.ttyname(self.slave)
        self.panel = FakePanel(self.master, n_leds=15, n_keys=10, cpu=6, pll=100)
        self.panel.leds = 1 << 10                             # LED 10
        self.tmp = tempfile.mkdtemp()
        self.state = os.path.join(self.tmp, "virt")

    def tearDown(self):
        self.panel.stop = True
        self.panel.thread.join(1)
        os.close(self.master)
        os.close(self.slave)

    def run_cli(self, *args):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = cpu11_panel.main(["--dev", self.slave_name, "--state", self.state, "--timeout", "3"] + list(args))
        return rc, out.getvalue(), err.getvalue()

    def test_info(self):
        rc, out, _ = self.run_cli("info")
        self.assertEqual(rc, 0)
        self.assertIn("board qa7, CPU f11", out)
        self.assertIn("100 MHz", out)
        self.assertIn("15 LEDs", out)
        self.assertIn("10 keys", out)

    def test_show_led10(self):
        rc, out, _ = self.run_cli("show")
        self.assertEqual(rc, 0)
        line = [l for l in out.splitlines() if l.startswith("LEDs")][0]
        bits = "".join(line.split("(")[0].split()[1:])           # MSB (LED14) first
        self.assertEqual(len(bits), 15)
        self.assertEqual([14 - i for i, c in enumerate(bits) if c == "*"], [10])

    def test_hold_release_state_file(self):
        rc, out, _ = self.run_cli("hold", "3")
        self.assertEqual(rc, 0)
        self.assertEqual(self.panel.effective(), 1 << 3)
        with open(self.state) as f:
            self.assertEqual(int(f.read(), 0), 1 << 3)
        rc, out, _ = self.run_cli("hold", "9")
        self.assertEqual(self.panel.effective(), (1 << 3) | (1 << 9))      # the earlier press is kept
        rc, out, _ = self.run_cli("release", "3")
        self.assertEqual(self.panel.effective(), 1 << 9)
        rc, out, _ = self.run_cli("release", "all")
        self.assertEqual(self.panel.effective(), 0)

    def test_tap(self):
        rc, out, _ = self.run_cli("tap", "2", "--ms", "50")
        self.assertEqual(rc, 0)
        self.assertEqual(self.panel.effective(), 0)

    def test_keys_mask(self):
        rc, _, _ = self.run_cli("keys", "0x2A5")
        self.assertEqual(self.panel.effective(), 0x2A5)

    def test_key_out_of_range(self):
        rc, _, err = self.run_cli("hold", "10")
        self.assertEqual(rc, 2)
        self.assertIn("10 keys", err)
        self.assertEqual(self.panel.effective(), 0)

    def test_watch_prints_changes(self):
        def later():
            time.sleep(0.5)
            self.panel.set_led(0x0003)
        threading.Thread(target=later, daemon=True).start()
        rc, out, _ = self.run_cli("watch", "--seconds", "1.5")
        self.assertEqual(rc, 0)
        self.assertGreaterEqual(len(out.strip().splitlines()), 2)             # before and after the change


@unittest.skipUnless(os.environ.get("CPU11_PANEL_SIM_DIR"), "set CPU11_PANEL_SIM_DIR to the sim_dump-icarus directory")
class VerilogCrossCheck(unittest.TestCase):
    """The Python decoder and encoder against the bytes of the real RTL."""

    def load(self, name):
        with open(os.path.join(os.environ["CPU11_PANEL_SIM_DIR"], name)) as f:
            return f.read().split("\n")

    def bytes_of(self, name):
        return bytes(int(x, 16) for x in self.load(name) if x.strip())

    def test_fpga_to_host_decodes_to_the_state_of_the_bench(self):
        exp = dict(l.split() for l in self.load("panel_expect.txt") if l.strip())
        data = self.bytes_of("panel_from_fpga.hex")
        self.assertGreater(len(data), 12)
        s = pp.PanelState()
        s.feed(data)
        self.assertTrue(s.complete())
        self.assertEqual((s.n_leds, s.n_keys), (int(exp["n_leds"]), int(exp["n_keys"])))
        self.assertEqual(s.cpu_id, int(exp["cpu"]))
        self.assertEqual(s.pll_mhz, int(exp["pll"]))
        self.assertEqual(s.board_id, int(exp["board"]))
        self.assertEqual(sum(b << i for i, b in enumerate(s.leds())), int(exp["leds"]))
        self.assertEqual(sum(b << i for i, b in enumerate(s.keys())), int(exp["keys"]))

    def test_host_to_fpga_is_what_the_encoder_makes(self):
        want = pp.cmd_report_info() + pp.cmd_report_all() + pp.cmd_keys(0b11010, 5)
        self.assertEqual(self.bytes_of("panel_to_fpga.hex"), want)


if __name__ == "__main__":
    unittest.main()
