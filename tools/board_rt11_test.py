#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""board_rt11_test - the RT-11 test suite of the SD card handler on a running board (RT-11FB, SJ or XM booted from the card).

    board_rt11_test.py --link-dir DIR --scratch SD2: [--xm] [--resets 6]

DIR is the link directory of a running `cpu11_mux.py run ... --link-dir DIR --pidfile DIR/pid` (DIR/ch0 is the console, DIR/pid is used for the warm reset
requests: SIGUSR1). The suite, in this order:

  1. the monitor, the CPU and the memory (SHOW CONFIG; with --xm the memory must be 2 MB or more and SHOW MEMORY is printed)
  2. RUN SDSCAN: the unit table from RT11SDIO.INI is loaded ("unit table loaded")
  3. the scratch unit: UNPROTECT, DELETE of everything on it, INITIALIZE; then COPY of --files to it and DIFFERENCES/BINARY against the original
  4. COPY *.* NL: (reads the whole system volume; the time and the number of files are printed; --nl-files is the least number of files that must be copied)
  5. with --xm: RUN XMT, four result lines WR3, RD3, RD1x3, SIZE that must be 000000 (it writes the blocks 100 .. 102 of SD2:, so the scratch unit must be SD2:)
  6. --resets times: a warm reset (SIGUSR1; the boot tape runs again), the boot banner, then SDSCAN, XMT (--xm), COPY *.* NL: and DIFFERENCES/BINARY of the first file again

It WRITES to the scratch unit only (INITIALIZE wipes it): --scratch is required and must be one of SD1: .. SD7: (never SD0:, SY: or another device). The unit must be a
scratch volume (DISK2.DSK on the test cards). Exit status 0 when every check passed, 1 when one failed, 2 on a usage error. Tests: tools/test_board_rt11_test.py.
"""
import argparse
import os
import re
import select
import signal
import sys
import termios
import time

PROMPT = re.compile(rb'\n\.\s*$')            # the keyboard monitor prompt at the beginning of a line
DEFAULT_FILES = ['SYSMAC.SML', 'KMON.MAC', 'HELP.SAV', 'RMONFB.MAC']


class Console:
    """The console of the board: DIR/ch0 of cpu11_mux.py (a PTY), raw, one character at a time with a pause (the UART of the boards loses bursts)."""

    def __init__(self, path, pace=0.03):
        self.fd = os.open(path, os.O_RDWR | os.O_NOCTTY)
        a = termios.tcgetattr(self.fd)
        a[0] = a[1] = a[3] = 0
        a[2] |= termios.CLOCAL | termios.CREAD
        termios.tcsetattr(self.fd, termios.TCSANOW, a)
        self.pace = pace

    def send(self, text):
        for c in text.encode():
            os.write(self.fd, bytes([c]))
            time.sleep(self.pace)

    def read_until(self, done, timeout):
        """Reads until done(output) or the timeout; (text, seconds, finished)."""
        t0 = time.time()
        out = b''
        while time.time() - t0 < timeout:
            r, _, _ = select.select([self.fd], [], [], 0.2)
            if r:
                try:
                    out += os.read(self.fd, 4096)
                except OSError:
                    break
            if done(out):
                return out.decode('latin1'), time.time() - t0, True
        return out.decode('latin1'), time.time() - t0, False

    def run(self, cmd, end=None, timeout=90):
        """Types a command; returns when the monitor prompt is back (and `end`, if given, is in the output): (text, seconds, finished)."""
        self.send(cmd + '\r')
        e = end.encode() if end else b''
        return self.read_until(lambda o: e in o and PROMPT.search(o) is not None, timeout)

    def drain(self, seconds=1.0):
        return self.read_until(lambda o: False, seconds)[0]


class Suite:
    def __init__(self, con, args, pid):
        self.con, self.a, self.pid = con, args, pid
        self.failed = 0

    def check(self, name, ok, detail=''):
        print('%-46s %s%s' % (name, 'ok' if ok else 'FAILED', ('  ' + detail) if detail else ''), flush=True)
        if not ok:
            self.failed += 1
        return ok

    def sdscan(self, label):
        o, _, fin = self.con.run('RUN SDSCAN', None, 40)
        units = re.findall(r'^SD\d: .*$', o, re.M)
        self.check('%sSDSCAN' % label, fin and 'unit table loaded' in o, '; '.join(u.strip() for u in units[:4]))

    def nl(self, label):
        o, t, fin = self.con.run('COPY *.* NL:', None, 120)
        n = o.count(' to NL:')
        self.check('%sCOPY *.* NL:' % label, fin and n >= self.a.nl_files and '?' not in o.replace('?PIP-W', ''), '%d files, %.2f s' % (n, t))

    def diff(self, label, f):
        s = self.a.scratch
        o1, _, f1 = self.con.run('COPY SY:%s %s' % (f, s), None, 120)
        o2, _, f2 = self.con.run('DIFFERENCES/BINARY SY:%s %s%s' % (f, s, f), None, 120)
        self.check('%sCOPY + DIFFERENCES %s' % (label, f), f1 and f2 and 'Files copied' in o1 and 'No differences found' in o2,
                   '' if 'No differences found' in o2 else (o1 + o2).strip()[-80:].replace('\r', ''))

    def xmt(self, label):
        o, _, fin = self.con.run('RUN XMT', None, 60)
        res = re.findall(r'^(WR3|RD3|RD1x3|SIZE) (\d{6})', o, re.M)
        self.check('%sXMT' % label, fin and len(res) == 4 and all(v == '000000' for _, v in res), ' '.join('%s=%s' % r for r in res) or o.strip()[-60:])

    def config(self):
        o, _, fin = self.con.run('SHOW CONFIG', None, 20)
        mon = re.search(r'RT-11(FB|SJ|XM)', o)
        mem = re.search(r'(\d+)KB of memory', o)
        cpu = re.search(r'PDP [\w/-]+ Processor', o)
        kb = int(mem.group(1)) if mem else 0
        ok = fin and mon is not None and (not self.a.xm or (mon.group(1) == 'XM' and kb >= 2048))
        self.check('monitor, CPU, memory', ok, '%s, %s, %d KB' % (mon.group(0) if mon else '?', cpu.group(0) if cpu else '?', kb))
        if self.a.xm:
            o, _, _ = self.con.run('SHOW MEMORY', None, 20)
            m = re.search(r'^(\d+)\s+MEMTOP', o, re.M)
            self.check('SHOW MEMORY: MEMTOP', m is not None and int(m.group(1), 8) >= 0o10000000, ('MEMTOP %s' % m.group(1)) if m else 'not found')

    def scratch_unit(self):
        s = self.a.scratch
        self.con.run('UNPROTECT %s*.*' % s, None, 15)
        self.con.run('DELETE/NOQUERY %s*.*' % s, None, 15)
        o, _, fin = self.con.run('INITIALIZE/NOQUERY %s' % s, None, 30)
        self.check('INITIALIZE %s' % s, fin and '?' not in o)

    def reset(self, k):
        os.kill(self.pid, signal.SIGUSR1)
        o, t, fin = self.con.read_until(lambda o: self.a.banner_end.encode() in o and PROMPT.search(o) is not None, self.a.boot_timeout)
        mon = re.search(r'RT-11(FB|SJ|XM)\s+V[\d.]+', o)
        return self.check('reset %d: boot' % k, fin and mon is not None, '%s, %.0f s' % (mon.group(0).split()[0] if mon else 'no banner', t))


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('--link-dir', required=True, help='the link directory of cpu11_mux.py (DIR/ch0, DIR/pid)')
    p.add_argument('--scratch', required=True, help='the scratch unit that is wiped and written: SD1: .. SD7: (never SD0:)')
    p.add_argument('--xm', action='store_true', help='RT-11XM: the memory must be 2 MB or more, run XMT (scratch must be SD2:)')
    p.add_argument('--resets', type=int, default=6, help='the number of warm resets with the suite repeated (default 6)')
    p.add_argument('--files', nargs='+', default=DEFAULT_FILES, help='files of SY: copied to the scratch unit and compared (default %s)' % ' '.join(DEFAULT_FILES))
    p.add_argument('--nl-files', type=int, default=140, help='the least number of files COPY *.* NL: must report (default 140, the distribution disk)')
    p.add_argument('--banner-end', default='PRINTED.', help='the end of the boot text: the last words of V5USER.TXT (default PRINTED.)')
    p.add_argument('--boot-timeout', type=int, default=90)
    p.add_argument('--pace', type=float, default=0.03, help='the pause between the characters sent to the console, s')
    a = p.parse_args(argv)
    if not re.fullmatch(r'SD[1-7]:', a.scratch.upper()):
        print('board_rt11_test: --scratch must be SD1: .. SD7: (SD0: is the system volume), not %r' % a.scratch, file=sys.stderr)
        return 2
    a.scratch = a.scratch.upper()
    if a.xm and a.scratch != 'SD2:':
        print('board_rt11_test: XMT writes SD2:, so with --xm the scratch unit must be SD2:', file=sys.stderr)
        return 2
    ch0 = os.path.join(a.link_dir, 'ch0')
    pidfile = os.path.join(a.link_dir, 'pid')
    if not os.path.exists(ch0) or not os.path.exists(pidfile):
        print('board_rt11_test: %s or %s is missing: start cpu11_mux.py run ... --link-dir %s --pidfile %s' % (ch0, pidfile, a.link_dir, pidfile), file=sys.stderr)
        return 2
    with open(pidfile) as f:
        pid = int(f.read())
    con = Console(ch0, a.pace)
    s = Suite(con, a, pid)
    con.drain(0.5)
    s.config()
    s.sdscan('')
    s.scratch_unit()
    for f in a.files:
        s.diff('', f)
    s.nl('')
    if a.xm:
        s.xmt('')
    for k in range(a.resets):
        if not s.reset(k):
            continue
        s.sdscan('reset %d: ' % k)
        if a.xm:
            s.xmt('reset %d: ' % k)
        s.nl('reset %d: ' % k)
        s.diff('reset %d: ' % k, a.files[0])
    print('%s: %d check(s) failed' % ('FAILED' if s.failed else 'all ok', s.failed))
    return 1 if s.failed else 0


if __name__ == '__main__':
    sys.exit(main())
