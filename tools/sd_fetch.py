#!/usr/bin/env python3
"""sd_fetch.py OUT.jpg - runs lib/soc/tst/sdget.lda on a board (the bridge cpu11_mux.py run ... --lda sdget.lda is running, console = DIR/ch0) and receives the file.

It presses the virtual key SW0 (the line clock of the CPU), requests a warm reset (SIGUSR1 to the bridge, --pidfile), prints the text of the speed test, then reads the "DATA <size>"
record: <size> raw bytes and the trailer "END <sum> <ticks>", saves the bytes, compares the sum and the length with what the program sent and reports the time of the transfer
(measured here, with the clock of the host) and the ticks of the CPU (20 ms each)."""
import os, re, select, signal, subprocess, sys, time, tty

def main():
    out = sys.argv[1]
    link = os.environ.get('LINK_DIR', '/tmp/cpu11')
    pid = int(open(os.environ.get('PIDFILE', '/tmp/cpu11.pid')).read())
    here = os.path.dirname(os.path.abspath(__file__))
    fd = os.open(link + '/ch0', os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    tty.setraw(fd)
    try:
        while select.select([fd], [], [], 0.2)[0]:
            os.read(fd, 65536)
    except OSError:
        pass
    subprocess.run([sys.executable, here + '/cpu11_panel.py', '--link-dir', link, 'hold', '0'], check=False,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)     # SW0: the line clock
    t_reset = time.time()
    os.kill(pid, signal.SIGUSR1)
    buf = b''
    def more(timeout):
        nonlocal buf
        if select.select([fd], [], [], timeout)[0]:
            d = os.read(fd, 65536)
            buf += d
            return len(d)
        return 0
    # the text up to the DATA record
    m = None
    while time.time() - t_reset < 300:
        more(0.5)
        m = re.search(rb'DATA (\d+)\r\n', buf)
        if m:
            break
    if not m:
        print(buf.decode('latin1').replace('\r', ''))
        sys.exit('no DATA record')
    t_data = time.time()                 # the header arrives when the transfer starts
    print(buf[:m.start()].decode('latin1').replace('\r', ''))
    size = int(m.group(1))
    start = m.end()
    last = time.time()
    while len(buf) < start + size and time.time() - last < 20:
        if more(0.5):
            last = time.time()
    t_end = time.time()
    data = buf[start:start + size]
    # the trailer
    while not re.search(rb'END ([0-9A-F]{4}) ([0-9A-F]{4}) *\r\n', buf[start + size:]) and time.time() - last < 20:
        if more(0.5):
            last = time.time()
    tr = re.search(rb'END ([0-9A-F]{4}) ([0-9A-F]{4}) *\r\n', buf[start + size:])
    open(out, 'wb').write(data)
    dt = t_end - t_data
    print("received %d of %d bytes in %.1f s (%.1f KB/s, host clock)" % (len(data), size, dt, len(data) / dt / 1024 if dt else 0))
    s = sum(data) & 0xffff
    if tr:
        dsum, dticks = int(tr.group(1), 16), int(tr.group(2), 16)
        print("sum of the bytes: host %04X, program %04X: %s" % (s, dsum, "same" if s == dsum else "DIFFERENT"))
        print("ticks of the CPU for the transfer: %d = %.2f s" % (dticks, dticks * 0.02))
    else:
        print("no END record; sum of the bytes here: %04X" % s)
    print("saved", out)

main()
