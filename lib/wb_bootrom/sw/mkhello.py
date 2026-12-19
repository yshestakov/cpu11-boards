#!/usr/bin/env python3
"""mkhello - assembles hello.s (PDP-11 binutils) at 0400 and writes the tape hello.lda and hello.lda.hex (one byte per line, for $readmemh).
The tape has a short leader and no trailer: the absolute loader reads exactly the bytes of the tape, so the test benches can count them."""
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import lda                                                                     # noqa: E402

out = sys.argv[1] if len(sys.argv) > 1 else HERE
with tempfile.TemporaryDirectory() as t:
    subprocess.run(["pdp11-aout-as", "-o", t + "/h.o", os.path.join(HERE, "hello.s")], check=True)
    subprocess.run(["pdp11-aout-ld", "-Ttext", "0x100", "-o", t + "/h.out", t + "/h.o"], check=True)
    subprocess.run(["pdp11-aout-objcopy", "-O", "binary", t + "/h.out", t + "/h.bin"], check=True)
    prog = open(t + "/h.bin", "rb").read()
tape = lda.tape([(0o400, prog)], start=0o400, leader=16, trailer=0)
open(os.path.join(out, "hello.lda"), "wb").write(tape)
with open(os.path.join(out, "hello.lda.hex"), "w") as f:
    f.write("".join("%02X\n" % b for b in tape))
print("hello.lda: %d bytes (program %d bytes at 0400)" % (len(tape), len(prog)))
