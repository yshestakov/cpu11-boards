#!/usr/bin/env python3
"""Build the files of the bootstrap loader test (run in this directory, needs the pdp11-aout binutils):

    boot_<cpu>.mem        RAM image with the loader for every CPU (tools/boot_loader.py)
    boot_test.tape.hex    bootstrap-format tape of boot_test.s (with the restore stub, so the loader can load again after a
                          reset) for the 16 KB machines, one hex byte per line
    boot_test.tape        the same as binary, for tools/cpu11_mux.py --lda
    boot_test32.tape(.hex) the same program for the 32 KB machines (vm3, f11), loader at 077744
    boot_test_wait.tape(.hex) the same for 16 KB but ending in WAIT instead of BR . (the t11 model can deadlock
                          in its start sequence if a reset catches it in a spinning loop, see docs/bootloader.md)
"""
import os
import subprocess
import sys
import tempfile

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, "..", "..", "..", "tools"))
import boot_loader as bl                                     # noqa: E402


def assemble(src, origin):
    with tempfile.TemporaryDirectory() as d:
        o, x, b = (os.path.join(d, n) for n in ("t.o", "t.out", "t.bin"))
        subprocess.check_call(["pdp11-aout-as", "-o", o, src])
        subprocess.check_call(["pdp11-aout-ld", "-Ttext", "0x%x" % origin, "-o", x, o])
        subprocess.check_call(["pdp11-aout-objcopy", "-O", "binary", x, b])
        with open(b, "rb") as f:
            return f.read()


def main():
    src = os.path.join(here, "boot_test.s")
    lay = bl.layout(16)
    code = assemble(src, lay["load"])                        # first pass: the size
    tape, origin = bl.bootstrap_tape(code, 16, leader=4)
    code2 = assemble(src, origin)                            # second pass: for the real address
    assert len(code2) == len(code), "the size depends on the address"
    tape, origin2 = bl.bootstrap_tape(code2, 16, leader=4)
    assert origin2 == origin
    mem, jump = bl.run_tape(tape, 16)
    assert jump == origin - len(bl.restore_stub(16)), "the final branch does not go to the restore stub"
    assert all(mem[origin + i] == code2[i] for i in range(len(code2))), "the tape model disagrees"
    with open(os.path.join(here, "boot_test.tape"), "wb") as f:
        f.write(tape)
    with open(os.path.join(here, "boot_test.tape.hex"), "w") as f:
        f.write("".join("%02x\n" % b for b in tape))
    # the same program ending in WAIT (for the t11)
    srcw = os.path.join(here, "boot_test_wait.s")
    codew = assemble(srcw, lay["load"])
    tapew, originw = bl.bootstrap_tape(codew, 16, leader=4)
    codew = assemble(srcw, originw)
    tapew, originw2 = bl.bootstrap_tape(codew, 16, leader=4)
    assert originw2 == originw and len(tapew) == len(tape)
    with open(os.path.join(here, "boot_test_wait.tape"), "wb") as f:
        f.write(tapew)
    with open(os.path.join(here, "boot_test_wait.tape.hex"), "w") as f:
        f.write("".join("%02x\n" % b for b in tapew))
    # the 32 KB layout: the same program, loaded just below the loader at the top of 32 KB
    code32 = assemble(src, bl.layout(32)["load"])
    tape32, origin32 = bl.bootstrap_tape(code32, 32, leader=4)
    code32 = assemble(src, origin32)
    tape32, origin32b = bl.bootstrap_tape(code32, 32, leader=4)
    assert origin32b == origin32 and len(tape32) == len(tape)
    mem32, jump32 = bl.run_tape(tape32, 32)
    assert jump32 == origin32 - len(bl.restore_stub(32)) and all(mem32[origin32 + i] == code32[i] for i in range(len(code32)))
    with open(os.path.join(here, "boot_test32.tape"), "wb") as f:
        f.write(tape32)
    with open(os.path.join(here, "boot_test32.tape.hex"), "w") as f:
        f.write("".join("%02x\n" % b for b in tape32))
    for cpu in bl.START:
        bl.write_vmem(os.path.join(here, "boot_%s.mem" % cpu), bl.mem_words(cpu))
    print("program %d bytes at %o, tape %d bytes" % (len(code2), origin, len(tape)))


if __name__ == "__main__":
    main()
