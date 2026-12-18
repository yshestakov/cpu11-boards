#!/usr/bin/env python3
"""Tests of the transport of the debug module: the codec (tools/dbg_link.py) and the link against the Python model
(tools/dbg_model.py) with faults injected on the link. Run: .venv/bin/python -m unittest tools/test_dbg_link.py -v"""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dbg_link as dl  # noqa: E402
import dbg_model  # noqa: E402


class CodecTest(unittest.TestCase):
    def test_known_frame_and_the_zero_sum(self):
        f = dl.frame(dl.CMD_READ_REG, bytes([dl.REG_STATUS]))
        self.assertEqual(f, bytes([0x02, 0x01, 0x01, 0x02, 0xFC]))
        for cmd, payload in ((1, b""), (3, bytes(range(5))), (0x7F, bytes(64))):
            body = dl.frame(cmd, payload)[1:]
            self.assertEqual(sum(body) & 0xFF, 0)

    def test_payload_limit(self):
        with self.assertRaises(ValueError):
            dl.frame(1, bytes(65))

    def test_parser_one_byte_at_a_time_and_stx_inside_a_payload(self):
        f = dl.frame(0x00, bytes([0x02, 0x02, 0x10]))
        p, out = dl.FrameParser(), []
        for b in f:
            out += p.feed(bytes([b]))
        self.assertEqual(out, [(0x00, bytes([0x02, 0x02, 0x10]))])

    def test_a_bad_checksum_is_dropped_and_the_next_frame_is_found(self):
        bad = bytearray(dl.frame(0, b"abc"))
        bad[-1] ^= 0x55
        out = dl.FrameParser().feed(bytes(bad) + dl.frame(0, b"ok"))
        self.assertEqual(out, [(0, b"ok")])

    def test_an_impossible_length_resynchronises(self):
        out = dl.FrameParser().feed(bytes([0x02, 0x00, 200]) + dl.frame(0, b"x"))
        self.assertEqual(out, [(0, b"x")])

    def test_reset_forgets_a_half_frame(self):
        p = dl.FrameParser()
        p.feed(dl.frame(0, b"abcdef")[:4])
        p.reset()
        self.assertEqual(p.feed(dl.frame(0, b"z")), [(0, b"z")])


class LinkTest(unittest.TestCase):
    def setUp(self):
        self.model, fd = dbg_model.DebugModel.create()
        self.link = dl.DebugLink(fd, reg_timeout=0.05, mem_timeout=0.1)

    def tearDown(self):
        self.model.close()

    def park(self):
        self.link.write_reg(dl.REG_CTRL, dl.CTRL_ENABLE)
        self.link.command(dl.CTRL_ENABLE | dl.CTRL_HALT)
        for _ in range(200):
            if self.link.status()["parked"]:
                return
        self.fail("the model did not park")

    def test_id(self):
        info = self.link.id()
        self.assertEqual((info["magic"], info["ncomp"]), ("DBG1", 4))
        self.assertEqual(self.link.read_reg(dl.REG_ID), 0x44424731)

    def test_registers_need_a_parked_cpu(self):
        with self.assertRaises(dl.DebugError) as cm:
            self.link.read_reg(dl.REG_R0)
        self.assertEqual(cm.exception.status, dl.ST_BUSY)
        self.park()
        self.link.write_reg(dl.REG_R0 + 3, 0xBEEF)
        self.assertEqual(self.link.read_reg(dl.REG_R0 + 3), 0xBEEF)

    def test_memory_round_trip_in_chunks(self):
        self.park()
        data = bytes((i * 7) & 0xFF for i in range(300))
        self.link.write_mem(0o4000, data)
        self.assertEqual(self.link.read_mem(0o4000, 300), data)
        self.assertEqual(self.model.ram[0o4000:0o4000 + 300], data)

    def test_unmapped_memory_is_a_bus_error_not_a_hang(self):
        self.park()
        with self.assertRaises(dl.DebugError) as cm:
            self.link.read_mem(0o17700000, 2)
        self.assertEqual(cm.exception.status, dl.ST_BUSERR)
        self.assertTrue(self.link.status()["timeout"])

    def test_bad_register_and_bad_command(self):
        with self.assertRaises(dl.DebugError) as cm:
            self.link.read_reg(0x7E)
        self.assertEqual(cm.exception.status, dl.ST_BADREG)
        st, _ = self.link.request(0x55)
        self.assertEqual(st, dl.ST_BADCMD)

    def test_lost_responses_are_repeated(self):
        self.model.drop_responses = 2
        self.assertEqual(self.link.read_reg(dl.REG_ID), 0x44424731)
        self.assertEqual(len([r for r in self.model.requests if r[0] == dl.CMD_READ_REG]), 3)

    def test_a_damaged_response_is_repeated(self):
        self.model.corrupt_responses = 1
        self.assertEqual(self.link.read_reg(dl.REG_ID), 0x44424731)

    def test_no_answer_at_all_is_a_timeout(self):
        self.model.drop_responses = 10
        with self.assertRaises(dl.LinkTimeout):
            self.link.read_reg(dl.REG_ID)

    def test_a_command_that_starts_the_cpu_is_not_repeated(self):
        self.park()
        self.model.requests.clear()
        self.model.drop_responses = 1
        with self.assertRaises(dl.LinkTimeout):
            self.link.command(dl.CTRL_ENABLE | dl.CTRL_RESUME)
        self.assertEqual(len([r for r in self.model.requests if r[0] == dl.CMD_WRITE_REG]), 1)

    def test_a_late_response_is_not_taken_for_the_next_answer(self):
        # a response of an earlier, timed out request arrives from the device before the next request is sent
        stale = dl.frame(dl.ST_OK, (0xDEADBEEF).to_bytes(4, "little"))
        os.write(self.model.sock_dev.fileno(), stale)
        self.assertEqual(self.link.read_reg(dl.REG_ID), 0x44424731)

    def test_a_late_response_after_a_timeout(self):
        self.model.drop_responses = 10
        with self.assertRaises(dl.LinkTimeout):
            self.link.read_reg(dl.REG_STATUS)
        self.model.drop_responses = 0
        os.write(self.model.sock_dev.fileno(), dl.frame(dl.ST_OK, (0x12345678).to_bytes(4, "little")))   # the late answer
        self.assertEqual(self.link.read_reg(dl.REG_ID), 0x44424731)

if __name__ == "__main__":
    unittest.main()
