#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""verify_sdt.py CARD [ORIGINAL]: check the card image after rt11/test/SDT.MAC (made by make_card.py as in sd_test.sh): the word j of block b is b * 257 + 3 * j in
SD0 blocks 5..68 and 100 (100 words, the rest zero) and SD1 block 3; with ORIGINAL (the card before the run) every other block must be unchanged."""
import struct, sys
card = sys.argv[1]
f = open(card, 'rb')
def blk(lba):
    f.seek(lba * 512); return list(struct.unpack("<256H", f.read(512)))
def pat(b):
    return [(b * 257 + 3 * j) & 0xFFFF for j in range(256)]
A, B = 0x18C0, 0x20C0
bad = 0
for b in range(5, 69):
    if blk(A + b) != pat(b):
        bad += 1; print('A block', b, 'differs')
w = blk(A + 100); p = pat(100)
if w[:100] != p[:100] or any(w[100:]): print('partial block 100 wrong'); bad += 1
if blk(B + 3) != pat(3): print('B block 3 wrong'); bad += 1
fill = blk(A + 3)
if fill[0] != 0o4001: print('A block 3 changed'); bad += 1
if len(sys.argv) > 2:
    o = open(sys.argv[2], 'rb'); f.seek(0)
    allowed = {A + b for b in range(5, 69)} | {A + 100, B + 3}
    lba = 0
    while True:
        x = f.read(512 * 128); y = o.read(512 * 128)
        if not x: break
        if x != y:
            for i in range(128):
                if x[i*512:(i+1)*512] != y[i*512:(i+1)*512] and lba + i not in allowed:
                    print('unexpected change at LBA', hex(lba + i)); bad += 1
        lba += 128
print('verify:', 'OK' if not bad else 'FAILED (%d)' % bad)
sys.exit(1 if bad else 0)
