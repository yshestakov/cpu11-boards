#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Tests of board_rt11_test.py against a fake RT-11 console (a PTY with a thread that answers the commands like the monitor, and a SIGUSR1 handler that 'reboots')."""
import os
import signal
import sys
import tempfile
import threading
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import board_rt11_test as bt   # noqa: E402

PROMPT = '\r\n\r\n.'


class FakeRT11(threading.Thread):
    def __init__(self, xm=False, memkb=2048, corrupt=(), xmt_bad=False, nl_files=145):
        super().__init__(daemon=True)
        self.master, slave = os.openpty()
        self.slave_path = os.ttyname(slave)
        self.slave = slave
        self.xm, self.memkb, self.corrupt, self.xmt_bad, self.nl_files = xm, memkb, set(corrupt), xmt_bad, nl_files
        self.log = []
        self.copied = set()
        self.stop = False

    def banner(self):
        os.write(self.master, (('\r\nSD boot\r\nBOOT 0001 0300 5001\r\n\r\nRT-11%s  V05.03  \r\n\r\n.TYPE V5USER.TXT\r\n text...\r\n can be TYPED or PRINTED.' % ('XM' if self.xm else 'FB')) + PROMPT).encode())

    def reply(self, cmd):
        self.log.append(cmd)
        if cmd == 'SHOW CONFIG':
            return 'RT-11%s  V05.03  \r\nBooted from SD0:RT11\r\n\r\nPDP 11/23 Processor\r\n%dKB of memory\r\nMemory Management Unit' % ('XM' if self.xm else 'FB', self.memkb)
        if cmd == 'SHOW MEMORY':
            return '------- Extended Memory --------\r\n17760000  IOPAGE     4096.   HDW \r\n10000000  MEMTOP       \r\n\r\n------ Low Memory -------\r\n001000    ..BG..    17159.'
        if cmd == 'RUN SDSCAN':
            return 'SD0: SYS.DSK  LBA 00001B00  20481 blocks\r\nSD1: DISK1.DSK  LBA 00006E00  20481 blocks\r\nSDSCAN: unit table loaded'
        if cmd.startswith(('UNPROTECT', 'DELETE', 'INITIALIZE')):
            return ''
        if cmd.startswith('COPY SY:'):
            f = cmd.split()[1][3:]
            self.copied.add(f)
            return ' Files copied:\r\n%s  to %s' % (cmd.split()[1], cmd.split()[2])
        if cmd.startswith('DIFFERENCES'):
            f = cmd.split()[1][3:]
            return '?BINCOM-F-Files are different' if f in self.corrupt else '?BINCOM-I-No differences found'
        if cmd == 'COPY *.* NL:':
            return '?PIP-W-No .SYS action\r\n Files copied:\r\n' + '\r\n'.join('DK:F%d.SAV     to NL:' % i for i in range(self.nl_files))
        if cmd == 'RUN XMT':
            v = '000001' if self.xmt_bad else '000000'
            return 'XMT: SD.SYS with the buffer in a window\r\nWR3 000000\r\nRD3 %s\r\nRD1x3 000000\r\nSIZE 000000\r\nXMT END' % v
        return '?KMON-F-Invalid command'

    def run(self):
        line = b''
        while not self.stop:
            import select
            r, _, _ = select.select([self.master], [], [], 0.05)
            if not r:
                continue
            try:
                d = os.read(self.master, 256)
            except OSError:
                return
            for c in d:
                os.write(self.master, bytes([c]))               # the monitor echoes what is typed
                if c == 13:
                    cmd = line.decode()
                    line = b''
                    os.write(self.master, ('\r\n' + self.reply(cmd) + PROMPT).encode())
                else:
                    line += bytes([c])


class T(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.old = signal.getsignal(signal.SIGUSR1)

    def tearDown(self):
        signal.signal(signal.SIGUSR1, self.old)
        import shutil
        shutil.rmtree(self.d)

    def start(self, **kw):
        self.fake = FakeRT11(**kw)
        self.fake.start()
        os.symlink(self.fake.slave_path, os.path.join(self.d, 'ch0'))
        with open(os.path.join(self.d, 'pid'), 'w') as f:
            f.write(str(os.getpid()))
        signal.signal(signal.SIGUSR1, lambda *_: self.fake.banner())

    def go(self, *extra):
        argv = ['--link-dir', self.d, '--pace', '0', '--boot-timeout', '10'] + list(extra)
        return bt.main(argv)

    def test_fb_passes(self):
        self.start()
        self.assertEqual(self.go('--scratch', 'SD2:', '--resets', '2'), 0)
        self.assertIn('RUN SDSCAN', self.fake.log)
        self.assertNotIn('RUN XMT', self.fake.log)                         # not XM
        self.assertEqual([c for c in self.fake.log if c.startswith('INITIALIZE')], ['INITIALIZE/NOQUERY SD2:'])
        self.assertTrue(all('SD0:' not in c for c in self.fake.log))       # nothing is written to the system volume
        self.assertEqual(self.fake.log.count('COPY *.* NL:'), 3)           # once, and once after each reset

    def test_a_difference_fails(self):
        self.start(corrupt=['HELP.SAV'])
        self.assertEqual(self.go('--scratch', 'SD2:', '--resets', '1'), 1)

    def test_too_few_files_fails(self):
        self.start(nl_files=100)
        self.assertEqual(self.go('--scratch', 'SD2:', '--resets', '1'), 1)

    def test_xm_passes_and_checks_memory(self):
        self.start(xm=True)
        self.assertEqual(self.go('--scratch', 'SD2:', '--xm', '--resets', '2'), 0)
        self.assertEqual(self.fake.log.count('RUN XMT'), 3)
        self.assertIn('SHOW MEMORY', self.fake.log)

    def test_xm_with_64k_fails(self):
        self.start(xm=True, memkb=64)
        self.assertEqual(self.go('--scratch', 'SD2:', '--xm', '--resets', '0'), 1)

    def test_xmt_error_fails(self):
        self.start(xm=True, xmt_bad=True)
        self.assertEqual(self.go('--scratch', 'SD2:', '--xm', '--resets', '0'), 1)

    def test_scratch_is_never_the_system_volume(self):
        self.start()                                                       # a working console: only the check of the name can refuse
        for bad in ('SD0:', 'SY:', 'DK:', 'sd9:', 'SD2', 'SD2:FOO'):
            self.assertEqual(bt.main(['--link-dir', self.d, '--pace', '0', '--scratch', bad]), 2, bad)
        self.assertEqual(bt.main(['--link-dir', self.d, '--pace', '0', '--scratch', 'SD3:', '--xm']), 2)     # XMT writes SD2:
        self.assertEqual(self.fake.log, [])                                # not one command reached the board

    def test_no_console_in_the_directory(self):
        self.assertEqual(bt.main(['--link-dir', self.d, '--scratch', 'SD2:']), 2)


if __name__ == '__main__':
    unittest.main()
