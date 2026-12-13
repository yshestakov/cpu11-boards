#!/usr/bin/env python3
"""Tests of boot_loader.py: the byte-level model of the loader, the restore stub, the images.

Run:  python3 -m unittest tools/test_boot_loader.py -v
"""
import os
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import boot_loader as bl                                             # noqa: E402

TST = os.path.join(HERE, "..", "lib", "soc", "tst")


class LoaderTest(unittest.TestCase):
    def test_listing(self):
        self.assertEqual(bl.loader_words(16), [0o016701, 0o000026, 0o012702, 0o000352, 0o005211, 0o105711, 0o100376,
                                               0o116162, 0o000002, 0o037400, 0o005267, 0o177756, 0o000765, 0o177550])
        self.assertEqual(bl.loader_words(32)[9], 0o077400)
        self.assertEqual(bl.layout(16)["start"], 0o37744)
        self.assertEqual(bl.layout(32)["start"], 0o77744)

    def test_tape_loads_and_jumps(self):
        for kb in (16, 32):
            for n in (2, 44, 214):
                code = bytes((i * 7 + 1) & 0xFF for i in range(n))
                tape, origin = bl.bootstrap_tape(code, kb)
                mem, jump = bl.run_tape(tape, kb)
                self.assertEqual(jump, origin - 12)                     # the stub comes first
                self.assertEqual(bytes(mem[origin + i] for i in range(n)), code)
                self.assertEqual(origin, bl.layout(kb)["load"] + 0o344 - n)   # the user code address does not depend on the stub

    def test_restore_stub_leaves_the_loader_as_it_was(self):
        for kb in (16, 32):
            tape, origin = bl.bootstrap_tape(bytes(range(40)), kb)
            mem, jump = bl.run_tape(tape, kb)
            lay = bl.layout(kb)
            ldr = bl.loader_bytes(kb)
            damaged = [bytes(mem[lay["start"] + i] for i in range(len(ldr)))[i] != ldr[i] for i in range(len(ldr))]
            self.assertTrue(any(damaged), "without the stub the loader is modified")
            bl.run_stub(mem, kb, jump)
            self.assertEqual(bytes(mem[lay["start"] + i] for i in range(len(ldr))), ldr)

    def test_without_stub_it_is_damaged_and_the_second_load_fails(self):
        tape, origin = bl.bootstrap_tape(bytes(range(40)), 16, restore=False)
        mem, jump = bl.run_tape(tape, 16)
        self.assertEqual(jump, origin)
        lay = bl.layout(16)
        self.assertNotEqual(bytes(mem[lay["start"] + i] for i in range(28)), bl.loader_bytes(16))

    def test_limits(self):
        for bad in (b"", b"abc", bytes(216)):
            with self.assertRaises(ValueError):
                bl.bootstrap_tape(bad, 16)
        bl.bootstrap_tape(bytes(214), 16)
        bl.bootstrap_tape(bytes(226), 16, restore=False)
        with self.assertRaises(ValueError):
            bl.bootstrap_tape(bytes(228), 16, restore=False)

    def test_images(self):
        w = bl.mem_words("vm2")
        self.assertEqual((w[0], w[1]), (0o37744, 0o340))
        w = bl.mem_words("vm1")
        self.assertEqual((w[0], w[1]), (0o000137, 0o37744))
        for cpu in ("vm3", "lsi", "f11", "am4"):
            w = bl.mem_words(cpu)
            self.assertEqual((w[0o24 // 2], w[0o26 // 2]), (w[0], 0o340))
        self.assertEqual(bl.mem_words("vm3")[0], 0o77744)
        self.assertEqual(bl.mem_words("f11")[0], 0o77744)

    def test_committed_images_are_current(self):
        for cpu in bl.START:
            with tempfile.TemporaryDirectory() as d:
                out = os.path.join(d, "x.mem")
                bl.write_vmem(out, bl.mem_words(cpu))
                with open(out) as a, open(os.path.join(TST, "boot_%s.mem" % cpu)) as b:
                    self.assertEqual(a.read(), b.read(), cpu)


if __name__ == "__main__":
    unittest.main()
