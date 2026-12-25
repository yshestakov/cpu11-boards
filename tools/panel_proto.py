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
                      Op 7 also carries the memory record: 0xFC, five bytes 0xF0|d, 0xFD; the digits are t, mm, ww:
                      the memory type (1 block RAM, 2 SDRAM, 3 DDR3, 4 PSRAM), log2 of the size of the memory in KB and
                      log2 of the size of the window of the CPU in KB (16 KB is 04, 256 MB is 18).
        host -> FPGA  op 0, arg 2: report the statistics record (a bitstream without statistics ignores it)
        FPGA -> host  the statistics record: 0xFE, the type (op 3, arg = a nibble), the nibbles of the data (op 3), 0xFF. Type 1, the
                      cache counters of wb_ddr3: 36 nibbles, hits, misses, evictions, slow accesses (32 bit each, hex, the most
                      significant nibble first) and the longest access in clocks of the DDR3 interface (16 bit).

The host needs no per-board constants: it asks for INFO and learns the numbers of LEDs and keys.
The module has the codec (`PanelState.feed`, `cmd_*`) and `PanelClient`, which works on any file
descriptor (the PTY DIR/ch3 of cpu11_mux.py, a socket in the tests).
"""
import os
import select
import time

CPU_NAMES = {1: "vm1", 2: "vm2", 3: "vm3", 4: "lsi", 5: "t11", 6: "f11", 7: "am4"}
BOARD_NAMES = {1: "qa7", 2: "de0", 3: "nano20k", 4: "nano9k"}
MEM_TYPES = {1: "block RAM", 2: "SDRAM", 3: "DDR3", 4: "PSRAM"}
STAT_DDR3_CACHE = 1
STAT_NIBBLES = {STAT_DDR3_CACHE: 36}               # the size of the records the host knows, in nibbles after the type
UI_CLK_NS = 10                                     # the clock of the DDR3 interface (wb_ddr3) that lat_max counts, 100 MHz
OP_COUNT_LED, OP_COUNT_KEY, OP_DISPLAY, OP_CPU, OP_PLL, OP_BOARD, OP_CLOCK = 1, 2, 3, 4, 5, 6, 7


def size_text(log2_kb):
    """2**log2_kb KB as text: 16 KB, 2 MB, 256 MB, 4 GB."""
    for limit, unit in ((10, "KB"), (20, "MB"), (30, "GB")):
        if log2_kb < limit:
            return "%d %s" % (1 << (log2_kb - (limit - 10)), unit)
    return "%d TB" % (1 << (log2_kb - 30))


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


def memory_record(mem_type, mem_log2_kb, win_log2_kb):
    """The bytes of the memory record (op 7): the type (1 block RAM, 2 SDRAM, 3 DDR3, 4 PSRAM), log2 of the size of the memory in KB and of
    the window of the CPU in KB (0..99 each)."""
    if not 0 < mem_type <= 9 or not 0 <= mem_log2_kb <= 99 or not 0 <= win_log2_kb <= 99:
        raise ValueError("type 1..9, sizes 0..99 (log2 of KB)")
    return bytes([0xFC] + [0xF0 | int(c) for c in "%d%02d%02d" % (mem_type, mem_log2_kb, win_log2_kb)] + [0xFD])


def cmd_report_all():
    return bytes([0x80])


def cmd_report_stats():
    return bytes([0x82])


def stats_record(stats):
    """The bytes of a statistics record of type 1 (for tests and the demo): `stats` has hits, misses, evictions, slow, lat_max."""
    digits = "%08x%08x%08x%08x%04x" % (stats["hits"], stats["misses"], stats["evictions"], stats["slow"], stats["lat_max"])
    return bytes([0xFE, 0xB0 | STAT_DDR3_CACHE] + [0xB0 | int(c, 16) for c in digits] + [0xFF])


def stats_clk_ns(state):
    """Nanoseconds of one clock of the latency counter: from the memory clock record when the board sends it; else (older bitstreams) the DDR3 interface
    clock UI_CLK_NS, and with an SDRAM or a PSRAM (memory record type 2 or 4) the system clock of the board."""
    if state is not None and state.mem_clock_10khz:
        return 100000.0 / state.mem_clock_10khz
    if state is not None and state.mem_type in (2, 4) and state.pll_mhz:
        return 1000.0 / state.pll_mhz
    return UI_CLK_NS


def stats_text(stats, clk_ns=UI_CLK_NS):
    """One line about the counters of the cache: the hit rate and the longest access (clk_ns: nanoseconds of one clock of the counter)."""
    total = stats["hits"] + stats["misses"]
    rate = "%.1f %%" % (100.0 * stats["hits"] / total) if total else "-"
    return "cache: %d hits, %d misses (hit rate %s), %d write-backs, longest access %d clocks = %d ns, %d slow" % (
        stats["hits"], stats["misses"], rate, stats["evictions"], stats["lat_max"], int(round(stats["lat_max"] * clk_ns)), stats["slow"])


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
        self.cache_aw = self.cache_bl = self.cache_wb2 = None     # from the cache record (kind digit 2): log2 of the lines, words per line, log2 of the bytes of a word
        self.mem_clock_10khz = None  # from the memory clock record (the clock record with the kind digit 1 in front): the clock of the latency counters
        self._rec = None            # digits of a record being received (the clock record or the memory record)
        self._rec_kind = None       # "clock" or "mem"
        self._srec = None           # nibbles of a statistics record being received (the first is the type)
        self.stats = None           # the last statistics record of type 1: hits, misses, evictions, slow, lat_max
        self.stats_seq = 0          # counts the records received
        self.mem_type = None        # from the memory record (op 7): 1 block RAM, 2 SDRAM, 3 DDR3, 4 PSRAM
        self.mem_log2_kb = None     #   log2 of the size of the memory in KB
        self.win_log2_kb = None     #   log2 of the size of the window of the CPU in KB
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
                if op == OP_DISPLAY:                          # a nibble of the statistics record, ignored outside it
                    if self._srec is not None:
                        self._srec.append(arg)
                    continue
                if op == OP_CLOCK:
                    if arg == 0xE:
                        self._srec, self._rec, self._rec_kind = [], None, None
                    elif arg == 0xF:
                        srec, self._srec = self._srec, None
                        stats = self._parse_stats(srec)
                        if stats is not None:
                            self.stats = stats
                            self.stats_seq += 1
                            events.append(("stats", stats))
                    elif arg in (0xA, 0xC):
                        self._srec = None
                        self._rec, self._rec_kind = [], ("clock" if arg == 0xA else "mem")      # a start discards a record that is open
                    elif arg in (0xB, 0xD):
                        rec, kind, self._rec, self._rec_kind = self._rec, self._rec_kind, None, None
                        if rec is not None and len(rec) == 6 and rec[0] == 2 and kind == "clock":
                            val = (10 * rec[1] + rec[2], 10 * rec[3] + rec[4], rec[5])
                            if val != (self.cache_aw, self.cache_bl, self.cache_wb2):
                                self.cache_aw, self.cache_bl, self.cache_wb2 = val
                                events.append(("info", "cache", val))
                        elif rec is not None and len(rec) == 6 and rec[0] == 1 and kind == "clock":
                            val = int("".join(str(d) for d in rec[1:]))
                            if val != self.mem_clock_10khz:
                                self.mem_clock_10khz = val
                                events.append(("info", "memclock", val))
                        elif rec is not None and len(rec) == 5 and kind == ("clock" if arg == 0xB else "mem"):
                            if kind == "clock":
                                val = int("".join(str(d) for d in rec))
                                if val != self.clock_10khz:
                                    self.clock_10khz = val
                                    events.append(("info", "clock", val))
                            else:
                                val = (rec[0], 10 * rec[1] + rec[2], 10 * rec[3] + rec[4])
                                if val != (self.mem_type, self.mem_log2_kb, self.win_log2_kb):
                                    self.mem_type, self.mem_log2_kb, self.win_log2_kb = val
                                    events.append(("info", "memory", val))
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

    @staticmethod
    def _parse_stats(nibbles):
        """The counters of a record of type 1, None if the record is damaged or of another type."""
        if not nibbles or nibbles[0] != STAT_DDR3_CACHE or len(nibbles) != 1 + STAT_NIBBLES[STAT_DDR3_CACHE]:
            return None
        field = lambda a, b: int("".join("%x" % n for n in nibbles[1 + a:1 + b]), 16)
        return {"hits": field(0, 8), "misses": field(8, 16), "evictions": field(16, 24), "slow": field(24, 32), "lat_max": field(32, 36)}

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

    @property
    def mem_name(self):
        """Kind of the memory: "block RAM", "SDRAM", "DDR3", "PSRAM", None if the FPGA did not report it."""
        if self.mem_type is None:
            return None
        return MEM_TYPES.get(self.mem_type, "memory%d" % self.mem_type)

    @property
    def mem_clock_mhz(self):
        """Clock of the memory latency counters in MHz (SDRAM controller, DDR3 ui_clk), None if not reported."""
        if not self.mem_clock_10khz:
            return None
        mhz = self.mem_clock_10khz / 100.0
        return int(mhz) if mhz == int(mhz) else mhz

    @property
    def cache_lines(self):
        return None if self.cache_aw is None else 1 << self.cache_aw

    @property
    def cache_line_bytes(self):
        return None if self.cache_bl is None else self.cache_bl << self.cache_wb2

    @property
    def cache_bytes(self):
        return None if self.cache_aw is None else self.cache_lines * self.cache_line_bytes

    @property
    def cache_text(self):
        """"32 KB, 2048 lines of 16 bytes, BL 8", None if the board has no cache record."""
        if self.cache_aw is None or not self.cache_bl:
            return None
        b = self.cache_bytes
        size = "%d KB" % (b >> 10) if b >= 1024 and b % 1024 == 0 else "%d bytes" % b
        return "%s, %d lines of %d bytes, BL %d" % (size, self.cache_lines, self.cache_line_bytes, self.cache_bl)

    @property
    def mem_bytes(self):
        return None if self.mem_log2_kb is None else 1024 << self.mem_log2_kb

    @property
    def win_bytes(self):
        return None if self.win_log2_kb is None else 1024 << self.win_log2_kb

    @property
    def mem_text(self):
        """"DDR3 256 MB, window 2 MB" ("block RAM 16 KB" when the window is all of it), None if not reported."""
        if self.mem_type is None:
            return None
        text = "%s %s" % (self.mem_name, size_text(self.mem_log2_kb))
        if self.win_log2_kb != self.mem_log2_kb:
            text += ", window %s" % size_text(self.win_log2_kb)
        if self.mem_clock_10khz:
            text += ", clock %s MHz" % self.mem_clock_mhz
        return text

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

    def read_stats(self, timeout=1.5, retries=3):
        """Ask for the statistics record and return its counters (a dict); TimeoutError if the bitstream does not send one."""
        seq = self.state.stats_seq
        for _ in range(retries):
            self.send(cmd_report_stats())
            end = time.time() + timeout / retries
            while time.time() < end and self.state.stats_seq == seq:
                self.pump(0.05)
            if self.state.stats_seq != seq:
                return self.state.stats
        raise TimeoutError("no statistics record (this bitstream has no statistics, or the memory is not the DDR3)")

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
