#!/usr/bin/env python3
"""End to end tests of the RSP server (tools/cpu11_gdb.py): the light client (tools/rsp_client.py) over TCP, the server, the debug link and the
Python model of the module with a tiny CPU (tools/dbg_model.py).

Run: .venv/bin/python -m unittest tools/test_cpu11_gdb.py -v
"""
import os
import shutil
import subprocess
import sys
import threading
import time
import unittest
import xml.etree.ElementTree as ET

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cpu11_gdb  # noqa: E402
import dbg_link as dl  # noqa: E402
import dbg_model  # noqa: E402
import rsp  # noqa: E402
import rsp_client  # noqa: E402

MOV_IMM_R0, INC_R0, NOP, BPT = 0o012700, 0o005200, 0o000240, 0o000003


class ServerCase(unittest.TestCase):
    allow_io = False

    def setUp(self):
        self.model, fd = dbg_model.DebugModel.create()
        self.link = dl.DebugLink(fd, reg_timeout=0.2, mem_timeout=0.3)
        self.tr = cpu11_gdb.Translator(self.link, allow_io=self.allow_io, poll=0.002)
        self.srv = cpu11_gdb.GdbServer(self.tr)
        port = []
        ready = threading.Event()
        self.thread = threading.Thread(target=self.srv.serve_forever, args=("127.0.0.1", 0, lambda p: (port.append(p), ready.set())), daemon=True)
        self.thread.start()
        self.assertTrue(ready.wait(5))
        self.client = rsp_client.RspClient.connect("127.0.0.1", port[0], timeout=3.0)
        self.client.supported()                           # the first thing GDB does
        self.client.stop_reason()                         # the server attaches when the client connects: wait until it has
        time.sleep(0.05)

    def tearDown(self):
        try:
            self.client.close()
        finally:
            self.model.close()

    def load(self, addr, words):
        data = b"".join(w.to_bytes(2, "little") for w in words)
        self.client.write_mem(addr, data)

    def goto(self, pc, **regs):
        r = self.client.regs()
        r["pc"] = pc
        r.update(regs)
        self.client.set_regs(r)


class BasicsTest(ServerCase):
    def test_attach_stops_the_cpu_and_the_stop_reply(self):
        self.assertEqual(self.client.stop_reason(), {"signal": 5, "kind": None, "addr": None})
        self.assertTrue(self.model.parked and self.model.enable)

    def test_supported_and_the_target_description(self):
        text = self.client.supported()
        self.assertIn("PacketSize=1000", text)
        self.assertIn("qXfer:features:read+", text)
        xml = self.client.target_xml()
        root = ET.fromstring(xml.replace('<!DOCTYPE target SYSTEM "gdb-target.dtd">', ""))
        self.assertEqual(root.find("architecture").text, "pdp11")
        regs = [(r.get("name"), r.get("bitsize"), r.get("regnum")) for r in root.iter("reg")]
        self.assertEqual(regs, [("r0", "16", "0"), ("r1", "16", "1"), ("r2", "16", "2"), ("r3", "16", "3"), ("r4", "16", "4"),
                                ("r5", "16", "5"), ("sp", "16", "6"), ("pc", "16", "7"), ("ps", "16", "8")])

    def test_unsupported_packets_get_the_empty_reply(self):
        for pkt in ("vMustReplyEmpty", "Hg0", "qC", "qfThreadInfo", "Z0,1000,2", "z0,1000,2", "X1000,0:", "p0", "P0=0", "vCont?", "qOffsets"):
            self.assertEqual(self.client.transact(pkt), b"", pkt)

    def test_registers_g_and_G(self):
        self.model.r = [1, 2, 3, 4, 5, 6]
        self.model.sp, self.model.pc, self.model.psw = 0o777000, 0o1234, 0o14
        wire = self.client.request("g").decode()
        self.assertEqual(len(wire), 36)
        self.assertEqual(wire, "".join(rsp.u16_le_hex(v) for v in (1, 2, 3, 4, 5, 6, 0o777000 & 0xFFFF, 0o1234, 0o14)))
        regs = self.client.regs()
        regs.update(r0=0xAAAA, r5=0x5555, sp=0o1700, pc=0o2000, ps=0o300)
        self.client.set_regs(regs)
        self.assertEqual((self.model.r[0], self.model.r[5], self.model.sp, self.model.pc, self.model.psw), (0xAAAA, 0x5555, 0o1700, 0o2000, 0o300))

    def test_G_with_a_wrong_length_is_an_error(self):
        self.assertEqual(self.client.transact("G" + "00" * 17), b"E01")

    def test_memory_m_and_M(self):
        self.client.write_mem(0o3000, b"\x01\x02\x03")        # an odd length
        self.assertEqual(self.client.read_mem(0o3000, 3), b"\x01\x02\x03")
        data = bytes(range(200))
        self.client.write_mem(0o4000, data)
        self.assertEqual(self.client.read_mem(0o4000, 200), data)
        self.assertEqual(self.client.transact("m3000,0"), b"")

    def test_memory_errors(self):
        self.assertEqual(self.client.transact("m8000,2"), b"E02")        # 0100000: not RAM, a bus error from the module
        self.assertEqual(self.client.transact("mfffe,4"), b"E01")        # past 64 KB
        self.assertEqual(self.client.transact("mzz,2"), b"E01")
        self.assertEqual(self.client.transact("M1000,2:01"), b"E01")     # the length does not match the data

    def test_the_io_page_is_refused_without_allow_io(self):
        self.assertEqual(self.client.transact("mff70,2"), b"E05")        # 177560
        self.assertEqual(self.model.device_reads, 0)


class AttachTest(unittest.TestCase):
    def test_comparators_left_over_from_an_earlier_session_are_cleared(self):
        model, fd = dbg_model.DebugModel.create()
        try:
            model.cmp_addr[1], model.cmp_ctrl[1] = 0o1000, 1 | (dl.CMP_TYPE_WRITE << 1) | (1 << 4)
            tr = cpu11_gdb.Translator(dl.DebugLink(fd, reg_timeout=0.2), poll=0.002)
            tr.attach()
            self.assertEqual(model.cmp_ctrl, [0, 0, 0, 0])
            self.assertTrue(model.parked)
        finally:
            model.close()

    def test_a_cpu_that_does_not_stop_is_an_error(self):
        model, fd = dbg_model.DebugModel.create()
        try:
            tr = cpu11_gdb.Translator(dl.DebugLink(fd, reg_timeout=0.2), poll=0.002)
            model.halt_req = False
            model.step_instruction = lambda: None                 # a CPU that never reaches an instruction boundary with the request
            with self.assertRaises(dl.DebugError):
                tr.attach(timeout=0.3)
        finally:
            model.close()


class IoAllowedTest(ServerCase):
    allow_io = True

    def test_the_io_page_is_a_physical_access_when_allowed(self):
        r = self.client.request("m%x,2" % 0o177562)
        self.assertEqual(r, b"5a5a")
        self.assertEqual(self.model.device_reads, 2)


class RunControlTest(ServerCase):
    def test_step_executes_one_instruction(self):
        self.load(0o1000, [MOV_IMM_R0, 7, INC_R0, NOP])
        self.goto(0o1000)
        self.assertEqual(self.client.step()["signal"], 5)
        self.assertEqual((self.client.regs()["r0"], self.client.regs()["pc"]), (7, 0o1004))
        self.client.step()
        regs = self.client.regs()
        self.assertEqual((regs["r0"], regs["pc"]), (8, 0o1006))
        self.client.step()
        self.assertEqual(self.client.regs()["pc"], 0o1010)

    def test_continue_stops_at_a_software_breakpoint(self):
        self.load(0o1000, [0o012701, 5, BPT])
        self.goto(0o1000)
        stop = self.client.cont()
        self.assertEqual(stop["signal"], 5)
        regs = self.client.regs()
        self.assertEqual((regs["r1"], regs["pc"]), (5, 0o1004))             # the address of the BPT

    def program_loop(self):
        self.load(0o1000, [INC_R0, NOP, 0o000775])                          # INC R0; NOP; BR to the INC
        self.goto(0o1000, r0=0)

    def test_hardware_breakpoint_stops_before_the_instruction_and_is_stepped_over(self):
        self.program_loop()
        self.client.set_break(0o1002)
        stop = self.client.cont()
        self.assertEqual(stop["signal"], 5)
        regs = self.client.regs()
        self.assertEqual((regs["pc"], regs["r0"]), (0o1002, 1))
        stop = self.client.cont()                                           # from the breakpoint address: runs on, comes round again
        regs = self.client.regs()
        self.assertEqual((regs["pc"], regs["r0"]), (0o1002, 2))
        self.client.clear_break(0o1002)
        self.assertEqual(self.client.transact("z1,%x,2" % 0o1002), b"E01")   # not set any more

    def test_no_hwbreak_stop_reply_for_a_client_that_did_not_ask(self):
        self.client.transact("qSupported")                                  # without hwbreak+
        self.program_loop()
        self.client.set_break(0o1002)
        stop = self.client.cont()
        self.assertEqual((stop["signal"], stop["kind"]), (5, None))

    def test_hwbreak_stop_reply_when_the_client_asked_for_it(self):
        self.program_loop()
        self.client.set_break(0o1002)
        self.assertEqual(self.client.cont()["kind"], "hwbreak")

    def test_watchpoint_reports_the_address_and_the_kind(self):
        self.load(0o1000, [MOV_IMM_R0, 0, INC_R0, 0o010037, 0o2000, 0o000774])   # MOV #0,R0; INC R0; MOV R0,@#2000; BR to the INC
        self.goto(0o1000)
        self.client.set_watch(0o2000, "w", 2)
        stop = self.client.cont()
        self.assertEqual((stop["kind"], stop["addr"]), ("watch", 0o2000))
        self.assertEqual(self.client.regs()["r0"], 1)
        self.client.clear_watch(0o2000, "w", 2)
        self.client.set_watch(0o2000, "a", 2)                               # an access watchpoint fires on the next write as well
        stop = self.client.cont()
        self.assertEqual((stop["kind"], stop["addr"]), ("awatch", 0o2000))

    def test_a_watchpoint_runs_the_program_free_and_a_breakpoint_steps_it(self):
        """A data comparator needs no stepping (the debug interrupt stops the CPU), an execution comparator does (RUN)."""
        self.load(0o1000, [MOV_IMM_R0, 0, INC_R0, 0o010037, 0o2000, 0o000774])
        self.goto(0o1000)
        self.client.set_watch(0o2000, "w", 2)
        self.client.cont()
        self.assertEqual(self.model.mode, "free")                           # RESUME
        self.client.clear_watch(0o2000, "w", 2)
        self.client.set_break(0o1002)
        self.client.set_watch(0o2000, "w", 2)
        self.goto(0o1004)
        self.client.cont()
        self.assertEqual(self.model.mode, "run")                            # a breakpoint is set: RUN, the watchpoint is evaluated there too

    def test_watch_run_option_forces_stepping_for_a_watchpoint(self):
        self.tr.watch_via_run = True
        self.load(0o1000, [MOV_IMM_R0, 0, INC_R0, 0o010037, 0o2000, 0o000774])
        self.goto(0o1000)
        self.client.set_watch(0o2000, "w", 2)
        stop = self.client.cont()
        self.assertEqual((stop["kind"], stop["addr"]), ("watch", 0o2000))
        self.assertEqual(self.model.mode, "run")

    def test_read_watchpoint(self):
        self.load(0o1000, [0o013700, 0o2000, NOP, 0o000774 + 0])            # MOV @#2000,R0; NOP; BR back
        self.load(0o1006, [0o000773])
        self.goto(0o1000)
        self.client.set_watch(0o2000, "r", 2)
        stop = self.client.cont()
        self.assertEqual((stop["kind"], stop["addr"]), ("rwatch", 0o2000))

    def test_comparators_run_out_with_E06_and_come_back(self):
        for i in range(4):
            self.client.set_break(0o1000 + 2 * i)
        self.assertEqual(self.client.transact("Z1,2000,2"), b"E06")
        self.client.clear_break(0o1002)
        self.client.set_break(0o2000)

    def test_bad_watch_requests(self):
        self.assertEqual(self.client.transact("Z2,1001,2"), b"E01")          # not aligned to its length
        self.assertEqual(self.client.transact("Z2,1000,3"), b"E01")          # not a power of two
        self.assertEqual(self.client.transact("Z2,1000,40"), b"E01")         # longer than 32
        self.assertEqual(self.client.transact("Z9,1000,2"), b"")             # no such type

    def test_ctrl_c_stops_a_running_program(self):
        self.goto(0)                                                         # the idle program BR .
        self.client.cont_nowait()
        time.sleep(0.05)
        self.client.interrupt()
        stop = self.client.wait_stop(3.0)
        self.assertEqual(stop["signal"], 2)

    def test_a_request_while_the_target_runs_is_refused(self):
        self.client.cont_nowait()
        time.sleep(0.05)
        self.assertEqual(self.client.transact("m1000,2"), b"E03")
        self.client.interrupt()
        self.client.wait_stop(3.0)
        self.assertEqual(self.client.request("m1000,2"), b"0000")

    def test_continue_at_an_address(self):
        self.load(0o3000, [0o012701, 9, BPT])
        stop = self.client.cont(addr=0o3000)
        self.assertEqual(self.client.regs()["r1"], 9)

    def test_detach_resumes_the_program(self):
        self.assertEqual(self.client.detach(), b"OK")
        time.sleep(0.1)
        self.assertFalse(self.model.parked)


class ProtocolTest(ServerCase):
    def test_a_bad_checksum_gets_a_minus_and_a_good_packet_works_after(self):
        self.client.sock.sendall(b"$g#00")
        ev = self.client._next_event(2.0)
        self.assertEqual(ev, ("nack",))
        self.assertEqual(len(self.client.request("g")), 36)

    def test_a_nack_makes_the_server_send_the_reply_again(self):
        self.client.send("qSupported")
        self.assertEqual(self.client._next_event(2.0), ("ack",))
        first = self.client.wait_packet()
        self.client.sock.sendall(b"-")
        self.assertEqual(self.client.wait_packet(), first)


@unittest.skipUnless(shutil.which("gdb-multiarch"), "gdb-multiarch is not installed")
class RealGdbSmokeTest(ServerCase):
    """GDB has no PDP-11 (docs/gdb-plan.md, section 2): it fetches the description, parses it and then complains that the architecture
    `pdp11` is unknown. This proves that the handshake of a real GDB (qSupported, qXfer, no protocol error) works against the server."""

    def test_gdb_fetches_the_whole_target_description(self):
        port = self.client.sock.getpeername()[1]
        self.client.close()                              # one client at a time
        time.sleep(0.2)
        out = subprocess.run(["gdb-multiarch", "-q", "-batch", "-ex", "set debug remote 1", "-ex", "target remote 127.0.0.1:%d" % port],
                             capture_output=True, text=True, timeout=30)
        text = out.stdout + out.stderr
        self.assertIn("qXfer:features:read:target.xml", text)
        self.assertNotIn("Reply contains invalid hex digit", text)
        self.assertNotIn("Bad checksum", text)
        self.assertIn('unknown architecture "pdp11"', text)                           # the known limit: GDB has no PDP-11
        self.client = rsp_client.RspClient.connect("127.0.0.1", port, timeout=3.0)  # for tearDown


if __name__ == "__main__":
    unittest.main()
