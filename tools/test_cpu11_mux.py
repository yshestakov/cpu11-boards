#!/usr/bin/env python3
"""Tests of cpu11_mux.py.

  - codec unit tests
  - the bridge against a Python model of the FPGA multiplexer (PTY as the serial port)
  - cross check against the Verilog test bench: set CPU11_MUX_SIM_DIR to the directory with
    wire_from_fpga.hex, wire_to_fpga.hex, expect_*.txt written by `fusesoc run --target=sim
    yshestakov:wb:wb_uart_mux` (sim-icarus build directory)

Run:  .venv/bin/python -m unittest tools/test_cpu11_mux.py -v   (needs pyserial)
"""
import os
import select
import signal
import subprocess
import sys
import tempfile
import threading
import time
import tty
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import cpu11_mux as mux                                          # noqa: E402

ESC = mux.ESC


class CodecTest(unittest.TestCase):
    def test_roundtrip_all_bytes_all_channels(self):
        enc, dec = mux.FrameEncoder(), mux.FrameDecoder()
        data = bytes(range(256)) * 2
        order = [0, 1, 1, 2, 0, 2, 1] * 100
        got = {0: b"", 1: b"", 2: b""}
        exp = {0: b"", 1: b"", 2: b""}
        wire = b""
        for i, ch in zip(range(0, len(data), 7), order):
            wire += enc.encode(ch, data[i:i + 7])
            exp[ch] += data[i:i + 7]
        for ev in dec.feed(wire):
            if ev[0] == "data":
                got[ev[1]] += ev[2]
        self.assertEqual(got, exp)
        self.assertEqual(sum(len(v) for v in got.values()), len(data))

    def test_byte_by_byte(self):
        enc = mux.FrameEncoder()
        wire = enc.encode(2, bytes([ESC, 0xFF, 0x80, 0x41])) + enc.encode(0, b"x")
        dec = mux.FrameDecoder()
        got = b""
        for b in wire:
            for ev in dec.feed(bytes([b])):
                if ev[0] == "data" and ev[1] == 2:
                    got += ev[2]
        self.assertEqual(got, bytes([ESC, 0xFF, 0x80, 0x41]))

    def test_escape_sequences(self):
        dec = mux.FrameDecoder()
        ev = dec.feed(bytes([0x41, ESC, ESC, ESC, 0x81, 0x42, ESC, 0xFF, 0x43, ESC, 0x85, 0x44,
                             ESC, 0x42, 0x45, ESC, 0xFE, ESC, 0xFD, ESC, 0xFC]))
        self.assertEqual(ev, [("data", 0, bytes([0x41, ESC])), ("select", 1), ("data", 1, b"B"),
                              ("resync",), ("data", 0, b"CDE"), ("warm",), ("power",), ("txsync",)])

    def test_encoder(self):
        enc = mux.FrameEncoder()
        self.assertEqual(enc.encode(0, b"a"), b"a")
        self.assertEqual(enc.encode(1, b"b"), bytes([ESC, 0x81]) + b"b")
        self.assertEqual(enc.encode(1, bytes([ESC])), bytes([ESC, ESC]))
        self.assertEqual(enc.resync(), bytes([ESC, 0xFF]))
        self.assertEqual(enc.encode(0, b"c"), b"c")
        self.assertEqual(enc.command("warm"), bytes([ESC, 0xFE]))
        self.assertEqual(enc.command("power"), bytes([ESC, 0xFD]))
        with self.assertRaises(ValueError):
            enc.encode(3, b"x")


class FpgaModel(threading.Thread):
    """Python model of wb_uart_mux behind a PTY: echoes every channel, answers ESC FC."""

    def __init__(self, junk=b""):
        super().__init__(daemon=True)
        self.master, self.slave = os.openpty()
        tty.setraw(self.slave)
        self.path = os.ttyname(self.slave)
        self.dec = mux.FrameDecoder()
        self.enc = mux.FrameEncoder()
        self.events = []
        self.junk = junk
        self.running = True
        self.reply = b""
        self.echo = True                          # echo the data of every channel back
        self.on_warm = b""                        # console text after a warm reset request
        self.on_power = None                      # ... after a power reset request (default: the same as on_warm)
        self.echo_channels = (0, 1, 2)            # the channels that are echoed when echo is on
        self.release = threading.Event()          # the answer to ESC FC is held back until set

    def run(self):
        while self.running:
            if self.reply and self.release.is_set():
                os.write(self.master, self.reply)
                self.reply = b""
            r, _, _ = select.select([self.master], [], [], 0.05)
            if not r:
                continue
            try:
                data = os.read(self.master, 4096)
            except OSError:
                break
            out = b""
            for ev in self.dec.feed(data):
                self.events.append(ev)
                if ev[0] == "data" and self.echo and ev[1] in self.echo_channels:
                    out += self.enc.encode(ev[1], ev[2])           # echo
                elif ev[0] == "warm" and self.on_warm:
                    out += self.enc.encode(0, self.on_warm)       # what the loaded program prints
                elif ev[0] == "power" and (self.on_power if self.on_power is not None else self.on_warm):
                    out += self.enc.encode(0, self.on_power if self.on_power is not None else self.on_warm)
                elif ev[0] == "txsync":
                    self.reply = self.junk + self.enc.resync()   # stale bytes before the marker
                    self.junk = b""
            if out:
                os.write(self.master, out)


class BridgeTest(unittest.TestCase):
    def setUp(self):
        self.model = FpgaModel(junk=b"zz")
        self.model.start()
        self.tmp = tempfile.TemporaryDirectory()
        self.proc = subprocess.Popen(
            [sys.executable, os.path.join(HERE, "cpu11_mux.py"), "run", self.model.path,
             "--link-dir", self.tmp.name], stderr=subprocess.PIPE)
        self.fds = []
        deadline = time.time() + 5
        while not all(os.path.islink(os.path.join(self.tmp.name, "ch%d" % i)) for i in range(3)):
            self.assertLess(time.time(), deadline, "bridge did not start")
            time.sleep(0.05)
        for i in range(3):
            fd = os.open(os.path.join(self.tmp.name, "ch%d" % i), os.O_RDWR | os.O_NOCTTY)
            tty.setraw(fd)
            self.fds.append(fd)
        self.model.release.set()                       # now the FPGA answers: junk, then ESC FF
        time.sleep(0.5)                                # resync handshake

    def tearDown(self):
        self.proc.terminate()
        self.proc.wait(5)
        self.proc.stderr.close()
        for fd in self.fds:
            os.close(fd)
        self.model.running = False
        self.tmp.cleanup()

    def read_n(self, fd, n, timeout=5):
        got = b""
        deadline = time.time() + timeout
        while len(got) < n and time.time() < deadline:
            r, _, _ = select.select([fd], [], [], 0.1)
            if r:
                got += os.read(fd, 4096)
        return got

    def test_echo_and_binary(self):
        os.write(self.fds[0], b"hello")
        self.assertEqual(self.read_n(self.fds[0], 5), b"hello")     # junk "zz" was discarded
        data = bytes(range(256))
        os.write(self.fds[1], data)
        self.assertEqual(self.read_n(self.fds[1], 256), data)
        os.write(self.fds[2], bytes([ESC, ESC, 0xFF, 0x80]))
        self.assertEqual(self.read_n(self.fds[2], 4), bytes([ESC, ESC, 0xFF, 0x80]))

    def test_channels_do_not_mix(self):
        for i in range(20):
            for ch in range(3):
                os.write(self.fds[ch], bytes([0x30 + ch]) * 3)
        for ch in range(3):
            self.assertEqual(self.read_n(self.fds[ch], 60), bytes([0x30 + ch]) * 60)

    def test_reset_signals(self):
        self.proc.send_signal(signal.SIGUSR1)
        time.sleep(0.5)
        self.proc.send_signal(signal.SIGUSR2)
        time.sleep(0.5)
        kinds = [e[0] for e in self.model.events]
        self.assertIn("warm", kinds)
        self.assertLess(kinds.index("warm"), kinds.index("power"))

    def test_reset_subcommand(self):
        subprocess.check_call([sys.executable, os.path.join(HERE, "cpu11_mux.py"), "reset", self.model.path,
                               "--power"])
        time.sleep(0.5)
        self.assertEqual([e[0] for e in self.model.events if e[0] == "power"], ["power"])


class TapeTest(unittest.TestCase):
    """--lda: the paper tape reader on channel 1, one byte per request token."""
    TAPE = bytes([1, 2, 0x10, 0xFF, 0x80, 5, 6])

    EXTRA_ARGS = []

    def setUp(self):
        self.model = FpgaModel()
        self.model.echo = False
        self.model.release.set()
        self.model.start()
        self.tmp = tempfile.TemporaryDirectory()
        self.tapefile = os.path.join(self.tmp.name, "t.lda")
        with open(self.tapefile, "wb") as f:
            f.write(self.TAPE)
        self.proc = subprocess.Popen([sys.executable, os.path.join(HERE, "cpu11_mux.py"), "run", self.model.path,
                                      "--link-dir", os.path.join(self.tmp.name, "l"), "--lda", self.tapefile] + self.EXTRA_ARGS,
                                     stderr=subprocess.PIPE)
        deadline = time.time() + 5
        while not os.path.islink(os.path.join(self.tmp.name, "l", "ch2")):
            self.assertLess(time.time(), deadline, "bridge did not start")
            time.sleep(0.05)
        time.sleep(0.5)                                    # the resync handshake

    def tearDown(self):
        self.proc.terminate()
        self.proc.wait(5)
        self.proc.stderr.close()
        self.model.running = False
        self.tmp.cleanup()

    def request(self, n=1):
        os.write(self.model.master, self.model.enc.encode(1, b"\x01" * n))

    def received(self):
        return b"".join(e[2] for e in self.model.events if e[0] == "data" and e[1] == 1)

    def wait_bytes(self, n, t=3):
        end = time.time() + t
        while len(self.received()) < n and time.time() < end:
            time.sleep(0.02)
        time.sleep(0.2)
        return self.received()

    def test_one_byte_per_request(self):
        for i in range(3):
            self.request()
            self.assertEqual(self.wait_bytes(i + 1), self.TAPE[:i + 1])

    def test_several_requests_at_once_and_escape_bytes(self):
        self.request(5)
        self.assertEqual(self.wait_bytes(5), self.TAPE[:5])    # includes 0x10 (ESC) and 0xFF, 0x80

    def test_end_of_tape_and_rewind(self):
        self.request(len(self.TAPE))
        self.assertEqual(self.wait_bytes(len(self.TAPE)), self.TAPE)
        self.request(3)                                          # no tape left
        self.assertEqual(self.wait_bytes(len(self.TAPE) + 1, t=1), self.TAPE)
        self.proc.send_signal(signal.SIGHUP)                     # reload and rewind
        time.sleep(0.5)
        self.request(2)
        self.assertEqual(self.wait_bytes(len(self.TAPE) + 2), self.TAPE + self.TAPE[:2])

    def test_reload_picks_up_a_new_file(self):
        self.request(2)
        self.wait_bytes(2)
        with open(self.tapefile, "wb") as f:
            f.write(b"NEW")
        self.proc.send_signal(signal.SIGHUP)
        time.sleep(0.5)
        self.request(3)
        self.assertEqual(self.wait_bytes(5), self.TAPE[:2] + b"NEW")

    def test_tokens_do_not_reach_the_channel_pty(self):
        fd = os.open(os.path.join(self.tmp.name, "l", "ch1"), os.O_RDWR | os.O_NOCTTY)
        tty.setraw(fd)
        self.request(2)
        self.wait_bytes(2)
        r, _, _ = select.select([fd], [], [], 0.3)
        os.close(fd)
        self.assertFalse(r)


class ReadAheadTapeTest(TapeTest):
    """--lda-blank and the REWIND token (0x02) of a reader with a read-ahead FIFO: every token has one answer, in order; a rewind
    token starts the tape again; after the end of the tape the answers are zeros."""
    EXTRA_ARGS = ["--lda-blank"]

    def tokens(self, data):
        os.write(self.model.master, self.model.enc.encode(1, bytes(data)))

    def test_end_of_tape_and_rewind(self):                     # replaces the test of the plain tape: nothing stays unanswered
        self.request(len(self.TAPE) + 3)
        self.assertEqual(self.wait_bytes(len(self.TAPE) + 3), self.TAPE + b"\x00" * 3)

    def test_rewind_token(self):
        self.request(3)
        self.assertEqual(self.wait_bytes(3), self.TAPE[:3])
        self.tokens([2])                                         # no answer to the rewind itself
        self.request(2)
        self.assertEqual(self.wait_bytes(5), self.TAPE[:3] + self.TAPE[:2])

    def test_rewind_inside_a_burst_comes_after_the_answers_before_it(self):
        self.tokens([1, 1, 2, 1, 1, 1])
        self.assertEqual(self.wait_bytes(5), self.TAPE[:2] + self.TAPE[:3])

    def test_the_tokens_owed_at_the_end_are_answered_before_the_rewind(self):
        self.request(len(self.TAPE) + 4)                         # four tokens past the end: answered with zeros, not left owed
        self.wait_bytes(len(self.TAPE) + 4)
        self.tokens([2, 1, 1])
        self.assertEqual(self.wait_bytes(len(self.TAPE) + 6), self.TAPE + b"\x00" * 4 + self.TAPE[:2])


class RepeatTapeTest(TapeTest):
    """--lda-repeat: after the last byte the next request starts the tape again (the CPU was reset and loads again)."""
    EXTRA_ARGS = ["--lda-repeat"]

    def test_end_of_tape_and_rewind(self):                     # replaces the test of the plain tape
        self.request(len(self.TAPE))
        self.assertEqual(self.wait_bytes(len(self.TAPE)), self.TAPE)
        self.request(3)                                          # a new load: from the start
        self.assertEqual(self.wait_bytes(len(self.TAPE) + 3), self.TAPE + self.TAPE[:3])

    def test_a_burst_over_the_end_wraps(self):
        self.request(len(self.TAPE) + 2)
        self.assertEqual(self.wait_bytes(len(self.TAPE) + 2), self.TAPE + self.TAPE[:2])



class BoardBootScriptTest(unittest.TestCase):
    """tools/board_boot_test.py against a model that prints the loaded program's text after a reset."""

    def run_script(self, text, extra=()):
        model = FpgaModel()
        model.echo = False
        model.on_warm = text
        model.release.set()
        model.start()
        tmp = tempfile.TemporaryDirectory()
        tape = os.path.join(tmp.name, "t.tape")
        with open(tape, "wb") as f:
            f.write(b"\xe9\xe9")
        pidfile = os.path.join(tmp.name, "mux.pid")
        bridge = subprocess.Popen([sys.executable, os.path.join(HERE, "cpu11_mux.py"), "run", model.path,
                                   "--link-dir", os.path.join(tmp.name, "l"), "--pidfile", pidfile, "--lda", tape],
                                  stderr=subprocess.PIPE)
        try:
            deadline = time.time() + 5
            while not os.path.islink(os.path.join(tmp.name, "l", "ch2")):
                self.assertLess(time.time(), deadline, "bridge did not start")
                time.sleep(0.05)
            time.sleep(0.5)
            r = subprocess.run([sys.executable, os.path.join(HERE, "board_boot_test.py"), "--pidfile", pidfile,
                                "--link-dir", os.path.join(tmp.name, "l")] + list(extra),
                               capture_output=True, text=True)
            return r
        finally:
            bridge.terminate()
            bridge.wait(5)
            bridge.stderr.close()
            model.running = False
            tmp.cleanup()

    def test_pass(self):
        r = self.run_script(b"LOADED\r\n@")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("OK", r.stdout)

    def test_fail_when_nothing_is_printed(self):
        r = self.run_script(b"", ["--timeout", "1.5"])
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("FAIL", r.stdout)

    def test_fail_on_other_text(self):
        r = self.run_script(b"HELLO", ["--timeout", "1.5"])
        self.assertEqual(r.returncode, 1)


class T11LinkScriptTest(unittest.TestCase):
    """tools/board_link_test.py --program t11 against a model of the board running the t11 test program."""
    BANNER = b"\r\n\r\nInterrupt test...\n\r\r\n\r\nT-11 started, echo test...@\n\r"

    def run_script(self, banner, echo_channels, extra=()):
        model = FpgaModel()
        model.on_warm = banner
        model.echo_channels = echo_channels
        model.release.set()
        model.start()
        tmp = tempfile.TemporaryDirectory()
        pidfile = os.path.join(tmp.name, "mux.pid")
        bridge = subprocess.Popen([sys.executable, os.path.join(HERE, "cpu11_mux.py"), "run", model.path,
                                   "--link-dir", os.path.join(tmp.name, "l"), "--pidfile", pidfile],
                                  stderr=subprocess.PIPE)
        try:
            deadline = time.time() + 5
            while not os.path.islink(os.path.join(tmp.name, "l", "ch2")):
                self.assertLess(time.time(), deadline, "bridge did not start")
                time.sleep(0.05)
            time.sleep(0.5)
            return subprocess.run([sys.executable, os.path.join(HERE, "board_link_test.py"), "--program", "t11",
                                   "--pidfile", pidfile, "--link-dir", os.path.join(tmp.name, "l")] + list(extra),
                                  capture_output=True, text=True)
        finally:
            bridge.terminate()
            bridge.wait(5)
            bridge.stderr.close()
            model.running = False
            tmp.cleanup()

    def test_pass(self):
        r = self.run_script(self.BANNER, (0, 2))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("RESULT: all checks passed", r.stdout)

    def test_fail_without_the_banner(self):
        r = self.run_script(b"", (0, 2), ["--attempts", "2"])
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn("FAIL", r.stdout)

    def test_fail_when_the_console_does_not_echo(self):
        r = self.run_script(self.BANNER, (2,))
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn("echoes all 256", r.stdout)

    def test_fail_when_channel_1_answers(self):
        r = self.run_script(self.BANNER, (0, 1, 2))
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn("ch1 sends nothing back", r.stdout)


class PidfileTest(unittest.TestCase):
    def setUp(self):
        self.model = FpgaModel()
        self.model.release.set()
        self.model.start()
        self.tmp = tempfile.TemporaryDirectory()
        self.pidfile = os.path.join(self.tmp.name, "mux.pid")
        self.procs = []

    def tearDown(self):
        for p in self.procs:
            if p.poll() is None:
                p.terminate()
                p.wait(5)
            if p.stderr:
                p.stderr.close()
        self.model.running = False
        self.tmp.cleanup()

    def start(self, *extra):
        p = subprocess.Popen([sys.executable, os.path.join(HERE, "cpu11_mux.py"), "run", self.model.path,
                              "--link-dir", os.path.join(self.tmp.name, "l%d" % len(self.procs))] + list(extra),
                             stderr=subprocess.PIPE)
        self.procs.append(p)
        return p

    def wait_for(self, cond, what, t=5):
        end = time.time() + t
        while not cond():
            self.assertLess(time.time(), end, what)
            time.sleep(0.05)

    def read_pid(self):
        with open(self.pidfile) as f:
            return int(f.read().strip())

    def test_no_pidfile_by_default(self):
        p = self.start()
        self.wait_for(lambda: os.path.islink(os.path.join(self.tmp.name, "l0", "ch2")), "start")
        self.assertEqual(os.listdir(self.tmp.name), ["l0"])
        p.terminate()
        p.wait(5)

    def test_written_and_removed(self):
        p = self.start("--pidfile", self.pidfile)
        self.wait_for(lambda: os.path.exists(self.pidfile), "pid file")
        self.assertEqual(self.read_pid(), p.pid)
        p.terminate()                                   # SIGTERM
        p.wait(5)
        self.assertFalse(os.path.exists(self.pidfile))

    def test_second_instance_refused(self):
        p = self.start("--pidfile", self.pidfile)
        self.wait_for(lambda: os.path.exists(self.pidfile), "pid file")
        q = self.start("--pidfile", self.pidfile)
        self.assertNotEqual(q.wait(5), 0)
        self.assertIn(b"already running", q.stderr.read())
        self.assertEqual(self.read_pid(), p.pid)         # the first one still owns it
        self.assertIsNone(p.poll())

    def test_stale_file_is_replaced(self):
        dead = subprocess.Popen([sys.executable, "-c", "pass"])
        dead.wait()
        with open(self.pidfile, "w") as f:
            f.write("%d\n" % dead.pid)
        p = self.start("--pidfile", self.pidfile)
        self.wait_for(lambda: os.path.exists(self.pidfile) and self.read_pid() == p.pid, "takeover")

    def test_signals_through_the_pid_file(self):
        self.start("--pidfile", self.pidfile)
        self.wait_for(lambda: os.path.exists(self.pidfile), "pid file")
        time.sleep(0.5)
        os.kill(self.read_pid(), signal.SIGUSR1)
        self.wait_for(lambda: "warm" in [e[0] for e in self.model.events], "warm request")

    def test_reset_subcommand_writes_no_pidfile(self):
        subprocess.check_call([sys.executable, os.path.join(HERE, "cpu11_mux.py"), "reset", self.model.path])
        self.assertFalse(os.path.exists(self.pidfile))


@unittest.skipUnless(os.environ.get("CPU11_MUX_SIM_DIR"), "set CPU11_MUX_SIM_DIR to the sim-icarus directory")
class VerilogCrossCheck(unittest.TestCase):
    """Decode the wire dumps of the Verilog stress test with the Python decoder."""

    def load(self, name):
        with open(os.path.join(os.environ["CPU11_MUX_SIM_DIR"], name)) as f:
            return f.read().split("\n")

    def expected(self, name):
        exp = {0: b"", 1: b"", 2: b""}
        for line in self.load(name):
            if line.strip():
                ch, b = line.split()
                exp[int(ch)] += bytes([int(b, 16)])
        return exp

    def decode(self, name):
        wire = bytes(int(x, 16) for x in self.load(name) if x.strip())
        got = {0: b"", 1: b"", 2: b""}
        for ev in mux.FrameDecoder().feed(wire):
            if ev[0] == "data":
                got[ev[1]] += ev[2]
        return got, len(wire)

    def test_fpga_to_host(self):
        got, n = self.decode("wire_from_fpga.hex")
        self.assertGreater(n, 180)
        self.assertEqual(got, self.expected("expect_from_channels.txt"))

    def test_host_to_fpga(self):
        got, n = self.decode("wire_to_fpga.hex")
        self.assertGreater(n, 240)
        self.assertEqual(got, self.expected("expect_to_channels.txt"))


if __name__ == "__main__":
    unittest.main()
