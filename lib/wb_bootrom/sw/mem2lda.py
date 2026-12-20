#!/usr/bin/env python3
"""mem2lda - a RAM image in the srecord style of lib/soc/tst/*.mem ("@word-address" records followed by 16-bit hex words) to an absolute
loader tape (.lda), for the boot ROM (docs/bootrom.md).

  mem2lda.py IMAGE.mem OUT.lda [--start 01622] [--to 024006] [--chunk 248] [--leader 16]

The tape covers the addresses 0 .. --to (the highest non-zero byte of the image if not given), zeros included: a program may rely on
zero RAM, and the DDR3 is not initialised. --start is the start address of the program, default: how the image starts at address 0:
a PC/PSW pair there (vm2, vm3, lsi, am4, f11): the PC; `JMP @#addr` (vm1: 000137): addr; `JMP offset(PC)` (t11: 000167): 4 + offset.
The loader of the boot ROM jumps to it.

--patch ADDR=WORD (octal, ADDR a byte address, repeatable) changes a word of the image before the tape is made; the t11 tape
uses it, see docs/bootrom.md. The tape has no trailer: the loader reads
exactly the bytes of the tape, which cpu11_mux.py --lda-repeat relies on.
"""
import argparse
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import lda                                                                     # noqa: E402


def read_image(path):
    words = {}
    for line in open(path):
        m = re.match(r"\s*@([0-9A-Fa-f]+)\s+(.*)", line)
        if m:
            a = int(m.group(1), 16)
            for w in m.group(2).split():
                words[a] = int(w, 16)
                a += 1
    return words


def start_address(words):
    """The start address of an image that starts at address 0 (see the docstring)."""
    w0 = words.get(0, 0)
    if w0 == 0o137:
        return words.get(1, 0)
    if w0 == 0o167:
        return (4 + words.get(1, 0)) & 0xFFFF
    return w0


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("image")
    ap.add_argument("out")
    ap.add_argument("--start", type=lambda s: int(s, 8), help="start address, octal (default: from the start of the image at address 0)")
    ap.add_argument("--to", type=lambda s: int(s, 8), help="the last address of the tape, octal (default: the highest non-zero byte)")
    ap.add_argument("--patch", action="append", default=[], metavar="ADDR=WORD", help="octal: change the word at the byte address ADDR (even) to WORD")
    ap.add_argument("--chunk", type=int, default=248, help="data bytes of a block")
    ap.add_argument("--leader", type=int, default=16)
    a = ap.parse_args(argv)
    words = read_image(a.image)
    for p in a.patch:
        addr, val = (int(x, 8) for x in p.split("="))
        assert addr % 2 == 0, "the address of a patch must be even"
        words[addr // 2] = val
    data = bytearray()
    for i in range(max(words) + 1):
        data += (words.get(i, 0) & 0xFFFF).to_bytes(2, "little")
    last = max(i for i, b in enumerate(data) if b) if any(data) else 0
    end = (a.to if a.to is not None else last) + 1
    if end & 1:
        end += 1
    data = bytes(data[:end])
    start = a.start if a.start is not None else start_address(words)
    tape = lda.tape([(0, data)], start=start, leader=a.leader, chunk=a.chunk, trailer=0)
    with open(a.out, "wb") as f:
        f.write(tape)
    print("%s: %d bytes of tape, %d bytes of program (0 .. %o), start %o" % (a.out, len(tape), len(data), len(data) - 1, start))


if __name__ == "__main__":
    main()
