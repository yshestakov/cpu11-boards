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

**On the QA7 board** with the f11 and the DDR3 (`f11_ddr3_rom`, below). Simulated for all seven CPUs: the simulations start from the ROM, load the tape and run the program, and again after a reset over the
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

## On the QA7: the f11 with the DDR3, the PI program loaded from a tape

Target `f11_ddr3_rom`: the f11 at 100 MHz, the DDR3 as RAM with the grant (`QA7_MEM_GNT`, [ddr3.md](ddr3.md)), the boot ROM (`QA7_BOOT_ROM=1`), the reader on channel 1,
**no preload**: the cache has 512 lines (8 KB) and the DDR3 is empty after the power-up, the program arrives only through the loader. WNS +0.202 ns, WHS +0.018 ns.
The tape is `lib/soc/tst/pi_f11.lda`, made from the PI image of the f11 by `mem2lda.py` (10,646 bytes of program from 0 to 024005, zeros included because the DDR3 is not initialised, start 01622, 10,647 bytes of tape).

```sh
# program the FPGA, then the bridge serves the tape; --lda-repeat starts it again after every load, --reset warm makes the PDP-11 load it now
.venv/bin/python tools/cpu11_mux.py run /dev/ttyUSB0 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid --lda lib/soc/tst/pi_f11.lda --lda-repeat --reset warm
.venv/bin/python tools/board_rom_pi_test.py --pidfile /tmp/cpu11.pid --pi-digits 50     # resets, times the load, types 0 and the digits, checks PI
.venv/bin/python tools/cpu11_panel.py --link-dir /tmp/cpu11 info
.venv/bin/python tools/cpu11_panel.py --link-dir /tmp/cpu11 stats
```

Measured (2026-12-19): 3 resets in a row (warm, power, warm), each loads the whole tape and the PI program then runs correctly (the tool compares the first 50 digits, the reference it has).

| Item | Result |
|------|--------|
| time from the reset to the banner (the tape loaded) | **9.4 s** for 10,647 bytes, about 0.9 ms per byte: one request token and one answer for every byte, through the Python bridge |
| `cpu11_panel.py info` | `board qa7, CPU f11, system clock 100 MHz, 8 LEDs, 6 keys` and `memory DDR3 256 MB, window 2 MB` |
| `cpu11_panel.py stats`, one reset + load + a 50 digit PI run (the difference of the counters) | 5.43 M accesses, **270 misses**, **264 write-backs**, 0 slow; the hit rate is 100.00 % because the PI program loops in 8 KB |
| longest access since the configuration | 55 clocks = 550 ns (the f11 timer allows 640 ns; with the grant it would not matter) |

Not understood: a load of 10 KB through an 8 KB write-allocate cache should allocate about 640 lines, the counters show 270 misses. The write counts may be per fill and not per line, or the loader's
writes may hit lines that are already there; not investigated. The load time is the speed of the host side, not of the DDR3 or the loader; a tape source in the FPGA would load in milliseconds (below).

## Not done

- The other QA7 CPUs as `*_rom` targets (only the f11 was run on the board), and a DDR3 target with a 2 KB cache and the loader for the 16-bit CPUs (see [ddr3.md](ddr3.md)).
- Other tape sources behind the reader: a tape ROM in the bitstream (no host at all), the SPI flash; a strap or key to select the source. A key to select "run the ROM" or "start at 0 and keep the memory" for warm resets.
- The disk emulation co-processor behind `wb_bootrom`.
