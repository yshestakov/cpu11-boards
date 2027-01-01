#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""mksf - flash images for the tests of absldr_sf (docs/flashboot.md): the magic 'S' 'F' and the .lda tape, one byte per line (hex) for $readmemh of the flash model.
   mksf.py ok|blank|badmagic|badsum|badsumlate  IN.lda  OUT.hex
   ok          magic + tape
   blank       FF (the model fills the rest with FF)
   badmagic    'X' 'F' + tape
   badsum      magic + tape with one data byte of the first block changed (the checksum of the block fails, the loader goes to the paper tape)
   badsumlate  the same in the end block (after the data were loaded)
"""
import sys

kind, src, dst = sys.argv[1:4]
tape = bytearray(open(src, "rb").read())
if kind == "ok":
    img = b"SF" + tape
elif kind == "blank":
    img = b"\xff"
elif kind == "badmagic":
    img = b"XF" + tape
elif kind in ("badsum", "badsumlate"):
    t = bytearray(tape)
    i = t.index(b"\x01\x00")                      # the first block: 001 000 count(2) address(2) data...
    if kind == "badsum":
        t[i + 6] ^= 0x01
    else:
        j = t.index(b"\x01\x00", i + 2)           # the end block
        t[j + 6] ^= 0x01                          # its checksum byte
    img = b"SF" + bytes(t)
else:
    raise SystemExit("unknown kind " + kind)
open(dst, "w").write("".join("%02X\n" % b for b in img))
