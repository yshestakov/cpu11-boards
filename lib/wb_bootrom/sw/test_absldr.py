#!/usr/bin/env python3
"""Tests of the absolute loader (absldr.s) in SIMH (`pdp11`, the PC11 reader at 177550): blocks, leaders, the start address,
the error cases. The loader is run from RAM at 01000 (it is position independent, so the same bytes work from a ROM).

Run:  python3 -m unittest lib/wb_bootrom/sw/test_absldr.py -v        (needs pdp11 and pdp11-aout-* for build.sh)
"""
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import lda                                                                     # noqa: E402

LOADER_AT = 0o1000
HAVE = shutil.which("pdp11") and shutil.which("pdp11-aout-as")


def prog(*words):
    return b"".join(struct.pack("<H", w & 0xFFFF) for w in words)


@unittest.skipUnless(HAVE, "pdp11 (SIMH) and the PDP-11 binutils are needed")
class LoaderTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp()
        subprocess.run([os.path.join(HERE, "build.sh"), cls.dir], check=True, stdout=subprocess.DEVNULL)
        cls.loader = open(os.path.join(cls.dir, "absldr.bin"), "rb").read()

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.dir)

    def run_sim(self, tape, examine=(), steps=0):
        """Run the loader on `tape` until a HALT (steps = 0) or for `steps` instructions (a program that ends in a loop);
        returns (the text, the PC after the halt, {address: word} of the examined words)."""
        with open(os.path.join(self.dir, "t.lda"), "wb") as f:
            f.write(tape)
        ini = ["set cpu 11/34", "set ptr enabled", "attach ptr t.lda", "d sp 0"]
        ini += ["d %o %o" % (LOADER_AT + i, self.loader[i] | self.loader[i + 1] << 8) for i in range(0, len(self.loader), 2)]
        ini += ["d pc %o" % LOADER_AT, "step %d" % steps if steps else "run"]
        ini += ["e %o" % a for a in examine] + ["e pc", "e r0-r5", "exit"]
        with open(os.path.join(self.dir, "t.ini"), "w") as f:
            f.write("\n".join(ini) + "\n")
        # stdin must not be inherited: SIMH polls it, and waits for it when it is a pipe that stays open
        out = subprocess.run(["pdp11", "t.ini"], cwd=self.dir, capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL).stdout
        pc = int(re.search(r"^PC:\s+(\d+)", out, re.M).group(1), 8)
        words = {int(a, 8): int(v, 8) for a, v in re.findall(r"^(\d+):\s+(\d+)$", out, re.M)}
        return out, pc, words

    def test_one_block_and_start(self):
        p = prog(0o12737, 0o123456, 0o600, 0)                       # mov $0123456, @$0600 ; halt
        out, pc, w = self.run_sim(lda.tape([(0o400, p)], start=0o400), [0o600])
        self.assertEqual(w[0o600], 0o123456)
        self.assertEqual(pc, 0o410)                                   # the halt of the program, not of the loader

    def test_many_blocks_with_leaders_and_a_gap(self):
        data = bytes((i * 7 + 3) & 0xFF for i in range(600))
        p = prog(0o12737, 0o54321, 0o700, 0)
        tape = lda.tape([(0o2000, data), (0o400, p)], start=0o400, leader=100, chunk=100)
        out, pc, w = self.run_sim(tape, [0o2000, 0o2100, 0o2310, 0o700])
        self.assertEqual(w[0o700], 0o54321)
        for a in (0o2000, 0o2100, 0o2310):
            i = a - 0o2000
            self.assertEqual(w[a], data[i] | data[i + 1] << 8, oct(a))

    def test_odd_start_address_stops_in_the_loader(self):
        out, pc, w = self.run_sim(lda.tape([(0o400, prog(0))], start=0o401), [])
        self.assertTrue(LOADER_AT <= pc < LOADER_AT + len(self.loader), oct(pc))

    def test_checksum_error_stops_in_the_loader_and_does_not_start(self):
        t = bytearray(lda.tape([(0o400, prog(0o12737, 0o1, 0o600, 0))], start=0o400))
        i = t.index(1)                                                # the first block: damage a data byte
        t[i + 8] ^= 0x10
        out, pc, w = self.run_sim(bytes(t), [0o600])
        self.assertTrue(LOADER_AT <= pc < LOADER_AT + len(self.loader), oct(pc))
        self.assertEqual(w.get(0o600, 0), 0)

    def test_leader_with_stray_bytes_is_skipped(self):
        p = prog(0o12737, 0o77, 0o600, 0)
        t = bytes([0, 0, 0o377, 0o2, 0, 1, 0o77]) + lda.tape([(0o400, p)], start=0o400, leader=3)   # a 001 not followed by 000 is not a block
        out, pc, w = self.run_sim(t, [0o600])
        self.assertEqual(w[0o600], 0o77)

    def test_the_loader_uses_no_stack_and_leaves_the_registers_documented(self):
        # SP = 0: a push would go to 177776 (a trap, then a double fault); the program starts with the loader's registers: R5 = PRS, R1 = start
        out, pc, w = self.run_sim(lda.tape([(0o400, prog(0))], start=0o400), [])
        self.assertEqual(pc, 0o402)                                   # halt at 0400, the PC is after it
        self.assertIn("R5:\t177550", out)
        self.assertIn("R1:\t000400", out)

    def test_hello_tape_of_the_boot_rom_tests(self):
        """The tape lib/wb_bootrom/sw/hello.lda (the test program of the simulations of the SoC): it prints LOADED CR LF @."""
        out, pc, w = self.run_sim(open(os.path.join(HERE, "hello.lda"), "rb").read(), [], steps=200000)
        self.assertIn("LOADED\n@", out)                                  # text mode: CR LF is read as \n
        self.assertEqual(pc, 0o424)                                   # the loop at the end of the program

    def test_simh_reads_our_tape(self):
        """An independent check of the tape format (lda.py): the LOAD command of SIMH reads the absolute loader format and puts the same bytes at the same addresses."""
        data = bytes((i * 5 + 1) & 0xFF for i in range(300))
        with open(os.path.join(self.dir, "x.lda"), "wb") as f:
            f.write(lda.tape([(0o2000, data), (0o3000, b"\x12\x34")], start=0o2000, chunk=70))
        ini = ["set cpu 11/34", "load x.lda", "e pc", "e 2000-2007", "e 3000", "exit"]
        with open(os.path.join(self.dir, "x.ini"), "w") as f:
            f.write("\n".join(ini) + "\n")
        out = subprocess.run(["pdp11", "x.ini"], cwd=self.dir, capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL).stdout
        words = {int(a, 8): int(v, 8) for a, v in re.findall(r"^(\d+):\s+(\d+)$", out, re.M)}
        for a in range(0o2000, 0o2010, 2):
            i = a - 0o2000
            self.assertEqual(words[a], data[i] | data[i + 1] << 8, oct(a))
        self.assertEqual(words[0o3000], 0x3412)
        self.assertEqual(int(re.search(r"^PC:\s+(\d+)", out, re.M).group(1), 8), 0o2000)           # the start address of the end block

    def test_size(self):
        self.assertLessEqual(len(self.loader), 512)                   # the window of wb_bootrom


class Mem2LdaTest(unittest.TestCase):
    """mem2lda.py: the tape of a RAM image holds exactly the image (zeros included) and starts at the PC of its vector."""

    def test_pi_f11_roundtrip(self):
        import mem2lda
        tst = os.path.join(HERE, "..", "..", "soc", "tst")
        segs, start = lda.parse(open(os.path.join(tst, "pi_f11.lda"), "rb").read())
        img = mem2lda.read_image(os.path.join(tst, "f11.mem"))
        mem = bytearray(2 * (max(img) + 1))
        for a, d in segs:
            mem[a:a + len(d)] = d
        top = segs[-1][0] + len(segs[-1][1])
        self.assertEqual(top, 0o24006)                                              # up to the last non-zero byte of the image
        for a, w in img.items():
            if 2 * a < top:
                self.assertEqual(mem[2 * a] | mem[2 * a + 1] << 8, w, oct(2 * a))
            else:
                self.assertEqual(w, 0, oct(2 * a))                                  # nothing is cut off
        self.assertEqual(start, img[0])                                             # the PC of the vector at 0
        self.assertEqual(sum(len(d) for _, d in segs), top)                         # contiguous: the zeros are on the tape


class T11TapeTest(unittest.TestCase):
    """lib/soc/tst/t11.lda: the t11 test program with its HALT test skipped (RTS PC at 03042), zero filled to 037777, started at 01600."""

    def test_t11_tape(self):
        import mem2lda
        tst = os.path.join(HERE, "..", "..", "soc", "tst")
        segs, start = lda.parse(open(os.path.join(tst, "t11.lda"), "rb").read())
        img = mem2lda.read_image(os.path.join(tst, "t11.mem"))
        mem = bytearray(0o40000)
        for a, d in segs:
            mem[a:a + len(d)] = d
        self.assertEqual(start, 0o1600)
        self.assertEqual(sum(len(d) for _, d in segs), 0o40000)                    # zero filled to the top of the 16 KB
        self.assertEqual(mem[0o3042] | mem[0o3043] << 8, 0o207)                    # RTS PC where the HALT test begins
        for a, w in img.items():
            if 2 * a != 0o3042:
                self.assertEqual(mem[2 * a] | mem[2 * a + 1] << 8, w, oct(2 * a))


class StartAddressTest(unittest.TestCase):
    """mem2lda.start_address: how the test images of lib/soc/tst start at address 0."""

    def test_the_images(self):
        import mem2lda
        tst = os.path.join(HERE, "..", "..", "soc", "tst")
        want = {"vm1": 0o1622, "vm2": 0o1622, "vm3": 0o1622, "lsi": 0o1622, "am4": 0o1622, "f11": 0o1622, "t11": 0o1600}
        for cpu, start in want.items():
            self.assertEqual(mem2lda.start_address(mem2lda.read_image(os.path.join(tst, cpu + ".mem"))), start, cpu)


if __name__ == "__main__":
    unittest.main()
