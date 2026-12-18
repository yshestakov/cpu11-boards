#!/usr/bin/env python3
"""The host software against the RTL: the real DebugLink, Translator, GdbServer and RspClient talk to wb_dbg and the vm2 core in a simulation
(lib/soc/tb/wb_soc_dbg_cosim_tb.v, tools/dbg_cosim.py). Nothing here is the Python model of the module.

Needs iverilog and fusesoc (FUSESOC=/path/to/fusesoc, or on PATH, or next to the interpreter, or the one of ../cpu11); it is skipped otherwise.
The simulation runs at a few ten thousand clocks per second, so a test takes tens of seconds.
Run: .venv/bin/python -m unittest tools/test_dbg_cosim.py -v
"""
import glob
import os
import shutil
import sys
import tempfile
import threading
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cpu11_gdb  # noqa: E402
import dbg_cosim  # noqa: E402
import dbg_link as dl  # noqa: E402
import rsp_client  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def find_fusesoc():
    for cand in (os.environ.get("FUSESOC"), shutil.which("fusesoc"), os.path.join(os.path.dirname(sys.executable), "fusesoc"),
                 os.path.expanduser("~/work/cpu11/.venv/bin/fusesoc")):
        if cand and os.path.exists(cand):
            return cand
    return None


class CosimCase(unittest.TestCase):
    cpu = "vm2"
    kind = "cosim"
    build_dir = None
    tmp = None

    @classmethod
    def setUpClass(cls):
        fusesoc = find_fusesoc()
        if not fusesoc or not shutil.which("iverilog") or not shutil.which("vvp"):
            raise unittest.SkipTest("iverilog or fusesoc not found")
        cls.tmp = tempfile.mkdtemp(prefix="cosim-", dir=os.environ.get("TMPDIR"))
        cls.build_dir = dbg_cosim.build(cls.tmp, fusesoc=fusesoc, cwd=ROOT, cpu=cls.cpu, kind=cls.kind)

    @classmethod
    def tearDownClass(cls):
        if cls.tmp:
            shutil.rmtree(cls.tmp, ignore_errors=True)

    def setUp(self):
        self.sim = dbg_cosim.CoSim.start(self.build_dir)
        self.link = dl.DebugLink(self.sim.fd, reg_timeout=10, mem_timeout=20)
        self.link.write_reg(dl.REG_CTRL, dl.CTRL_ENABLE)
        end = 0
        while self.kind == "cosim" and not self.link.status()["parked"]:    # the test program runs a delay loop and then a BPT
            end += 1
            self.assertLess(end, 2000, "the CPU did not reach the BPT")
        self.tr = cpu11_gdb.Translator(self.link, poll=0.05, attach_timeout=240)      # the simulated CPUs are slow, especially the vm1
        self.srv = cpu11_gdb.GdbServer(self.tr)
        port, ready = [], threading.Event()
        threading.Thread(target=self.srv.serve_forever, args=("127.0.0.1", 0, lambda p: (port.append(p), ready.set())), daemon=True).start()
        self.assertTrue(ready.wait(5))
        self.client = rsp_client.RspClient.connect("127.0.0.1", port[0], timeout=300.0)       # the server attaches first: a slow simulated CPU needs minutes
        self.client.supported()
        self.client.stop_reason()

    def tearDown(self):
        try:
            self.client.close()
        finally:
            self.sim.close()

    def goto(self, pc, **regs):
        r = self.client.regs()
        r["pc"] = pc
        r.update(regs)
        self.client.set_regs(r)


class CosimTests:
    """The scenarios; run for every CPU that has a test image (a subclass sets `cpu`)."""

    def test_registers_at_the_bpt_and_memory(self):
        self.assertEqual(self.link.id()["ncomp"], 4)
        r = self.client.regs()
        self.assertEqual([r[n] for n in ("r0", "r1", "r2", "r3", "r4", "r5", "sp", "pc", "ps")],
                         [1, 2, 3, 5, 0, 4, 0o2000, 0o1040, 0o340])
        self.client.write_mem(0o3000, bytes([0x11, 0x22, 0x33, 0x44, 0x55]))
        self.assertEqual(self.client.read_mem(0o3000, 5), bytes([0x11, 0x22, 0x33, 0x44, 0x55]))
        self.assertEqual(self.client.read_mem(0o1040, 2), (0o000003).to_bytes(2, "little"))
        self.goto(0o1040, r1=0o123456, r5=0o177777)
        r = self.client.regs()
        self.assertEqual((r["r1"], r["r5"], r["r0"]), (0o123456, 0o177777, 1))

    def test_step_and_free_run_to_the_next_bpt(self):
        self.goto(0o1042)                                 # past the BPT
        self.assertEqual(self.client.step(timeout=60), {"signal": 5, "kind": None, "addr": None})
        r = self.client.regs()
        self.assertEqual((r["pc"], r["r0"]), (0o1044, 2))
        stop = self.client.cont(timeout=120)              # free run: MOV R0,@#3000 and the second BPT
        self.assertEqual(stop["signal"], 5)
        r = self.client.regs()
        self.assertEqual((r["pc"], r["r0"]), (0o1052, 3))
        self.assertEqual(self.client.read_mem(0o3000, 2), (3).to_bytes(2, "little"))

    def test_hardware_breakpoint_and_the_bpt_lookalike(self):
        self.goto(0o1100)
        self.client.set_break(0o1124)
        stop = self.client.cont(timeout=240)
        self.assertEqual((stop["signal"], stop["kind"]), (5, "hwbreak"))
        r = self.client.regs()
        self.assertEqual((r["pc"], r["r3"], r["r2"]), (0o1124, 3, 5))        # MOV #3,R3 with its operand 000003 was not taken for a BPT
        self.client.clear_break(0o1124)
        stop = self.client.cont(timeout=240)               # a BPT of the program, reported at its own address
        self.assertEqual((stop["signal"], stop["kind"]), (5, None))
        self.assertEqual(self.client.regs()["pc"], 0o1126)

    def test_write_watchpoint(self):
        self.goto(0o1100, ps=0)                              # priority 0: the debug interrupt of a free-run watchpoint can be taken
        self.client.set_watch(0o3010, "w", 2)
        stop = self.client.cont(timeout=240)
        self.assertEqual((stop["signal"], stop["kind"], stop["addr"]), (5, "watch", 0o3010))
        r = self.client.regs()
        # the watchpoint runs the program free: the debug interrupt stops it at the CPU's own instruction boundary, 0 to 2 instructions after the store
        self.assertIn(r["pc"], (0o1114, 0o1116, 0o1106))
        self.assertEqual(r["r2"], 1)

    def test_ctrl_c_stops_a_run(self):
        self.goto(0o1140)                                  # BR .
        self.client.set_break(0o1000)                      # a breakpoint that is never reached makes `c` a RUN
        self.client.cont_nowait()
        self.client.interrupt()
        stop = self.client.wait_stop(timeout=120)
        self.assertEqual(stop["signal"], 2)
        self.assertEqual(self.client.regs()["pc"], 0o1140)


class CosimVm2Test(CosimTests, CosimCase):
    cpu = "vm2"


class CosimVm3Test(CosimTests, CosimCase):
    cpu = "vm3"


class LoopTests:
    """The counting loop of the boards (R0 counts, MOV R0,@#3000) with a line clock interrupt every 200 us: what the board tests do."""

    def test_breakpoint_in_the_loop_counts_every_iteration(self):
        self.client.set_break(0o1010)
        prev = None
        for i in range(25):
            stop = self.client.cont(timeout=240)
            r = self.client.regs()
            self.assertEqual((stop["signal"], stop["kind"], r["pc"]), (5, "hwbreak", 0o1010), "iteration %d" % i)
            if prev is not None:
                self.assertEqual(r["r0"], (prev + 1) & 0xFFFF, "iteration %d: R0 %o after %o" % (i, r["r0"], prev))
            prev = r["r0"]
            self.client.step(timeout=240)                  # off the breakpoint address, as GDB does

    def test_every_step_executes_an_instruction(self):
        """A latched line clock interrupt must not consume a step (the trace entry after its RTI comes before the instruction)."""
        self.goto(0o1006)
        expect = [0o1010, 0o1014, 0o1006]               # INC R0; MOV R0,@#3000 (2 words); BR
        for i in range(24):
            stop = self.client.step(timeout=240)
            r = self.client.regs()
            self.assertEqual((stop["signal"], r["pc"]), (5, expect[i % 3]), "step %d: pc %o" % (i, r["pc"]))
            self.assertEqual(r["ps"] & 0o340, 0, "the program's priority is back after step %d" % i)

    def test_free_run_watchpoint_counts_every_iteration(self):
        """A write watchpoint at the counter: the program runs free (no stepping), the debug interrupt stops it after the store."""
        self.client.set_watch(0o3000, "w", 2)
        prev = None
        for i in range(12):
            stop = self.client.cont(timeout=240)
            r = self.client.regs()
            self.assertEqual((stop["signal"], stop["kind"], stop["addr"]), (5, "watch", 0o3000), "stop %d" % i)
            self.assertTrue(r["pc"] in (0o1014, 0o1006, 0o1010, 0o1016), "stop %d: the PC %o is not just after the store" % (i, r["pc"]))
            if prev is not None:
                self.assertEqual(r["r0"] & 0xFFFF, (prev + 1) & 0xFFFF, "stop %d: R0 %o after %o" % (i, r["r0"], prev))
            prev = r["r0"]
        self.assertEqual(self.link.status()["reason"], 5)

    def test_ctrl_c_of_a_free_run_in_the_loop(self):
        for i in range(10):
            self.client.cont_nowait()
            self.client.interrupt()
            stop = self.client.wait_stop(timeout=240)
            r = self.client.regs()
            self.assertEqual(stop["signal"], 2, "round %d" % i)
            self.assertTrue(0o1006 <= r["pc"] <= 0o1014 and r["sp"] == 0o2000, "round %d: %s" % (i, {k: oct(v) for k, v in r.items()}))


class CosimVm1Test(CosimTests, CosimCase):
    cpu = "vm1"


class CosimT11Test(CosimTests, CosimCase):
    cpu = "t11"


class CosimF11Test(CosimTests, CosimCase):
    cpu = "f11"


class CosimAm4Test(CosimTests, CosimCase):
    cpu = "am4"


class CosimLsiTest(CosimTests, CosimCase):
    cpu = "lsi"


class LoopVm2Test(LoopTests, CosimCase):
    cpu, kind = "vm2", "loop"


class LoopVm3Test(LoopTests, CosimCase):
    cpu, kind = "vm3", "loop"


class LoopT11Test(LoopTests, CosimCase):
    cpu, kind = "t11", "loop"


class LoopVm1Test(LoopTests, CosimCase):
    cpu, kind = "vm1", "loop"


class LoopF11Test(LoopTests, CosimCase):
    cpu, kind = "f11", "loop"


class LoopAm4Test(LoopTests, CosimCase):
    cpu, kind = "am4", "loop"


class LoopLsiTest(LoopTests, CosimCase):
    cpu, kind = "lsi", "loop"


if __name__ == "__main__":
    unittest.main()
