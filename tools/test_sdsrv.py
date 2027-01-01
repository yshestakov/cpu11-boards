# SPDX-License-Identifier: MIT
"""Tests of tools/sdsrv.py against a model of the frames of wb_sdsrv (docs/sdsrv.md): chunking of the FIFO transfers, a lost response, bad frames, the CSD parser."""
import os
import socket
import struct
import sys
import threading
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import sdsrv   # noqa: E402


class FakeDevice(threading.Thread):
    """Answers frames like wb_sdsrv: 16 registers; the FIFO registers 2 and 3 read from a byte queue and write into a byte log."""

    def __init__(self, sock, drop_first=0):
        super().__init__(daemon=True)
        self.sock = sock
        self.regs = [0] * 16
        self.fifo_in = bytearray()
        self.fifo_out = bytearray()
        self.drop = drop_first
        self.frames = []
        self.parser = sdsrv.Parser()
        self.stop = False

    def run(self):
        self.sock.settimeout(0.05)
        while not self.stop:
            try:
                data = self.sock.recv(4096)
            except socket.timeout:
                continue
            except OSError:
                return
            if not data:
                return
            for cmd, pl in self.parser.feed(data):
                self.frames.append((cmd, pl))
                if self.drop:
                    self.drop -= 1
                    continue
                self.sock.sendall(sdsrv.make_frame(*self.answer(cmd, pl)))

    def answer(self, cmd, pl):
        if cmd == sdsrv.C_ID:
            return 0, b"SDS1\x01"
        if cmd == sdsrv.C_RD_REG:
            return (2, b"") if pl[0] > 15 else (0, struct.pack("<I", self.regs[pl[0]]))
        if cmd == sdsrv.C_WR_REG:
            self.regs[pl[0]] = struct.unpack("<I", pl[1:5])[0]
            return 0, b""
        if cmd == sdsrv.C_RD_FIFO:
            n = pl[1] * 4
            out = bytes(self.fifo_in[:n])
            del self.fifo_in[:n]
            return 0, out
        if cmd == sdsrv.C_WR_FIFO:
            self.fifo_out += pl[1:]
            return 0, b""
        return 1, b""


def make(drop=0):
    a, b = socket.socketpair()
    dev = FakeDevice(b, drop)
    dev.start()
    ctl = sdsrv.Controller(sdsrv.Link(a.fileno(), timeout=0.2))
    ctl._sock = a                                           # keep the socket alive
    return ctl, dev


class StreamCtl:
    """The controller as far as Card.stream needs it: a card image, CMD18 / next-block / CMD12 commands, FIFO A and FIFO B, a log of the events."""

    def __init__(self, blocks):
        self.blocks = blocks
        self.log = []
        self.fifo = {sdsrv.R_FIFOA: b"", sdsrv.R_FIFOB: b""}
        self.next = 0
        self.max_words = 15
        self.arg = 0
        self.phy = []

    def wr(self, a, v):
        if a == sdsrv.R_ARG:
            self.arg = v
        elif a == sdsrv.R_PHY:
            self.phy.append(v)
        elif a == sdsrv.R_CMD:
            if v == 0x80 or v == sdsrv.ERR:
                return
            if (v & 0x3F) == 18 and v & sdsrv.CMDB:
                self.next = self.arg
                self.log.append(("CMD18", self.arg))
                self._arrive(sdsrv.R_FIFOA)
            elif (v & 0x3F) == 12 and v & sdsrv.CMDB:
                self.log.append(("CMD12",))
            elif v & sdsrv.MEM:
                self.log.append(("NEXT", "B" if v & sdsrv.FIFOB else "A"))
                self._arrive(sdsrv.R_FIFOB if v & sdsrv.FIFOB else sdsrv.R_FIFOA)

    def _arrive(self, reg):
        self.fifo[reg] = self.blocks[self.next]
        self.next += 1

    def rd(self, a):
        return 0x00010112

    def wait_idle(self, limit=2.0):
        return 0x00010112

    def fifo_read(self, a, nwords):
        self.log.append(("READ", "A" if a == sdsrv.R_FIFOA else "B"))
        d = self.fifo[a]
        assert len(d) == 4 * nwords
        return d


class T(unittest.TestCase):
    def test_stream_order(self):
        blocks = [bytes([i]) * 512 for i in range(40)]
        ctl = StreamCtl(blocks)
        card = sdsrv.Card(ctl, 3, True)
        card.hc = True
        card.width4 = True
        got = card.read_blocks(10, 5)
        self.assertEqual(got, blocks[10:15])
        self.assertEqual(ctl.log, [("CMD18", 10), ("NEXT", "B"), ("READ", "A"), ("NEXT", "A"), ("READ", "B"), ("NEXT", "B"), ("READ", "A"),
                                   ("NEXT", "A"), ("READ", "B"), ("CMD12",), ("READ", "A")])          # CMD12 goes out before the last block is read
        self.assertTrue(ctl.phy[0] & sdsrv.SHDN and not ctl.phy[-1] & sdsrv.SHDN)                      # the clock stops between the blocks, and runs again after

    def test_agree_votes_only_where_the_two_streams_differ(self):
        blocks = [bytes([i]) * 512 for i in range(40)]
        ctl = StreamCtl(blocks)
        card = sdsrv.Card(ctl, 3, True)
        card.hc = True
        card.width4 = True
        calls = []
        real = card.stream
        state = {"n": 0}
        def noisy(lba, count):
            state["n"] += 1
            out = real(lba, count)
            if state["n"] == 1:                                  # the first stream has a flipped bit in block 3
                out[3] = bytes([out[3][0] ^ 1]) + out[3][1:]
            return out
        card.stream = noisy
        card.read_block = lambda lba, tries=3, agree=True: (calls.append(lba), blocks[lba])[1]
        got = card.read_blocks(0, 8, agree=True)
        self.assertEqual(got, blocks[:8])
        self.assertEqual(calls, [3])                              # only the block that differs is voted

    def test_id_and_regs(self):
        ctl, dev = make()
        self.assertEqual(ctl.id(), ("SDS1", 1))
        ctl.wr(sdsrv.R_ARG, 0x12345678)
        self.assertEqual(ctl.rd(sdsrv.R_ARG), 0x12345678)
        self.assertEqual(dev.frames[1][1], bytes([1, 0x78, 0x56, 0x34, 0x12]))   # little endian
        dev.stop = True

    def test_fifo_chunks(self):
        ctl, dev = make()
        data = bytes(range(256)) * 2                        # one block of 512 bytes
        dev.fifo_in += data
        self.assertEqual(ctl.fifo_read(sdsrv.R_FIFOA, 128), data)
        sizes = [f[1][1] for f in dev.frames if f[0] == sdsrv.C_RD_FIFO]
        self.assertEqual(sizes, [15] * 8 + [8])
        ctl.fifo_write(sdsrv.R_FIFOA, data)
        self.assertEqual(bytes(dev.fifo_out), data)
        dev.stop = True

    def test_lost_response_register_is_repeated(self):
        ctl, dev = make(drop=1)
        self.assertEqual(ctl.rd(sdsrv.R_CMD), 0)
        self.assertEqual(len(dev.frames), 2)                # the same request twice
        dev.stop = True

    def test_lost_response_fifo_is_not_repeated(self):
        ctl, dev = make(drop=1)
        dev.fifo_in += bytes(8)
        with self.assertRaises(sdsrv.SdError):
            ctl.fifo_read(sdsrv.R_FIFOA, 2)
        self.assertEqual(len([f for f in dev.frames if f[0] == sdsrv.C_RD_FIFO]), 1)
        dev.stop = True

    def test_bad_register(self):
        ctl, dev = make()
        with self.assertRaises(sdsrv.SdError):
            ctl.rd(16)
        dev.stop = True

    def test_parser_drops_bad_checksum(self):
        p = sdsrv.Parser()
        good = sdsrv.make_frame(1, b"\x02")
        bad = bytearray(good)
        bad[-1] ^= 0x40
        self.assertEqual(p.feed(bytes(bad) + good), [(1, b"\x02")])

    def test_capacity_v1_and_v2(self):
        # CSD v1: READ_BL_LEN 9, C_SIZE 3999, C_SIZE_MULT 7 -> (3999+1) * 2**9 * 512 = 1 048 576 000
        csd = bytearray(16)
        csd[5] = 9
        csd[6] = (3999 >> 10) & 3
        csd[7] = (3999 >> 2) & 0xFF
        csd[8] = (3999 & 3) << 6
        csd[9] = (7 >> 1) & 3
        csd[10] = (7 & 1) << 7
        card = sdsrv.Card(None)
        card.csd = bytes(csd)
        self.assertEqual(card.capacity(), 4000 * 512 * 512)
        csd = bytearray(16)
        csd[0] = 0x40
        csd[7], csd[8], csd[9] = 0x00, 0x1D, 0x4F           # C_SIZE = 7503 -> 7504 * 512 KB
        card.csd = bytes(csd)
        self.assertEqual(card.capacity(), 7504 * 512 * 1024)

    def test_addr(self):
        card = sdsrv.Card(None)
        self.assertEqual(card.addr(3), 3 * 512)
        card.hc = True
        self.assertEqual(card.addr(3), 3)


if __name__ == "__main__":
    unittest.main()
