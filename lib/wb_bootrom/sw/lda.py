#!/usr/bin/env python3
"""lda - the DEC absolute loader tape format (.lda), writer and reader.

A block:  001 000  count(2, little endian, 6 + the data bytes)  address(2)  data  checksum
The sum of all the bytes of a block (the checksum included) is 0 modulo 256.
The last block has no data (count = 6), its address is the start address (odd - no autostart).
Zero bytes (a leader) may be between the blocks.
"""
import sys


def block(addr, data):
    body = bytes([1, 0]) + (6 + len(data)).to_bytes(2, "little") + addr.to_bytes(2, "little") + bytes(data)
    return body + bytes([(-sum(body)) & 0xFF])


def tape(segments, start=1, leader=64, chunk=128, trailer=None):
    """segments: [(address, bytes)], start: the start address (1 - none), trailer: zeros after the end block (default as the leader). Returns the bytes of the tape."""
    out = bytearray(leader)
    for addr, data in segments:
        for i in range(0, len(data), chunk):
            out += block(addr + i, data[i:i + chunk])
            out += bytes(2)                                     # zeros between the blocks
    out += block(start, b"")
    out += bytes(leader if trailer is None else trailer)       # the loader does not read past the end block: a trailer is for a reader that does
    return bytes(out)


def parse(data):
    """The segments and the start address of a tape; ValueError on a damaged one (the loader's rules)."""
    segs, i, n = [], 0, len(data)
    while True:
        while i < n and data[i] != 1:
            i += 1
        if i + 6 > n:
            raise ValueError("no end block")
        if data[i + 1] != 0:
            i += 1
            continue
        count = int.from_bytes(data[i + 2:i + 4], "little")
        addr = int.from_bytes(data[i + 4:i + 6], "little")
        if i + count + 1 > n:
            raise ValueError("a block is cut")
        if sum(data[i:i + count + 1]) & 0xFF:
            raise ValueError("checksum error at byte %d" % i)
        if count == 6:
            return segs, addr
        segs.append((addr, bytes(data[i + 6:i + count])))
        i += count + 1


if __name__ == "__main__":
    segs, start = parse(open(sys.argv[1], "rb").read())
    for a, d in segs:
        print("%06o  %d bytes" % (a, len(d)))
    print("start %06o%s" % (start, " (none)" if start & 1 else ""))
