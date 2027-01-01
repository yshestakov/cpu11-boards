#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""sdsrv - the SD card of a board for the HOST, without a CPU (docs/sdsrv.md).

The FPGA target has `wb_sdsrv` on channel 2 of the link (QA7: `vm2_ddr3_sd4_srv`). The bridge `cpu11_mux.py run ... --link-dir DIR` makes a PTY `DIR/ch2`
for it; this tool opens that PTY and drives the registers of the SD controller (ZipCPU sdio: CMD, ARG, FIFOA, FIFOB, PHY) with the frames of wb_sdsrv:

    request:   STX cmd len payload[len] cks          response: STX st len payload[len] cks
    cmd 01 RD_REG a -> 4 bytes LE     02 WR_REG a v[4]     03 RD_FIFO a n -> 4n bytes in card order     04 WR_FIFO a data     7F ID

    sdsrv.py --dev DIR/ch2 id                       the module answers ("SDS1", version)
    sdsrv.py --dev DIR/ch2 info                     initialise the card: CID, CSD, capacity, RCA
    sdsrv.py --dev DIR/ch2 read LBA COUNT FILE      read COUNT blocks of 512 bytes from LBA into FILE (read only)
    sdsrv.py --dev DIR/ch2 dump FILE [--start LBA] [--count N]     the whole card (or a range) into FILE; an existing FILE is continued where it ends
    sdsrv.py --dev DIR/ch2 write LBA FILE --yes-write              WRITES the card: the blocks of FILE from LBA (needs --yes-write)

Everything except `write` only reads. The card is addressed by block number (LBA of 512 bytes); the tool converts for SDSC cards (byte address). The CPU of the SoC
should be idle: the controller serves this port between two accesses of the CPU, and a program that uses the card at the same time would disturb it.
"""
import argparse
import os
import select
import struct
import sys
import time

STX = 0x02
C_RD_REG, C_WR_REG, C_RD_FIFO, C_WR_FIFO, C_ID = 0x01, 0x02, 0x03, 0x04, 0x7F
# wb_uart_mux does not pace a channel: tx_ready is always 1 and the per-channel FIFO holds 2**FIFO_AW bytes (default 6: 64 bytes), the rest is dropped.
# A response frame (4n + 4 bytes) must therefore fit into it: n <= 15 words with the default FIFO. The same limit is used for WR_FIFO. A target built with
# MUX_FIFO_AW = 9 (512 bytes; QA7_MUX_FIFO_AW / DE0_MUX_FIFO_AW, the *_sd_srv targets) takes 63 words, the most a frame can carry (len is one byte): --words 63.
MAX_WORDS = 15

# registers of the controller
R_CMD, R_ARG, R_FIFOA, R_FIFOB, R_PHY = 0, 1, 2, 3, 4

# bits of the command word (docs/sdcard.md, lib/soc/tst/sdlib.s)
ERR, CMDB, R1, R2, R1B, R3 = 0x8000, 0x40, 0x100, 0x200, 0x300, 0x100
WRITE, MEM, ACK, FIFOB = 0x400, 0x800, 0x04000000, 0x1000
BUSY = 0x00106800            # CARDBUSY | MEM | CMDBUSY | DMA busy
FAIL = ERR | 0x00400000
SECTOR_512B = 0x09000000
PUSHPULL = 0x3000
WIDTH4 = 0x0400
SHDN = 0x8000


class SdError(Exception):
    pass


def cks(body):
    return (-sum(body)) & 0xFF


def make_frame(cmd, payload=b""):
    body = bytes([cmd, len(payload)]) + bytes(payload)
    return bytes([STX]) + body + bytes([cks(body)])


class Parser:
    def __init__(self):
        self.reset()

    def reset(self):
        self.state = 0
        self.code = 0
        self.length = 0
        self.payload = bytearray()

    def feed(self, data):
        out = []
        for b in bytes(data):
            if self.state == 0:
                if b == STX:
                    self.state = 1
            elif self.state == 1:
                self.code = b
                self.state = 2
            elif self.state == 2:
                self.length = b
                self.payload = bytearray()
                self.state = 3 if b else 4
            elif self.state == 3:
                self.payload.append(b)
                if len(self.payload) == self.length:
                    self.state = 4
            else:
                body = bytes([self.code, self.length]) + bytes(self.payload)
                if cks(body) == b:
                    out.append((self.code, bytes(self.payload)))
                self.state = 0
        return out


class Link:
    """Frames to wb_sdsrv over a file descriptor (the PTY of channel 2, or a socket in tests)."""

    def __init__(self, fd, timeout=0.5, retries=3, close_fd=False):
        self.fd, self.timeout, self.retries, self.close_fd = fd, timeout, retries, close_fd
        self.parser = Parser()

    @classmethod
    def open(cls, path, **kw):
        import tty
        fd = os.open(path, os.O_RDWR | os.O_NOCTTY)
        try:
            tty.setraw(fd)
        except Exception:
            pass
        return cls(fd, close_fd=True, **kw)

    def close(self):
        if self.close_fd:
            os.close(self.fd)

    def drain(self):
        while select.select([self.fd], [], [], 0)[0]:
            try:
                if not os.read(self.fd, 4096):
                    break
            except OSError:
                break
        self.parser.reset()

    def _wait(self, timeout):
        end = time.time() + timeout
        while True:
            left = end - time.time()
            if left <= 0:
                return None
            if select.select([self.fd], [], [], left)[0]:
                try:
                    chunk = os.read(self.fd, 4096)
                except OSError:
                    return None
                if not chunk:
                    return None
                got = self.parser.feed(chunk)
                if got:
                    return got[0]

    def request(self, cmd, payload=b"", repeat=True, timeout=None):
        data = make_frame(cmd, payload)
        for _ in range(self.retries if repeat else 1):
            self.drain()
            while data:
                pass_ = os.write(self.fd, data)
                data = data[pass_:]
            got = self._wait(timeout or self.timeout)
            if got is not None:
                return got
            data = make_frame(cmd, payload)
        raise SdError("no response from wb_sdsrv (is the bitstream vm2_ddr3_sd4_srv loaded and the bridge running with --channels 3 or more?)")


class Controller:
    """The registers of the SD controller behind wb_sdsrv."""

    def __init__(self, link):
        self.link = link
        self.max_words = MAX_WORDS

    def _ok(self, cmd, payload, **kw):
        st, data = self.link.request(cmd, payload, **kw)
        if st != 0:
            raise SdError("wb_sdsrv status %d for cmd %02x" % (st, cmd))
        return data

    def id(self):
        d = self._ok(C_ID, b"")
        return d[:4].decode("ascii", "replace"), d[4]

    def rd(self, a):
        return struct.unpack("<I", self._ok(C_RD_REG, bytes([a])))[0]

    def wr(self, a, v):
        self._ok(C_WR_REG, bytes([a]) + struct.pack("<I", v & 0xFFFFFFFF))

    def fifo_read(self, a, nwords):
        out = bytearray()
        while nwords:
            n = min(nwords, self.max_words)
            out += self._ok(C_RD_FIFO, bytes([a, n]), repeat=False)     # the FIFO advances: never repeated here
            nwords -= n
        return bytes(out)

    def fifo_write(self, a, data):
        assert len(data) % 4 == 0
        for i in range(0, len(data), 4 * self.max_words):
            chunk = data[i:i + 4 * self.max_words]
            self._ok(C_WR_FIFO, bytes([a]) + chunk, repeat=False)

    def wait_idle(self, limit=2.0):
        end = time.time() + limit
        while True:
            st = self.rd(R_CMD)
            if not st & BUSY:
                return st
            if time.time() > end:
                raise SdError("the controller stays busy, CMD = %08x" % st)

    def command(self, word, arg=0):
        self.wr(R_ARG, arg)
        self.wr(R_CMD, word | ERR)
        st = self.wait_idle()
        return st, self.rd(R_ARG)


class Card:
    def __init__(self, ctl, divider=2, four_bit=True):
        self.c = ctl
        self.divider = divider
        self.four_bit = four_bit
        self.hc = False
        self.rca = 0
        self.cid = self.csd = b""

    def phy(self, divider, width4=False, shdn=False):
        self.c.wr(R_PHY, SECTOR_512B | PUSHPULL | (WIDTH4 if width4 else 0) | (SHDN if shdn else 0) | divider)

    def init(self):
        c = self.c
        self.phy(0xFC)                                       # about 100 kHz at 100 MHz
        time.sleep(0.01)
        c.command(CMDB + 0)
        st, rsp = c.command(CMDB + 8 + R1, 0x1AA)
        v2 = not (st & FAIL) and (rsp & 0xFFF) == 0x1AA
        ocr = 0
        for _ in range(100):
            c.command(CMDB + 55 + R1, 0)
            st, ocr = c.command(CMDB + 41 + R1, 0x00FF8000 | (0x40000000 if v2 else 0))
            if ocr & 0x80000000:
                break
            time.sleep(0.02)
        else:
            raise SdError("the card did not become ready (OCR %08x)" % ocr)
        self.hc = bool(ocr & 0x40000000)
        self.ocr = ocr
        st, _ = c.command(CMDB + 2 + R2, 0)
        self.cid = c.fifo_read(R_FIFOA, 4)
        st, rsp = c.command(CMDB + 3 + R1, 0)
        self.rca = rsp >> 16
        st, _ = c.command(CMDB + 9 + R2, self.rca << 16)
        self.csd = c.fifo_read(R_FIFOA, 4)
        st, _ = c.command(CMDB + 7 + R1B, self.rca << 16)
        if st & FAIL:
            raise SdError("CMD7 failed, CMD = %08x" % st)
        width4 = False
        if self.four_bit:
            c.command(CMDB + 55 + R1, self.rca << 16)
            st, _ = c.command(CMDB + 6 + R1, 2)
            width4 = not (st & FAIL)
        self.width4 = width4
        self.phy(self.divider, width4)
        return self

    def capacity(self):
        d = self.csd
        if d[0] >> 6 == 1:                                    # CSD version 2
            c_size = ((d[7] & 0x3F) << 16) | (d[8] << 8) | d[9]
            return (c_size + 1) * 512 * 1024
        read_bl = d[5] & 0x0F
        c_size = ((d[6] & 3) << 10) | (d[7] << 2) | (d[8] >> 6)
        mult = ((d[9] & 3) << 1) | (d[10] >> 7)
        return (c_size + 1) << (mult + 2) << read_bl

    def addr(self, lba):
        return lba if self.hc else lba * 512

    def read_block(self, lba, tries=3, agree=True):
        """One block. With agree (the default) the block is read three times and the reads must be identical; otherwise it is read until one value has
        5 votes and three times the votes of any other. On the QA7 board a single bit of a block flips in some reads (a fixed bit of one byte, in 10 .. 40 %
        of the reads of an affected block, also at a slow clock and in the 1-bit mode) and the controller does not report it."""
        if not agree:
            return self._read_block1(lba, tries)
        votes = {}
        for n in range(1, 31):
            r = self._read_block1(lba, tries)
            votes[r] = votes.get(r, 0) + 1
            if n == 3 and len(votes) == 1:
                return r
            if n > 3:
                top = sorted(votes.values(), reverse=True) + [0]
                if top[0] >= 5 and top[0] >= 3 * top[1]:
                    self.disagreements = getattr(self, "disagreements", 0) + 1
                    return max(votes, key=votes.get)
        # no clear winner: take the most frequent read and remember the block
        self.suspect = getattr(self, "suspect", []) + [(lba, sorted(votes.values(), reverse=True))]
        print("\nsdsrv: LBA %d: no clear majority of the reads %s, the most frequent one is used" % (lba, sorted(votes.values(), reverse=True)), file=sys.stderr)
        return max(votes, key=votes.get)

    def stream(self, lba, count):
        """count blocks from lba with ONE CMD18, single reads (no voting), as the handler SD.SYS does it (rt11/SD.MAC, SDMGO / SDMEV): the blocks arrive in FIFO A and
        FIFO B in turn, the clock stops between them (SHDN), the command for the next block goes out before the arrived one is read (it also resets the FIFO pointer),
        CMD12 goes out before the last block is read. The host is slower than the card, so one status poll per block is all the waiting there is."""
        c = self.c
        out = []
        c.wr(R_CMD, 0x80)                                       # the FIFO pointer
        self.phy(self.divider, self.width4, shdn=True)
        try:
            c.wr(R_ARG, self.addr(lba))
            c.wr(R_CMD, ERR | CMDB | R1 | MEM | 18)
            for i in range(count):
                st = c.wait_idle()
                if st & FAIL:
                    raise SdError("CMD18 LBA %d + %d: CMD = %08x" % (lba, i, st))
                if i == count - 1:
                    c.wr(R_ARG, 0)
                    c.wr(R_CMD, ERR | CMDB | R1B | 12)          # CMD12 before the last block is read
                else:
                    c.wr(R_CMD, MEM | (0 if i & 1 else FIFOB))  # the next block into the other FIFO
                out.append(c.fifo_read(R_FIFOB if i & 1 else R_FIFOA, 128))
            st = c.wait_idle()
            if st & FAIL:
                raise SdError("CMD12 after LBA %d + %d: CMD = %08x" % (lba, count, st))
        except SdError:
            try:
                c.wr(R_CMD, ERR)                               # clear the error, stop the transfer
                c.wr(R_ARG, 0)
                c.wr(R_CMD, ERR | CMDB | R1B | 12)
                c.wait_idle()
            except SdError:
                pass
            raise
        finally:
            self.phy(self.divider, self.width4)
        return out

    def read_blocks(self, lba, count, agree=False, chunk=64):
        """count blocks by CMD18 streams of at most `chunk`. Without agree: single reads. With agree: two streams and a voted read (read_block) only for the
        blocks on which they differ: about 38 KB/s on the QA7 instead of 19 for three reads of every block."""
        out = []
        for i in range(0, count, chunk):
            n = min(chunk, count - i)
            try:
                a = self.stream(lba + i, n)
                b = self.stream(lba + i, n) if agree else a
            except SdError:                                      # a stream that fails: the blocks one by one
                a = [self._read_block1(lba + i + j) for j in range(n)]
                b = [self._read_block1(lba + i + j) for j in range(n)] if agree else a
            for j in range(n):
                out.append(a[j] if a[j] == b[j] else self.read_block(lba + i + j))
        return out

    def matches(self, lba, expected):
        """True when the block holds `expected`: one read, and only when it differs the voted read decides (a noisy read of a good block is the usual
        cause of a difference, so the common case costs one read instead of three)."""
        return self._read_block1(lba) == expected or self.read_block(lba) == expected

    def _read_block1(self, lba, tries=3):
        c = self.c
        for t in range(tries):
            try:
                c.wr(R_CMD, 0x80)                              # the FIFO pointer
                st, _ = c.command(CMDB + 17 + R1 + MEM, self.addr(lba))
                if st & FAIL:
                    raise SdError("CMD17 LBA %d: CMD = %08x" % (lba, st))
                return c.fifo_read(R_FIFOA, 128)
            except SdError:
                if t == tries - 1:
                    raise
                time.sleep(0.05)

    def write_block(self, lba, data):
        assert len(data) == 512
        c = self.c
        c.wr(R_CMD, 0x80)
        c.fifo_write(R_FIFOA, data)
        st, _ = c.command(CMDB + 24 + R1 + ACK + WRITE + MEM, self.addr(lba))
        if st & (FAIL | 0x00400000):
            raise SdError("CMD24 LBA %d: CMD = %08x" % (lba, st))


def describe(card):
    cid = card.cid
    print("CID  %s" % cid.hex(" ", 2))
    print("     MID %02X, OEM %s, product %s, rev %d.%d, serial %08X" % (
        cid[0], cid[1:3].decode("ascii", "replace"), cid[3:8].decode("ascii", "replace"), cid[8] >> 4, cid[8] & 15, struct.unpack(">I", cid[9:13])[0]))
    print("CSD  %s" % card.csd.hex(" ", 2))
    cap = card.capacity()
    print("RCA  %04X   OCR %08X (%s)   bus width %d" % (card.rca, card.ocr, "block addressed (SDHC/SDXC)" if card.hc else "byte addressed (SDSC)", 4 if card.width4 else 1))
    print("capacity %d bytes = %d blocks (%.2f MB)" % (cap, cap // 512, cap / 1e6))


def open_card(args):
    link = Link.open(args.dev)
    ctl = Controller(link)
    ctl.max_words = args.words
    return Card(ctl, args.divider, not args.one_bit).init()


def cmd_id(args):
    link = Link.open(args.dev)
    magic, ver = Controller(link).id()
    print("%s version %d" % (magic, ver))
    return 0 if magic == "SDS1" else 1


def cmd_info(args):
    describe(open_card(args))
    return 0


def read_range(card, start, count, f, progress=True):
    t0 = time.time()
    for i in range(0, count, 64):
        n = min(64, count - i)
        for blk in card.read_blocks(start + i, n, agree=True):          # two streams, a voted read only where they differ
            f.write(blk)
        if progress:
            el = time.time() - t0
            print("\r%d / %d blocks  %.1f KB/s  " % (i + n, count, (i + n) * 0.5 / el), end="", file=sys.stderr, flush=True)
    if progress:
        print(file=sys.stderr)


def cmd_read(args):
    card = open_card(args)
    with open(args.file, "wb") as f:
        read_range(card, args.lba, args.count, f)
    return 0


def cmd_dump(args):
    card = open_card(args)
    total = card.capacity() // 512
    start = args.start
    count = args.count if args.count is not None else total - start
    done = 0
    mode = "wb"
    if os.path.exists(args.file) and args.resume:
        done = os.path.getsize(args.file) // 512
        mode = "r+b"
    with open(args.file, mode) as f:
        f.seek(done * 512)
        read_range(card, start + done, count - done, f)
    return 0


def cmd_write(args):
    if not args.yes_write:
        print("write changes the card: add --yes-write", file=sys.stderr)
        return 2
    data = open(args.file, "rb").read()
    data += bytes(-len(data) % 512)
    card = open_card(args)
    n = len(data) // 512
    for i0 in range(0, n, 64):
        m = min(64, n - i0)
        for i in range(i0, i0 + m):
            card.write_block(args.lba + i, data[i * 512:(i + 1) * 512])
        got = card.read_blocks(args.lba + i0, m)                # one CMD18 stream for the verify of the batch
        for j in range(m):
            want = data[(i0 + j) * 512:(i0 + j + 1) * 512]
            if got[j] != want and not card.matches(args.lba + i0 + j, want):
                raise SdError("verify failed at block %d" % (args.lba + i0 + j))
        print("\r%d / %d blocks written and verified" % (i0 + m, n), end="", file=sys.stderr, flush=True)
    print(file=sys.stderr)
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dev", required=True, help="the PTY of channel 2 of cpu11_mux.py (DIR/ch2)")
    ap.add_argument("--words", type=int, default=MAX_WORDS, help="words per FIFO frame: 15 (the 64 byte FIFO of the channel), 63 with MUX_FIFO_AW = 9")
    ap.add_argument("--divider", type=int, default=2, help="the SD clock divider of the transfers (2 = fastest; 100 MHz clock)")
    ap.add_argument("--one-bit", action="store_true", help="stay in the 1-bit mode")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("id")
    sub.add_parser("info")
    r = sub.add_parser("read")
    r.add_argument("lba", type=lambda s: int(s, 0))
    r.add_argument("count", type=lambda s: int(s, 0))
    r.add_argument("file")
    d = sub.add_parser("dump")
    d.add_argument("file")
    d.add_argument("--start", type=lambda s: int(s, 0), default=0)
    d.add_argument("--count", type=lambda s: int(s, 0), default=None)
    d.add_argument("--resume", action="store_true", help="continue a partial FILE")
    w = sub.add_parser("write")
    w.add_argument("lba", type=lambda s: int(s, 0))
    w.add_argument("file")
    w.add_argument("--yes-write", action="store_true")
    args = ap.parse_args(argv)
    try:
        return {"id": cmd_id, "info": cmd_info, "read": cmd_read, "dump": cmd_dump, "write": cmd_write}[args.cmd](args)
    except SdError as e:
        print("sdsrv: %s" % e, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
