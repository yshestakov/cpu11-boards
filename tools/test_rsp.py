#!/usr/bin/env python3
"""Tests of the RSP framing (tools/rsp.py). Run: .venv/bin/python -m unittest tools/test_rsp.py -v"""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rsp  # noqa: E402


class EncodeTest(unittest.TestCase):
    def test_known_packets(self):
        self.assertEqual(rsp.encode("OK"), b"$OK#9a")
        self.assertEqual(rsp.encode(""), b"$#00")
        self.assertEqual(rsp.encode(b"S05"), b"$S05#b8")
        self.assertEqual(rsp.encode("g"), b"$g#67")

    def test_checksum_is_the_sum_modulo_256(self):
        self.assertEqual(rsp.checksum(bytes([0xFF, 0x02])), 0x01)
        self.assertEqual(rsp.checksum(b""), 0)

    def test_markers_are_escaped_and_survive_a_round_trip(self):
        data = b"a#b$c}d*e" + bytes(range(256))
        wire = rsp.encode(data)
        body = wire[1:wire.index(b"#", len(wire) - 3)]
        for marker in (b"#", b"$", b"*"):
            self.assertNotIn(marker, body)
        ev = rsp.PacketParser().feed(wire)
        self.assertEqual(ev, [("packet", data)])

    def test_register_hex_helpers(self):
        self.assertEqual(rsp.u16_le_hex(0x1234), "3412")
        self.assertEqual(rsp.u16_le_hex(0x1FFFF), "ffff")
        self.assertEqual(rsp.parse_u16_le_hex("3412"), 0x1234)
        with self.assertRaises(ValueError):
            rsp.parse_u16_le_hex("123")


class ParserTest(unittest.TestCase):
    def test_a_packet_cut_into_single_bytes(self):
        p = rsp.PacketParser()
        out = []
        for b in b"$m1000,10#xx".replace(b"xx", b"%02x" % rsp.checksum(b"m1000,10")):
            out += p.feed(bytes([b]))
        self.assertEqual(out, [("packet", b"m1000,10")])

    def test_several_packets_acks_and_the_interrupt_in_one_chunk(self):
        stream = b"+" + rsp.encode("OK") + b"-" + b"\x03" + rsp.encode("S05")
        self.assertEqual(rsp.PacketParser().feed(stream),
                         [("ack",), ("packet", b"OK"), ("nack",), ("interrupt",), ("packet", b"S05")])

    def test_bad_checksum_is_reported_and_the_next_packet_still_works(self):
        stream = b"$OK#00" + rsp.encode("g")
        ev = rsp.PacketParser().feed(stream)
        self.assertEqual(ev, [("badsum", b"OK"), ("packet", b"g")])

    def test_garbage_between_packets_is_ignored(self):
        self.assertEqual(rsp.PacketParser().feed(b"xyz\n" + rsp.encode("c") + b"\r\n"), [("packet", b"c")])

    def test_a_dollar_inside_a_packet_restarts_it(self):
        self.assertEqual(rsp.PacketParser().feed(b"$mid" + rsp.encode("s")), [("packet", b"s")])

    def test_interrupt_inside_a_packet_is_data_not_an_event(self):
        body = b"a\x03b"
        self.assertEqual(rsp.PacketParser().feed(rsp.encode(body)), [("packet", body)])

    def test_run_length_encoding_is_decoded(self):
        # "0* " is "0" and 3 more ("*" count is the character minus 29, a space is 32)
        raw = b"0* "
        wire = b"$" + raw + b"#" + b"%02x" % rsp.checksum(raw)
        self.assertEqual(rsp.PacketParser().feed(wire), [("packet", b"0000")])

    def test_a_bad_escape_at_the_end_is_a_bad_packet(self):
        raw = b"ab}"
        wire = b"$" + raw + b"#" + b"%02x" % rsp.checksum(raw)
        self.assertEqual(rsp.PacketParser().feed(wire)[0][0], "badsum")

    def test_checksum_digits_are_case_insensitive_hex(self):
        raw = b"\xff\xff"                                # the sum 0x1fe, the checksum 0xfe
        wire = b"$" + raw + b"#FE"
        self.assertEqual(rsp.PacketParser().feed(wire), [("packet", raw)])


if __name__ == "__main__":
    unittest.main()
