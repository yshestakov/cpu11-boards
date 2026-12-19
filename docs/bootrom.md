# The boot ROM (`wb_bootrom`) and the absolute loader

A small read-only slave of the SoC, **at 0173000** (flat address 17773000, the I/O page), with an **absolute loader for `.lda` tapes**. The CPU starts from it
after a reset, the loader reads the tape from the PC11 reader (channel 1 of the [link](uart-mux.md): the host serves a file, see [bootloader.md](bootloader.md))
and starts the program on it. So a program can be loaded into **any RAM, also one that is empty at the start** (the DDR3, see [ddr3.md](ddr3.md)), and no
self-modifying bootstrap has to live in the RAM.

```mermaid
flowchart LR
    TAPE["tape file (.lda)<br/>cpu11_mux.py run --lda FILE"] -- "channel 1" --> RDR["wb_pc11r<br/>PRS 177550"]
    RDR <--> CPU["PDP-11 CPU<br/>starts at 0173000"]
    ROM["wb_bootrom<br/>17773000, 512 bytes"] --> CPU
    CPU -- "stores the blocks" --> RAM["RAM / DDR3"]
```

## Status

Written and simulated; **not yet on a board**. The simulations of all seven CPUs start from the ROM, load the tape and run the program, and again after a reset over the
link (`sim_bootrom_<cpu>` of `lib/soc/wb_soc.core`). The loader itself is tested in SIMH (`lib/wb_bootrom/sw/test_absldr.py`). The tape source is the host (channel 1) only.

## The ROM (`lib/wb_bootrom`)

| Item | |
|------|-|
| module | `wb_bootrom`: Wishbone slave, `2**ROM_AW` words (`ROM_AW = 8`: 256 words = 512 bytes), image from `ROMF` (`$readmemh`, one 16-bit hex word per line) |
| access | read-only; a write is acknowledged and ignored; the acknowledge comes on the first clock after the strobe |
| content | `0173000..0173313` the loader (204 bytes, `sw/absldr.s`); `0173400`: the word pair PC = 0173000, PSW = 0340 (for the vm2, see below); the rest is zero |
| in `wb_soc` | parameters `BOOT_ROM` (0/1), `BOOT_ROM_AW`, `BOOT_ROMF`, `BOOT_ROM_BASE` (17773000); input `ext_bootrom`: 1 - the CPU is started from the ROM and `ext_una` / `ext_boot` are ignored |
| QA7 | `QA7_BOOT_ROM=1` (the define of `qa7_top.v`, the CPU starts from the ROM); the DE0 and the Nano 20K tops tie `ext_bootrom` to 0 |

`wb_bootrom` is also the place to put more behind this window later, for example a mailbox RAM shared with an I/O co-processor that emulates disks; the CPU side would not change.

## How each CPU is started from 0173000

The adapters (`cpu_adapt_*`) export the start configuration as constants, `rom_start_o` (the `start_i` word) and `rom_boot_o` (the `boot_i` mode), and `wb_soc` uses them
instead of `ext_una` / `ext_boot` when `ext_bootrom` is 1. Found in simulation (the first bus cycles of every CPU were traced):

| CPU | Start | `rom_start_o` | `rom_boot_o` | Note |
|-----|-------|---------------|--------------|------|
| vm1 | executes at the address in the high byte of register 177716 | `F600` | - | 0xF6 is 0173000 |
| vm2 | **reads PC and PSW** from the start address (a pair, as a vector), it does not execute there | `F700` | - | start address 0173400: the pair PC = 0173000, PSW = 0340 is in the ROM there. With 0173000 the vm2 took the first instruction word of the loader as its PC |
| vm3 | boot mode, `vm_bsel = ~boot_i[1]` | 0 | `01` | 00 also works |
| lsi, am4, f11 | boot mode | 0 (f11: `0100`, the 173000 selector bit) | `01` | **mode 00 does not start these CPUs**, although the adapters' header comments said "00/01" |
| t11 | BSEL pins, `start_i[2:0]` = 110 | `0006` | - | |

## The loader (`lib/wb_bootrom/sw/absldr.s`)

It reads the DEC absolute format:

```
001 000  count(2)  address(2)  data (count - 6 bytes)  checksum        the bytes of a block add up to 0 (mod 256)
```

- A block with no data (`count = 6`) is the end: its address is the **start address**; an even one is jumped to, an **odd one stops the CPU with HALT** (no autostart).
- A **checksum error** stops with HALT as well. Zero bytes between the blocks (the leader) are skipped, a `001` that is not followed by `000` is skipped.
- It **does not modify itself, uses no stack** (the SP is not set at the start of a CPU), no memory and no absolute address but the reader (`PRS = 177550`): the code
  is position independent and can run from any ROM or RAM. R5 is the PRS, R4 the checksum, R1 the address, R2 the count, R0 the byte.
- A byte is read with `INC @PRS` (start), `TSTB @PRS` (wait for done) and `MOVB PRB`, as the bootstrap loader of [bootloader.md](bootloader.md) does. The PC11 of the SoC pulls one tape byte per request over the link.
- A loaded program that is larger than the window of the CPU or at an address the RAM does not have is simply stored where the tape says; the loader has no range check.

Build, tape and tests (the PDP-11 binutils `pdp11-aout-*` of the docker image; SIMH `pdp11` for the tests):

```sh
lib/wb_bootrom/sw/build.sh            # absldr.bin and absldr.mem (the ROM image, 256 words)
lib/wb_bootrom/sw/mkhello.py          # hello.lda, hello.lda.hex: the test tape (a program that prints LOADED CR LF @), no trailer
python3 lib/wb_bootrom/sw/lda.py x.lda  # lists the blocks and the start address of a tape
.venv/bin/python -m unittest lib.wb_bootrom.sw.test_absldr      # the loader in SIMH
```

`lda.py` writes and reads the format; **the format is cross-checked against SIMH's own `LOAD` command**, an independent implementation (a test of `test_absldr.py`). Notes on tools:
`ld` takes `-Ttext` in hex (`0x100` is 0400); SIMH must be run with stdin closed (`< /dev/null`), it waits for the console input of an open pipe
(also described in the `simh-pdp11` skill).

A tape of your own: any `.lda` from `LINK/LDA` (RT-11), `pclink11 /LDA` or `lda.py`. To use a program that has to start at an odd address (no autostart), the loader stops: start it by hand from ODT.

## Simulation

```sh
fusesoc --config fusesoc.conf run --target=sim_bootrom_vm2 yshestakov:wb:wb_soc     # also vm1 vm3 lsi am4 f11 t11
```

The test bench is `wb_soc_boot_tb.v` with `WB_SOC_BOOTROM`: the host answers every request token of the reader with the next byte of `hello.lda`, the program prints
`LOADED` and `@`; then the PDP-11 is reset over the link (`ESC FE`) and has to do it again. It checks the text, one token per tape byte, no drops and no framing errors.
The vm1, vm3 and t11 runs take the longest (minutes).

## Not done

- A QA7 target that boots from the ROM (`QA7_BOOT_ROM=1`) and the check on the board; the DDR3 targets could then start with a **small cache and no preload** (the loader fills the DDR3), see the open item in [ddr3.md](ddr3.md).
- Other tape sources behind the reader: a tape ROM in the bitstream (no host at all), the SPI flash; a strap or key to select the source. A key to select "run the ROM" or "start at 0 and keep the memory" for warm resets.
- The disk emulation co-processor behind `wb_bootrom`.
