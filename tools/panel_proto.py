#!/usr/bin/env python3
"""panel_proto - host side of wb_panel (lib/wb_panel): the virtual GPIO panel (LEDs and keys).

Every byte of the protocol is self-contained, so a lost byte damages one nibble only:

    bit 7 = 0   data byte    0 C NN VVVV   C 0 = LED, 1 = KEY; NN nibble number; VVVV four signals
    bit 7 = 1   control byte 1 OOO AAAA
        host -> FPGA  op 0, arg 0: report everything;  op 0, arg 1: report INFO
        FPGA -> host  op 1 number of LEDs, op 2 number of keys, op 4 CPU ID, op 5 PLL ((MHz - 50) / 5),
                      op 6 board ID, op 7 the clock record: 0xFA, five bytes 0xF0|d (BCD digits of the clock in
                      units of 10 kHz, most significant first), 0xFB. A record with another number of digits is
                      dropped. Op 5 is rounded down to 5 MHz and absent below 50 MHz; the record is exact.

The host needs no per-board constants: it asks for INFO and learns the numbers of LEDs and keys.
The module has the codec (`PanelState.feed`, `cmd_*`) and `PanelClient`, which works on any file
descriptor (the PTY DIR/ch3 of cpu11_mux.py, a socket in the tests).
"""
import os
import select
import time

CPU_NAMES = {1: "vm1", 2: "vm2", 3: "vm3", 4: "lsi", 5: "t11", 6: "f11", 7: "am4"}
BOARD_NAMES = {1: "qa7", 2: "de0", 3: "nano20k"}
OP_COUNT_LED, OP_COUNT_KEY, OP_DISPLAY, OP_CPU, OP_PLL, OP_BOARD, OP_CLOCK = 1, 2, 3, 4, 5, 6, 7


def pll_to_arg(mhz):
    """The argument sent for a system clock of `mhz` MHz (50..125 in steps of 5), None if not representable."""
    if mhz < 50 or mhz > 125 or (mhz - 50) % 5:
        return None
    return (mhz - 50) // 5


def arg_to_pll(arg):
    return 50 + 5 * arg


def clock_record(mhz):
    """The bytes of the clock record (op 7) for a clock of `mhz` MHz, in steps of 0.01 MHz, 0 < mhz < 1000."""
    v = int(round(mhz * 100))
    if not 0 < v <= 99999:
        raise ValueError("clock 0.01 .. 999.99 MHz")
    return bytes([0xFA] + [0xF0 | int(c) for c in "%05d" % v] + [0xFB])


def cmd_report_all():
    return bytes([0x80])


def cmd_report_info():
    return bytes([0x81])


def cmd_key_nibble(nibble, value):
    """A virtual key press of keys 4*nibble .. 4*nibble+3 (bit set = pressed)."""
    if not 0 <= nibble < 4 or not 0 <= value < 16:
        raise ValueError("nibble 0..3, value 0..15")
    return bytes([0x40 | (nibble << 4) | value])


def cmd_keys(mask, n_keys):
    """All virtual keys at once: one byte per nibble that exists."""
    return b"".join(cmd_key_nibble(n, (mask >> (4 * n)) & 0xF) for n in range((n_keys + 3) // 4))


class PanelState:
    """What the host knows about the panel, built from the bytes of the FPGA."""

    def __init__(self):
        self.n_leds = None          # None until INFO arrived
        self.n_keys = None
        self.cpu_id = None
        self.pll_arg = None
        self.clock_10khz = None     # from the clock record (op 7), exact
        self._rec = None            # digits of a record being received
        self.board_id = None
        self.led_nib = [None] * 4   # None - not received yet
        self.key_nib = [None] * 4
        self.bytes_seen = 0

    # -- decoding -----------------------------------------------------------------------------
    def feed(self, data):
        """Decode bytes, return the list of changes: ("led", n, value), ("key", n, value), ("info", name, value)."""
        events = []
        for b in data:
            self.bytes_seen += 1
            if b & 0x80:
                op, arg = (b >> 4) & 7, b & 0xF
                if op == OP_CLOCK:
                    if arg == 0xA:
                        self._rec = []
                    elif arg == 0xB:
                        rec, self._rec = self._rec, None
                        if rec is not None and len(rec) == 5:
                            val = int("".join(str(d) for d in rec))
                            if val != self.clock_10khz:
                                self.clock_10khz = val
                                events.append(("info", "clock", val))
                    elif arg <= 9 and self._rec is not None:
                        self._rec.append(arg)
                    continue
                name = {OP_COUNT_LED: "leds", OP_COUNT_KEY: "keys", OP_CPU: "cpu", OP_PLL: "pll", OP_BOARD: "board"}.get(op)
                if name is None:
                    continue                              # reserved: ignored
                old = (self.n_leds, self.n_keys, self.cpu_id, self.pll_arg, self.board_id)
                if op == OP_COUNT_LED:
                    self.n_leds = arg
                elif op == OP_COUNT_KEY:
                    self.n_keys = arg
                elif op == OP_CPU:
                    self.cpu_id = arg
                elif op == OP_PLL:
                    self.pll_arg = arg
                else:
                    self.board_id = arg
                if old != (self.n_leds, self.n_keys, self.cpu_id, self.pll_arg, self.board_id):
                    events.append(("info", name, arg))
            else:
                kind, nib, val = ("key" if b & 0x40 else "led"), (b >> 4) & 3, b & 0xF
                arr = self.key_nib if kind == "key" else self.led_nib
                if arr[nib] != val:
                    arr[nib] = val
                    events.append((kind, nib, val))
        return events

    # -- views --------------------------------------------------------------------------------
    @property
    def cpu_name(self):
        if self.cpu_id is None:
            return None
        return CPU_NAMES.get(self.cpu_id, "cpu%d" % self.cpu_id)

    @property
    def board_name(self):
        if self.board_id is None:
            return None
        return BOARD_NAMES.get(self.board_id, "board%d" % self.board_id)

    @property
    def pll_mhz(self):
        """System clock in MHz: exact from the clock record when there is one (a float if it is not a whole number of MHz), else the rounded value of op 5."""
        if self.clock_10khz is not None:
            mhz = self.clock_10khz / 100.0
            return int(mhz) if mhz == int(mhz) else mhz
        return None if self.pll_arg is None else arg_to_pll(self.pll_arg)

    @staticmethod
    def _bits(nibs, count):
        out = []
        for n in range(count):
            v = nibs[n // 4]
            out.append(None if v is None else (v >> (n % 4)) & 1)
        return out

    def leds(self, count=None):
        """List of 0/1/None (None - not received yet), `count` defaults to the number from INFO, else 16."""
        return self._bits(self.led_nib, 16 if count is None and self.n_leds is None else (count or self.n_leds))

    def keys(self, count=None):
        return self._bits(self.key_nib, 16 if count is None and self.n_keys is None else (count or self.n_keys))

    def complete(self):
        """INFO and every nibble that exists received."""
        if self.n_leds is None or self.n_keys is None:
            return False
        return all(self.led_nib[n] is not None for n in range((self.n_leds + 3) // 4)) and \
            all(self.key_nib[n] is not None for n in range((self.n_keys + 3) // 4))


class PanelClient:
    """The panel over a file descriptor. Keeps the virtual key mask the host has set."""

    def __init__(self, fd):
        self.fd = fd
        self.state = PanelState()
        self.virtual = 0
        self.listeners = []

    @classmethod
    def open(cls, path):
        import tty
        fd = os.open(path, os.O_RDWR | os.O_NOCTTY)
        try:
            tty.setraw(fd)
        except Exception:
            pass                                          # not a terminal (a socket or a file in the tests)
        return cls(fd)

    def close(self):
        os.close(self.fd)

    # -- low level ----------------------------------------------------------------------------
    def send(self, data):
        while data:
            n = os.write(self.fd, data)
            data = data[n:]

    def pump(self, timeout=0.2):
        """Read what is there for up to `timeout` s, decode it, return the events."""
        events = []
        end = time.time() + timeout
        while True:
            left = end - time.time()
            if left <= 0 or not select.select([self.fd], [], [], left)[0]:
                break
            try:
                chunk = os.read(self.fd, 4096)
            except OSError:
                break
            if not chunk:
                break
            events += self.state.feed(chunk)
            end = min(end, time.time() + 0.05)           # a burst is over when it stops
        for ev in events:
            for fn in self.listeners:
                fn(ev)
        return events

    # -- operations ---------------------------------------------------------------------------
    def connect(self, timeout=3.0, retries=3):
        """Ask for INFO and the state of everything, wait until it is complete. Returns the state."""
        per = timeout / retries
        for _ in range(retries):
            self.pump(0.05)                               # old bytes
            self.send(cmd_report_info() + cmd_report_all())
            end = time.time() + per
            while time.time() < end and not self.state.complete():
                self.pump(0.1)
            if self.state.complete():
                return self.state
        raise TimeoutError("no answer from the panel (is cpu11_mux.py running with --channels 4 and "
                           "does the FPGA have a panel channel?)")

    def set_virtual(self, mask):
        self.virtual = mask & 0xFFFF
        self.send(cmd_keys(self.virtual, self.state.n_keys if self.state.n_keys is not None else 16))

    def press(self, key):
        self.set_virtual(self.virtual | (1 << key))

    def release(self, key=None):
        self.set_virtual(0 if key is None else self.virtual & ~(1 << key))

    def tap(self, key, ms=100):
        """Press, wait, release (the PDP-11 sees the key for `ms` milliseconds)."""
        self.press(key)
        end = time.time() + ms / 1000.0
        while time.time() < end:
            self.pump(min(0.02, max(0.0, end - time.time())))
        self.release(key)
