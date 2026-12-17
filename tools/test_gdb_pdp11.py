#!/usr/bin/env python3
"""The PDP-11 port of GDB (gdb-port/) against the debug server: the real gdb drives tools/cpu11_gdb.py, which runs on the Python model of the
debug module (tools/dbg_model.py, a tiny CPU with a dozen instructions).

Needs a GDB built for pdp11-aout: set GDB_PDP11=/path/to/gdb, or build it with gdb-port/build.sh (looked for in the usual places); the
symbol and load tests also need pdp11-aout-gcc and pdp11-aout-ld. Skipped without them.
Run: .venv/bin/python -m unittest tools/test_gdb_pdp11.py -v
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cpu11_gdb  # noqa: E402
import dbg_link as dl  # noqa: E402
import dbg_model  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CANDIDATES = [os.environ.get("GDB_PDP11"), os.path.join(ROOT, "build/gdb-pdp11/obj/gdb/gdb"),
              os.path.expanduser("~/work/tmp/gdb-pdp11-build/build2/gdb/gdb")]


def find_gdb():
    for c in CANDIDATES:
        if c and os.path.isfile(c) and os.access(c, os.X_OK):
            return c
    return None


GDB = find_gdb()
HAVE_CC = bool(shutil.which("pdp11-aout-gcc") and shutil.which("pdp11-aout-ld"))


def gdb(args, timeout=60):
    r = subprocess.run([GDB, "-batch", "-nx", "-ex", "set pagination off"] + args, capture_output=True, text=True, timeout=timeout)
    return r.stdout + r.stderr


@unittest.skipUnless(GDB, "no GDB for pdp11-aout (GDB_PDP11, gdb-port/build.sh)")
class RemoteTest(unittest.TestCase):
    """gdb against the server and the model: the demo program of cpu11_gdb.py --demo (MOV #0,R0 / INC R0 / MOV R0,@#2000 / BR, at 1000 octal)."""

    def setUp(self):
        self.model, fd = dbg_model.DebugModel.create()
        self.model.load_words(0o1000, [0o012700, 0, 0o005200, 0o010037, 0o2000, 0o000774])
        self.model.pc = 0o1000
        self.tr = cpu11_gdb.Translator(dl.DebugLink(fd, reg_timeout=0.3, mem_timeout=0.5), poll=0.002)
        self.srv = cpu11_gdb.GdbServer(self.tr)
        port, ready = [], threading.Event()
        threading.Thread(target=self.srv.serve_forever, args=("127.0.0.1", 0, lambda p: (port.append(p), ready.set())), daemon=True).start()
        self.assertTrue(ready.wait(5))
        self.target = "target remote 127.0.0.1:%d" % port[0]

    def tearDown(self):
        self.model.close()

    # The model runs when gdb attaches, so every test sets the state it needs: PC at the start of the program, R0 and the counter word.
    START = ["-ex", "set $pc = 01000", "-ex", "set $r0 = 5", "-ex", "set *(short*)02000 = 0"]

    def test_architecture_registers_and_disassembly(self):
        out = gdb(["-ex", self.target, "-ex", "show architecture", "-ex", "info registers", "-ex", "x/6i 01000", "-ex", "kill"])
        self.assertIn('currently "pdp11"', out)
        for reg in ("r0", "r5", "sp", "pc", "ps"):
            self.assertRegex(out, r"\n%s +[0-7]{6}\b" % reg)
        self.assertIn("mov\t$0, r0", out)
        self.assertIn("inc\tr0", out)
        self.assertIn("mov\tr0, *$2000", out)
        self.assertIn("br\t", out)

    def test_single_step_changes_the_registers(self):
        out = gdb(["-ex", self.target] + self.START + ["-ex", "info registers pc r0", "-ex", "stepi", "-ex", "info registers pc r0",
                                                          "-ex", "stepi", "-ex", "info registers pc r0", "-ex", "kill"])
        self.assertRegex(out, r"pc +001000\nr0 +000005 ")                # as set
        self.assertRegex(out, r"pc +001004\nr0 +000000 ")                # after MOV #0,R0
        self.assertRegex(out, r"pc +001006\nr0 +000001 ")                # after INC R0

    def test_software_breakpoint_and_continue(self):
        out = gdb(["-ex", self.target] + self.START + ["-ex", "break *01006", "-ex", "continue", "-ex", "info registers pc r0", "-ex", "delete", "-ex", "kill"])
        self.assertIn("Breakpoint 1 at 0x206", out)
        self.assertRegex(out, r"Breakpoint 1, 0x0*206")
        self.assertRegex(out, r"pc +001006\nr0 +000001 ")

    def test_the_breakpoint_instruction_is_bpt(self):
        """With always-inserted the breakpoint is in memory: the word GDB wrote is 000003 (the model would stop at any illegal opcode)."""
        out = gdb(["-ex", self.target] + self.START + ["-ex", "set breakpoint always-inserted on", "-ex", "break *01006", "-ex", "kill"])
        self.assertIn("Breakpoint 1 at 0x206", out)
        self.assertEqual(self.model.word(0o1006), 0o000003)

    def test_hardware_watchpoint_reports_old_and_new_value(self):
        out = gdb(["-ex", self.target] + self.START + ["-ex", "watch *(short*)02000", "-ex", "continue", "-ex", "kill"], timeout=90)
        self.assertIn("Hardware watchpoint 1: *(short*)02000", out)
        self.assertIn("Old value = 0", out)
        self.assertIn("New value = 1", out)

    def test_info_registers_is_octal_with_the_signed_value_and_the_decoded_psw(self):
        out = gdb(["-ex", self.target, "-ex", "set $r0 = 0144306", "-ex", "set $r1 = 7", "-ex", "set $ps = 0x35", "-ex", "set $sp = 01000",
                   "-ex", "info registers", "-ex", "info registers ps", "-ex", "kill"])
        self.assertRegex(out, r"\nr0 +144306 +-14138\n")                # six octal digits, then the value as a signed number
        self.assertRegex(out, r"\nr1 +000007 +7\n")
        self.assertRegex(out, r"\nsp +001000\n")
        self.assertRegex(out, r"\nps +000045 +pri 1 +--Z-C\n")         # 0x35 written; the model keeps no T bit: 045 = priority 1, Z and C
        self.assertEqual(len(re.findall(r"\nps +000045", out)), 2)      # also for "info registers ps" alone
        self.assertNotIn("0x0", out.split("\nr0")[1].split("Kill")[0]) # no hex in the register lines

    def test_the_gdbinit_helpers(self):
        out = gdb(["-x", os.path.join(ROOT, "gdb-port/pdp11.gdbinit"), "-ex", self.target, "-ex", "set *(short*)01000 = 0123456",
                   "-ex", "set $sp = 01000", "-ex", "stack 2", "-ex", "words 01000 1", "-ex", "bytes 01000 2", "-ex", "psw", "-ex", "kill"])
        self.assertRegex(out, r"0x200:\t0123456\t")                     # stack: octal words after the hex address label
        self.assertEqual(len(re.findall(r"0x200:\t0123456", out)), 2)    # stack and words
        self.assertRegex(out, r"0x200:\t056\t0247\n")                   # bytes: 0123456 = 0xa72e, low byte first: 056, 0247
        self.assertRegex(out, r"\nps +0000?\d* +pri \d +[-TNZVC]{5}")

    def test_memory_write_and_read(self):
        out = gdb(["-ex", self.target, "-ex", "set *(short*)03000 = 0x1234", "-ex", "print/x *(short*)03000", "-ex", "kill"])
        self.assertIn("$1 = 0x1234", out)
        self.assertEqual(self.model.word(0o3000), 0x1234)


@unittest.skipUnless(GDB, "no GDB for pdp11-aout")
class DataModelTest(unittest.TestCase):
    def test_sizes_of_the_types(self):
        out = gdb(["-ex", "set architecture pdp11", "-ex", "print sizeof(short)", "-ex", "print sizeof(int)", "-ex", "print sizeof(long)",
                   "-ex", "print sizeof(long long)", "-ex", "print sizeof(char *)", "-ex", "print sizeof(float)", "-ex", "print sizeof(double)"])
        self.assertEqual([l for l in out.splitlines() if l.startswith("$")], ["$1 = 2", "$2 = 2", "$3 = 4", "$4 = 8", "$5 = 2", "$6 = 4", "$7 = 8"])


@unittest.skipUnless(GDB and HAVE_CC, "needs the GDB and pdp11-aout-gcc / pdp11-aout-ld")
class ObjectFileTest(unittest.TestCase):
    """The symbols of an a.out file, and downloading it with load."""

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp(prefix="gdbpdp11-", dir=os.environ.get("TMPDIR"))
        src = os.path.join(ROOT, "gdb-port/example/p.c")
        subprocess.run(["pdp11-aout-gcc", "-O0", "-c", src, "-o", os.path.join(cls.tmp, "p.o")], check=True, capture_output=True)
        cls.exe = os.path.join(cls.tmp, "p.out")
        subprocess.run(["pdp11-aout-ld", "-Ttext", "0x1000", "-e", "_start", "-o", cls.exe, os.path.join(cls.tmp, "p.o")], check=True, capture_output=True)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def test_functions_variables_and_the_text_address(self):
        out = gdb([self.exe, "-ex", "info files", "-ex", "info functions", "-ex", "info variables"])
        self.assertIn("0x00001000 - 0x00001058 is .text", out)        # the sections are at the link address, not at 0
        self.assertRegex(out, r"0x00001000 +add")
        self.assertRegex(out, r"0x00001024 +start")
        self.assertRegex(out, r"0x00001058 +counter")
        self.assertNotRegex(out, r"0x[0-9a-f]+ +\S*p(\.|\[)o\b")           # the object file marker of the linker is not a function (GDB prints p.o as p[o])

    def test_disassembly_and_breakpoints_after_the_prologue(self):
        out = gdb([self.exe, "-ex", "disassemble add", "-ex", "break add", "-ex", "break start", "-ex", "info symbol 0x1014"])
        self.assertIn("mov\tr5, -(sp)", out)
        self.assertIn("rts\tpc", out)
        self.assertIn("Breakpoint 1 at 0x1008", out)                   # add+8: after "mov r5,-(sp); mov sp,r5; add $-2,sp"
        self.assertRegex(out, r"Breakpoint 2 at 0x10[0-9a-f]{2}")
        self.assertIn("add + 20 in section .text", out)

    def test_info_registers_shows_the_symbol_of_the_pc(self):
        model, fd = dbg_model.DebugModel.create()
        try:
            tr = cpu11_gdb.Translator(dl.DebugLink(fd, reg_timeout=0.3, mem_timeout=0.5), poll=0.002)
            srv = cpu11_gdb.GdbServer(tr)
            port, ready = [], threading.Event()
            threading.Thread(target=srv.serve_forever, args=("127.0.0.1", 0, lambda p: (port.append(p), ready.set())), daemon=True).start()
            ready.wait(5)
            out = gdb([self.exe, "-ex", "target remote 127.0.0.1:%d" % port[0], "-ex", "set $pc = 0x1008", "-ex", "info registers pc", "-ex", "kill"])
            self.assertRegex(out, r"\npc +010010 +<add\+8>\n")            # 0x1008 = 010010, eight bytes into add
        finally:
            model.close()

    def test_unwinder_in_every_phase_of_a_call(self):
        """bt of add (called by start at 0x103e, return address 0x1042) with the registers and the stack set by hand: at the first
        instruction, after "mov r5,-(sp)", in the body (r5 is the frame), and at "rts pc" after the frame was removed."""
        model, fd = dbg_model.DebugModel.create()
        try:
            tr = cpu11_gdb.Translator(dl.DebugLink(fd, reg_timeout=0.3, mem_timeout=0.5), poll=0.002)
            srv = cpu11_gdb.GdbServer(tr)
            port, ready = [], threading.Event()
            threading.Thread(target=srv.serve_forever, args=("127.0.0.1", 0, lambda p: (port.append(p), ready.set())), daemon=True).start()
            ready.wait(5)
            setup = lambda pc, sp, r5, words: (["-ex", "set $pc = %#x" % pc, "-ex", "set $sp = %#x" % sp, "-ex", "set $r5 = %#x" % r5] +
                                               sum([["-ex", "set *(short*)%#x = %#x" % (a, v)] for a, v in words], []) + ["-ex", "bt"])
            cases = {
                "entry":    setup(0x1000, 0x3f4, 0x3fe, [(0x3f4, 0x1042)]),                           # return address on top of the stack
                "pushed":   setup(0x1002, 0x3f2, 0x3fe, [(0x3f2, 0x3fe), (0x3f4, 0x1042)]),            # r5 saved, not yet the frame
                "body":     setup(0x1010, 0x3f0, 0x3f2, [(0x3f2, 0x3fe), (0x3f4, 0x1042)]),            # r5 is the frame: [r5] = saved r5, [r5+2] = return
                "epilogue": setup(0x1022, 0x3f4, 0x3fe, [(0x3f4, 0x1042)]),                            # at rts pc: r5 has been restored
            }
            base = [self.exe, "-ex", "target remote 127.0.0.1:%d" % port[0], "-ex", "load"]
            for name, cmds in cases.items():
                out = gdb(base + cmds + ["-ex", "kill"])
                self.assertRegex(out, r"#0 +0x0*10[0-9a-f]{2} in add \(\)", name)
                self.assertRegex(out, r"#1 +0x0*1042 in start \(\)", name)
                out = gdb(base + cmds[:-2] + ["-ex", "up", "-ex", "info registers sp pc", "-ex", "kill"])
                self.assertRegex(out, r"\nsp +001766\b", name)                          # the caller's SP: above the return address
                self.assertRegex(out, r"\npc +010102 +<start\+30>", name)
        finally:
            model.close()

    def test_load_writes_the_program_where_it_is_linked(self):
        model, fd = dbg_model.DebugModel.create()
        try:
            tr = cpu11_gdb.Translator(dl.DebugLink(fd, reg_timeout=0.3, mem_timeout=0.5), poll=0.002)
            srv = cpu11_gdb.GdbServer(tr)
            port, ready = [], threading.Event()
            threading.Thread(target=srv.serve_forever, args=("127.0.0.1", 0, lambda p: (port.append(p), ready.set())), daemon=True).start()
            ready.wait(5)
            out = gdb([self.exe, "-ex", "target remote 127.0.0.1:%d" % port[0], "-ex", "load", "-ex", "x/2i add", "-ex", "kill"])
            self.assertIn("Loading section .text, size 0x58 lma 0x1000", out)
            with open(self.exe, "rb") as f:
                body = f.read()[16:16 + 0x58]
            self.assertEqual(bytes(model.ram[0o10000:0o10000 + 0x58]), body)
        finally:
            model.close()


if __name__ == "__main__":
    unittest.main()
