#!/usr/bin/env python3
"""cpu11_mux - host side of wb_uart_mux (lib/wb_uart_mux).

Carries several byte-stream channels over one serial link to the FPGA. Every
channel appears on the host as a pseudo terminal (PTY), for example the
console of the emulated PDP-11 (channel 0), the reader (channel 1) and the
supervisor console (channel 2).

Frame format, both directions (ESC is 0x10, DLE, by default):
    byte             any byte except ESC: data of the current channel
    ESC ESC          a data byte equal to ESC
    ESC 0x80+n       select channel n
    ESC 0xFF         resync, current channel becomes 0
    ESC 0xFE         (host -> FPGA) warm reset request
    ESC 0xFD         (host -> FPGA) power reset request
    ESC 0xFC         (host -> FPGA) the FPGA sends ESC 0xFF and continues with channel 0

Usage:
    cpu11_mux.py run   /dev/ttyUSB1 [--baud 921600] [--link-dir DIR] [--reset warm|power] [--pidfile FILE]
                                    [--lda FILE]
    cpu11_mux.py reset /dev/ttyUSB1 [--power]

While `run` is active: SIGUSR1 sends a warm reset request, SIGUSR2 a power reset
request, SIGINT/SIGTERM stop it. The PTY names are printed, with --link-dir they
are also available as DIR/ch0, DIR/ch1, ...

Paper tape reader (channel 1 of a board with wb_soc READER = 1, the PC11 reader at 177550):
with --lda FILE (the name comes from the .lda absolute loader files, but any file works, also a
bootstrap-format tape from tools/boot_loader.py) the script serves the reader: for every request
token the FPGA sends on channel 1 it answers with the next byte of the file, in step with what the
PDP-11 asks for, so nothing is ever lost. At the end of the file it stops answering (the reader stays
busy, like a reader without tape). SIGHUP reloads FILE and rewinds. Without --lda channel 1 is an
ordinary PTY.

With --pidfile FILE the process id is written to FILE (nothing is written without the
option). A second instance with the same FILE refuses to start while the first one is alive,
a file of a dead process is replaced. The file is removed when the script stops (not after
SIGKILL, the next start handles that).
"""
import argparse
import collections
import os
import selectors
import signal
import sys
import time
import tty

ESC = 0x10
CMD_SELECT = 0x80
CMD_TXSYNC = 0xFC
CMD_POWER = 0xFD
CMD_WARM = 0xFE
CMD_RESYNC = 0xFF

COMMANDS = {"warm": CMD_WARM, "power": CMD_POWER, "txsync": CMD_TXSYNC}
DEFAULT_NAMES = ("console", "reader", "supervisor", "panel", "debug")


class FrameDecoder:
    """Bytes of the serial link -> events.

    Events: ("data", ch, bytes), ("resync",), ("select", ch), ("warm",),
    ("power",), ("txsync",). Unknown commands and selections of channels that do
    not exist are ignored, as in the hardware.
    """

    def __init__(self, n_ch=3, esc=ESC):
        self.n_ch = n_ch
        self.esc = esc
        self.cur = 0
        self.pending = False

    def feed(self, data):
        events = []
        run = bytearray()

        def flush():
            if run:
                events.append(("data", self.cur, bytes(run)))
                run.clear()

        for b in data:
            if self.pending:
                self.pending = False
                if b == self.esc:
                    run.append(b)
                elif b == CMD_RESYNC:
                    flush()
                    self.cur = 0
                    events.append(("resync",))
                elif b in (CMD_WARM, CMD_POWER, CMD_TXSYNC):
                    flush()
                    events.append(({CMD_WARM: "warm", CMD_POWER: "power", CMD_TXSYNC: "txsync"}[b],))
                elif b & 0x80 and (b & 0x7F) < self.n_ch:
                    flush()
                    self.cur = b & 0x7F
                    events.append(("select", self.cur))
            elif b == self.esc:
                self.pending = True
            else:
                run.append(b)
        flush()
        return events


class FrameEncoder:
    """Channel data and commands -> bytes for the serial link."""

    def __init__(self, n_ch=3, esc=ESC):
        self.n_ch = n_ch
        self.esc = esc
        self.cur = 0

    def encode(self, ch, data):
        if not 0 <= ch < self.n_ch:
            raise ValueError("no such channel: %r" % (ch,))
        out = bytearray()
        if ch != self.cur:
            out += bytes((self.esc, CMD_SELECT | ch))
            self.cur = ch
        for b in data:
            if b == self.esc:
                out.append(b)
            out.append(b)
        return bytes(out)

    def resync(self):
        """ESC 0xFF: the receiver continues with channel 0."""
        self.cur = 0
        return bytes((self.esc, CMD_RESYNC))

    def command(self, name):
        return bytes((self.esc, COMMANDS[name]))


def log(msg):
    print("cpu11_mux: " + msg, file=sys.stderr, flush=True)


class ReaderTape:
    """The tape of the PC11 reader: one byte per request token of the FPGA."""

    def __init__(self, path, repeat=False, blank=False):
        self.path = path
        self.repeat = repeat                 # a request after the last byte starts the tape again (a new load: the CPU was reset)
        self.blank = blank                   # a request after the last byte is answered with a zero (blank tape): every token has an answer (read-ahead FIFO)
        self.data = b""
        self.pos = 0
        self.reload()

    def reload(self):
        with open(self.path, "rb") as f:
            self.data = f.read()
        self.pos = 0

    def take(self, n):
        """The next n bytes of the tape (fewer at the end; with repeat the tape starts again after its last byte)."""
        out = b""
        while n > 0:
            if self.pos >= len(self.data):
                if self.blank and not self.repeat:
                    out += b"\x00" * n
                    break
                if not self.repeat or not self.data:
                    break
                self.pos = 0
            chunk = self.data[self.pos:self.pos + n]
            self.pos += len(chunk)
            n -= len(chunk)
            out += chunk
        return out

    @property
    def finished(self):
        return self.pos >= len(self.data)


class Bridge:
    """Serial link <-> one PTY per channel."""

    READER_CHANNEL = 1

    MAX_BACKLOG = 1 << 16

    def __init__(self, ser, n_ch=3, names=DEFAULT_NAMES, link_dir=None, esc=ESC):
        self.ser = ser
        self.n_ch = n_ch
        self.names = [names[i] if i < len(names) else "ch%d" % i for i in range(n_ch)]
        self.decoder = FrameDecoder(n_ch, esc)
        self.encoder = FrameEncoder(n_ch, esc)
        self.synced = False
        self.discarded = 0
        self.dropped = [0] * n_ch
        self.backlog = [collections.deque() for _ in range(n_ch)]
        self.stop = False
        self.tape = None
        self.requests = []
        self.masters = []
        self.slaves = []
        self.links = []
        for ch in range(n_ch):
            master, slave = os.openpty()
            tty.setraw(slave)
            os.set_blocking(master, False)
            self.masters.append(master)
            self.slaves.append(slave)         # kept open: the master never sees a hangup
            path = os.ttyname(slave)
            log("channel %d (%s): %s" % (ch, self.names[ch], path))
            if link_dir:
                os.makedirs(link_dir, exist_ok=True)
                link = os.path.join(link_dir, "ch%d" % ch)
                if os.path.islink(link) or os.path.exists(link):
                    os.unlink(link)
                os.symlink(path, link)
                self.links.append(link)

    # -- host -> FPGA -------------------------------------------------------
    def send_command(self, name):
        log("sending %s request" % name)
        self.ser.write(self.encoder.command(name))

    def start(self, reset=None):
        """Resync both directions: our decoder in the FPGA, and ask for its ESC 0xFF."""
        self.ser.write(self.encoder.resync() + self.encoder.command("txsync"))
        if reset:
            self.send_command(reset)

    # -- one step of the loop -------------------------------------------------
    def from_serial(self):
        data = self.ser.read(4096)
        for ev in self.decoder.feed(data):
            if ev[0] == "resync":
                if not self.synced:
                    log("link synchronised")
                else:
                    log("resync marker from the FPGA (restart?)")
                self.synced = True
            elif ev[0] == "data":
                if not self.synced:
                    self.discarded += len(ev[2])
                elif self.tape is not None and ev[1] == self.READER_CHANNEL:
                    self.serve_tape_tokens(ev[2])               # every byte on this channel is a request token (or a rewind)
                else:
                    self.backlog[ev[1]].extend(ev[2])
        self.flush_ptys()

    def set_tape(self, path, repeat=False, blank=False):
        self.tape = ReaderTape(path, repeat, blank)
        log("reader: tape %s, %d bytes" % (path, len(self.tape.data)))

    def rewind_tape(self):
        if self.tape is not None:
            self.tape.reload()
            log("reader: tape reloaded, %d bytes, rewound" % len(self.tape.data))

    REQ_TOKEN, REWIND_TOKEN = 0x01, 0x02

    def serve_tape_tokens(self, tokens):
        """The bytes of channel 1 are tokens: REWIND_TOKEN (a reader with read-ahead after a reset) rewinds the tape, every other byte asks for
        one byte of it. The tokens are served in order, so the answers to the tokens before a REWIND come first (the reader drops them)."""
        n = 0
        for t in tokens:
            if t == self.REWIND_TOKEN:
                self.serve_tape(n)
                n = 0
                self.tape.reload()                  # also picks up a changed file
                log("reader: rewind requested by the FPGA")
            else:
                n += 1
        self.serve_tape(n)

    def serve_tape(self, n_requests):
        if n_requests <= 0:
            return
        was_finished = self.tape.finished
        chunk = self.tape.take(n_requests)
        if chunk:
            self.ser.write(self.encoder.encode(self.READER_CHANNEL, chunk))
        if self.tape.finished and not was_finished:
            log("reader: end of the tape (%d bytes sent), no more answers" % len(self.tape.data))

    def flush_ptys(self):
        for ch in range(self.n_ch):
            q = self.backlog[ch]
            while q:
                chunk = bytes(q)
                try:
                    n = os.write(self.masters[ch], chunk)
                except BlockingIOError:
                    break
                except OSError:
                    n = len(chunk)                 # nobody can take it
                for _ in range(n):
                    q.popleft()
            if len(q) > self.MAX_BACKLOG:
                self.dropped[ch] += len(q)
                log("channel %d: reader is too slow, %d bytes dropped" % (ch, len(q)))
                q.clear()

    def from_pty(self, ch):
        try:
            data = os.read(self.masters[ch], 4096)
        except (BlockingIOError, OSError):
            return
        if data:
            self.ser.write(self.encoder.encode(ch, data))

    def run(self, reset=None):
        sel = selectors.DefaultSelector()
        sel.register(self.ser.fileno(), selectors.EVENT_READ, "serial")
        for ch, m in enumerate(self.masters):
            sel.register(m, selectors.EVENT_READ, ch)
        self.start(reset)
        started = time.monotonic()
        warned = False
        while not self.stop:
            while self.requests:
                req = self.requests.pop(0)
                if req == "rewind":
                    self.rewind_tape()
                else:
                    self.send_command(req)
            timeout = 0.05 if any(self.backlog) else 0.2
            for key, _ in sel.select(timeout):
                if key.data == "serial":
                    self.from_serial()
                else:
                    self.from_pty(key.data)
            self.flush_ptys()
            if not self.synced and not warned and time.monotonic() - started > 2.0:
                log("no ESC 0xFF from the FPGA yet, is the multiplexer running? (data is discarded until then)")
                warned = True
        sel.close()

    def close(self):
        for fd in self.masters + self.slaves:
            try:
                os.close(fd)
            except OSError:
                pass
        for link in self.links:
            try:
                os.unlink(link)
            except OSError:
                pass


def pid_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def acquire_pidfile(path):
    """Write our pid to `path`; exit if another live instance owns it."""
    for _ in range(3):
        try:
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644)
        except FileExistsError:
            try:
                with open(path) as f:
                    old = int(f.read().strip() or 0)
            except (ValueError, OSError):
                old = 0
            if old and old != os.getpid() and pid_alive(old):
                raise SystemExit("cpu11_mux: already running (pid %d, %s)" % (old, path))
            try:
                os.unlink(path)                  # stale file of a dead process
            except FileNotFoundError:
                pass
            continue
        with os.fdopen(fd, "w") as f:
            f.write("%d\n" % os.getpid())
        return
    raise SystemExit("cpu11_mux: cannot create the pid file %s" % path)


def release_pidfile(path):
    """Remove the pid file if it is ours."""
    try:
        with open(path) as f:
            if int(f.read().strip() or 0) != os.getpid():
                return
        os.unlink(path)
    except (OSError, ValueError):
        pass


def open_serial(port, baud):
    import serial                                   # pyserial
    return serial.Serial(port, baud, timeout=0, write_timeout=5)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    run = sub.add_parser("run", help="bridge the serial link to PTYs")
    run.add_argument("port")
    run.add_argument("--baud", type=int, default=921600)
    run.add_argument("--channels", type=int, default=4,
                     help="number of channels, at least the N_CH of the FPGA: 4 with the panel, 5 with the debug module (channel 4); default 4. A channel the FPGA does not have must not be used: its selection is ignored and the bytes go to the channel selected before")
    run.add_argument("--esc", type=lambda s: int(s, 0), default=ESC)
    run.add_argument("--link-dir", help="create symlinks DIR/ch0, DIR/ch1, ... to the PTYs")
    run.add_argument("--reset", choices=("warm", "power"), help="send a reset request at start")
    run.add_argument("--lda", metavar="FILE", help="serve the paper tape reader (channel 1) from FILE, "
                                                    "SIGHUP reloads and rewinds")
    run.add_argument("--lda-repeat", action="store_true",
                     help="with --lda: a request after the last byte of the tape starts it again (the boot ROM loads the program "
                          "after every reset and reads exactly the tape)")
    run.add_argument("--lda-blank", action="store_true",
                     help="with --lda: after the last byte every request is answered with a zero (a reader with a read-ahead FIFO "
                          "asks for more than the loader reads and needs an answer to every token)")
    run.add_argument("--pidfile", help="write the process id to FILE, refuse to start if it is owned by a live process "
                                       "(no pid file is written without this option)")
    rst = sub.add_parser("reset", help="send a reset request and exit")
    rst.add_argument("port")
    rst.add_argument("--baud", type=int, default=921600)
    rst.add_argument("--esc", type=lambda s: int(s, 0), default=ESC)
    rst.add_argument("--power", action="store_true", help="power reset instead of the warm one")
    args = ap.parse_args(argv)

    if args.cmd == "run" and args.pidfile:
        acquire_pidfile(args.pidfile)
        try:
            return run_bridge(args)
        finally:
            release_pidfile(args.pidfile)
    return run_bridge(args)


def run_bridge(args):
    ser = open_serial(args.port, args.baud)
    if args.cmd == "reset":
        ser.write(FrameEncoder(esc=args.esc).command("power" if args.power else "warm"))
        ser.flush()
        ser.close()
        return 0

    bridge = Bridge(ser, args.channels, link_dir=args.link_dir, esc=args.esc)
    if args.lda:
        bridge.set_tape(args.lda, args.lda_repeat, args.lda_blank)

    def on_stop(*_):
        bridge.stop = True
    signal.signal(signal.SIGINT, on_stop)
    signal.signal(signal.SIGTERM, on_stop)
    signal.signal(signal.SIGUSR1, lambda *_: bridge.requests.append("warm"))
    signal.signal(signal.SIGUSR2, lambda *_: bridge.requests.append("power"))
    signal.signal(signal.SIGHUP, lambda *_: bridge.requests.append("rewind"))
    try:
        bridge.run(args.reset)
    finally:
        bridge.close()
        ser.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
