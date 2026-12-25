#!/usr/bin/env python3
"""panel_demo - a simulated board behind the panel protocol, for `cpu11_panel.py serve --demo qa7|de0|nano20k|nano9k`.

It answers like wb_panel does (INFO, report all, virtual key nibbles, change bytes for the LEDs and the
effective keys), so the WebUI can be tried and developed without a board. The LEDs run a pattern; on the QA7
the reset keys light the reset LEDs.
"""
import os
import select
import socket
import threading
import time

import panel_proto as pp

BOARDS = {
    "qa7": dict(n_leds=8, n_keys=6, cpu=2, pll=95, board=1, mem=(1, 4, 4)),          # (type, log2 of the memory in KB, log2 of the window)
    "de0": dict(n_leds=10, n_keys=13, cpu=3, pll=100, board=2, mem=(1, 5, 5)),
    "nano20k": dict(n_leds=8, n_keys=5, cpu=2, pll=60.75, board=3, mem=(1, 4, 4)),
    "nano9k": dict(n_leds=6, n_keys=2, cpu=2, pll=31.5, board=4, mem=(1, 4, 4)),
    "qa7_ddr3": dict(n_leds=8, n_keys=6, cpu=6, pll=100, board=1, mem=(3, 18, 11), stats=True),     # the QA7 with the DDR3: the counters run
}


class DemoPanel:
    def __init__(self, fd, n_leds, n_keys, cpu, pll, board, name="demo", animate=True, mem=None, stats=False):
        self.fd, self.n_leds, self.n_keys, self.cpu, self.pll, self.board = fd, n_leds, n_keys, cpu, pll, board
        self.stats = {"hits": 0, "misses": 0, "evictions": 0, "slow": 0, "lat_max": 0} if stats else None    # the cache counters (type 1), run in blink()
        self.mem = mem                                             # None, or (type, log2 of the memory in KB, log2 of the window in KB)
        self.name = name
        self.leds = 0
        self.phys = 0
        self.virt = 0
        self.stop = False
        self.lock = threading.Lock()
        self.animate = animate
        self.threads = [threading.Thread(target=self.run, daemon=True)]
        if animate:
            self.threads.append(threading.Thread(target=self.blink, daemon=True))
        for t in self.threads:
            t.start()

    @classmethod
    def create(cls, name, **kw):
        """A demo board and the file descriptor of the host side."""
        a, b = socket.socketpair()
        panel = cls(b.fileno(), name=name, **dict(BOARDS[name], **kw))
        panel.sock, panel.host_sock = b, a                  # keep the socket objects alive
        return panel, a.fileno()

    def effective(self):
        return (self.phys | self.virt) & ((1 << self.n_keys) - 1)

    def emit(self, data):
        try:
            os.write(self.fd, data)
        except OSError:
            pass

    def nibbles(self, cls):
        n = self.n_keys if cls else self.n_leds
        val = self.effective() if cls else self.leds
        return [bytes([(cls << 6) | (i << 4) | ((val >> (4 * i)) & 0xF)]) for i in range((n + 3) // 4)]

    def report_all(self):
        self.emit(b"".join(self.nibbles(0) + self.nibbles(1)))

    def info(self):
        out = bytes([0x80 | (1 << 4) | self.n_leds, 0x80 | (2 << 4) | self.n_keys])
        if self.cpu:
            out += bytes([0x80 | (4 << 4) | self.cpu])
        if 50 <= self.pll <= 125:                                  # op 5 as the FPGA sends it: the whole MHz, rounded down to 5 MHz
            out += bytes([0x80 | (5 << 4) | ((int(self.pll) - 50) // 5)])
        if self.board:
            out += bytes([0x80 | (6 << 4) | self.board])
        if self.pll > 0:
            out += pp.clock_record(self.pll)                       # op 7: exact
        if self.mem:
            out += pp.memory_record(*self.mem)                     # op 7: the memory record
        self.emit(out)

    def set_leds(self, mask):
        with self.lock:
            old, self.leds = self.leds, mask & ((1 << self.n_leds) - 1)
            for i in range((self.n_leds + 3) // 4):
                if (old >> 4 * i) & 0xF != (self.leds >> 4 * i) & 0xF:
                    self.emit(self.nibbles(0)[i])

    def run(self):
        while not self.stop:
            try:
                if not select.select([self.fd], [], [], 0.05)[0]:
                    continue
                data = os.read(self.fd, 256)
            except OSError:
                return
            if not data:
                return
            for b in data:
                with self.lock:
                    if b & 0x80:
                        if b == 0x80:
                            self.report_all()
                        elif b == 0x81:
                            self.info()
                        elif b == 0x82 and self.stats is not None:
                            self.emit(pp.stats_record(self.stats))
                    elif b & 0x40:
                        nib = (b >> 4) & 3
                        if 4 * nib < self.n_keys:
                            old = self.effective()
                            self.virt = (self.virt & ~(0xF << 4 * nib)) | ((b & 0xF) << 4 * nib)
                            new = self.effective()
                            for i in range((self.n_keys + 3) // 4):
                                if (old >> 4 * i) & 0xF != (new >> 4 * i) & 0xF:
                                    self.emit(self.nibbles(1)[i])

    def blink(self):
        step = 0
        while not self.stop:
            time.sleep(0.4)
            step += 1
            if self.stats is not None:                             # about 2.4 M accesses per second, 3 % of them miss
                with self.lock:
                    self.stats["hits"] += 2328000
                    self.stats["misses"] += 72000
                    self.stats["evictions"] += 30000
                    self.stats["lat_max"] = max(self.stats["lat_max"], 30 + (step * 7) % 28)
            if self.name == "qa7":
                resetting = bool(self.effective() & 0b100001)
                mask = 0b00000001                                  # timer enable
                mask |= (step & 1) << 7                            # console interrupt request blinks
                if resetting:
                    mask |= 0b00111000                             # ACLO, DCLO, reset
                self.set_leds(mask)
            else:
                self.set_leds(1 << (step % self.n_leds))           # a walking LED
