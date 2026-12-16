#!/usr/bin/env python3
"""Tests of the light client (tools/cpu11_dbg.py): the LDA loader and the commands against the server and the model.
Run: .venv/bin/python -m unittest tools/test_cpu11_dbg.py -v"""
import io
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cpu11_dbg  # noqa: E402
from test_cpu11_gdb import ServerCase, MOV_IMM_R0, INC_R0, BPT  # noqa: E402


def lda_block(addr, data):
    body = bytes([1, 0]) + (len(data) + 6).to_bytes(2, "little") + addr.to_bytes(2, "little") + bytes(data)
    return body + bytes([(-sum(body)) & 0xFF])


class LdaTest(unittest.TestCase):
    def test_blocks_and_the_start_address(self):
        data = bytes(8) + lda_block(0o1000, b"\x01\x02\x03\x04") + lda_block(0o2000, b"\xAA\xBB") + lda_block(0o1000, b"")
        blocks, start = cpu11_dbg.parse_lda(data)
        self.assertEqual(blocks, [(0o1000, b"\x01\x02\x03\x04"), (0o2000, b"\xAA\xBB")])
        self.assertEqual(start, 0o1000)

    def test_an_odd_start_address_means_no_start(self):
        self.assertEqual(cpu11_dbg.parse_lda(lda_block(1, b""))[1], None)

    def test_bad_checksum_and_bad_start_of_block(self):
        bad = bytearray(lda_block(0o1000, b"\x01\x02"))
        bad[-1] ^= 1
        with self.assertRaises(ValueError):
            cpu11_dbg.parse_lda(bytes(bad))
        with self.assertRaises(ValueError):
            cpu11_dbg.parse_lda(b"\x05\x00\x08\x00")

    def test_numbers_are_octal_unless_prefixed(self):
        self.assertEqual((cpu11_dbg.num("1000"), cpu11_dbg.num("0x1000"), cpu11_dbg.num("0d100")), (0o1000, 0x1000, 100))


class ShellTest(ServerCase):
    def setUp(self):
        super().setUp()
        self.out = io.StringIO()
        self.sh = cpu11_dbg.Shell(self.client, out=self.out)

    def run_cmd(self, line):
        self.out.seek(0)
        self.out.truncate()
        self.sh.onecmd(line)
        return self.out.getvalue()

    def test_regs_set_and_x(self):
        self.assertIn("pc=000000", self.run_cmd("regs"))
        self.run_cmd("set r2 1234")
        self.assertEqual(self.model.r[2], 0o1234)
        self.model.load_words(0o3000, [0o111, 0o222])
        out = self.run_cmd("x 3000 2")
        self.assertIn("003000: 000111 000222", out)
        self.assertIn("003000: 111 000", self.run_cmd("x 3000 2 b"))

    def test_load_lda_sets_the_pc_and_runs_to_a_breakpoint(self):
        words = [MOV_IMM_R0, 0o77, BPT]
        data = lda_block(0o1000, b"".join(w.to_bytes(2, "little") for w in words)) + lda_block(0o1000, b"")
        with tempfile.NamedTemporaryFile(suffix=".lda", delete=False) as f:
            f.write(data)
        try:
            out = self.run_cmd("load " + f.name)
        finally:
            os.unlink(f.name)
        self.assertIn("pc = 001000", out)
        out = self.run_cmd("cont")
        self.assertIn("stopped (signal 5)", out)
        self.assertEqual(self.model.r[0], 0o77)

    def test_load_a_raw_binary(self):
        with tempfile.NamedTemporaryFile(delete=False) as f:
            f.write(b"\x11\x22\x33\x44")
        try:
            self.assertIn("4 bytes at 004000", self.run_cmd("load %s 4000" % f.name))
        finally:
            os.unlink(f.name)
        self.assertEqual(self.model.ram[0o4000:0o4004], b"\x11\x22\x33\x44")

    def test_break_step_cont_and_the_watch_commands(self):
        self.model.load_words(0o1000, [INC_R0, 0o000240, 0o000775])
        self.run_cmd("set pc 1000")
        self.run_cmd("break 1002")
        out = self.run_cmd("cont")
        self.assertIn("breakpoint", out)
        self.assertIn("pc=001002", out)
        self.assertIn("pc=001004", self.run_cmd("step"))
        self.run_cmd("delete 1002")
        self.run_cmd("watch 2000 2")
        self.run_cmd("unwatch 2000 2")
        for a in ("10", "12", "14", "16"):                                  # all four comparators are free again
            self.assertEqual(self.run_cmd("break " + a), "")
        self.assertIn("E06", self.run_cmd("break 20"))

    def test_errors_are_reported_not_raised(self):
        self.assertIn("bad arguments", self.run_cmd("x zz"))
        self.assertIn("E02", self.run_cmd("x 100000 2"))
        self.assertIn("no register", self.run_cmd("set r9 1"))

    def test_disasm_without_the_tool_says_so(self):
        import shutil
        if shutil.which("pdp11-aout-objdump"):
            self.skipTest("the tool is installed")
        self.assertIn("not found", self.run_cmd("disasm 0 4"))


if __name__ == "__main__":
    unittest.main()
