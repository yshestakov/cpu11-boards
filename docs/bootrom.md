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
| Nano 9K | `NANO9K_BOOT_ROM=1` (`nano9k_top.v`; `READER` on channel 1 with `NANO9K_READER_FIFO_AW=5`): the targets `<cpu>_psram_sd_rom_22_5`, the PSRAM has no image, see [sdcard.md](sdcard.md#4-the-test-programs) |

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
# program the FPGA, then the bridge serves the tape (the reader rewinds it after every reset); the first load needs a reset, board_rom_pi_test.py does it
.venv/bin/python tools/cpu11_mux.py run /dev/ttyUSB0 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid --lda lib/soc/tst/pi_f11.lda
.venv/bin/python tools/board_rom_pi_test.py --pidfile /tmp/cpu11.pid --pi-digits 50     # resets, times the load, types 0 and the digits, checks PI
.venv/bin/python tools/cpu11_panel.py --link-dir /tmp/cpu11 info
.venv/bin/python tools/cpu11_panel.py --link-dir /tmp/cpu11 stats
```

Measured (2026-12-19): 3 resets in a row (warm, power, warm), each loads the whole tape and the PI program then runs correctly (the tool compares the first 50 digits, the reference it has).

| Item | Result |
|------|--------|
| time from the reset to the banner (the tape loaded), one byte per round trip | **9.4 s** for 10,647 bytes, about 0.9 ms per byte: one request token and one answer for every byte, through the Python bridge (with the read-ahead FIFO, below: 0.65 s) |
| `cpu11_panel.py info` | `board qa7, CPU f11, system clock 100 MHz, 8 LEDs, 6 keys` and `memory DDR3 256 MB, window 2 MB` |
| `cpu11_panel.py stats`, one reset + load + a 50 digit PI run (the difference of the counters) | 5.43 M accesses, **270 misses**, **264 write-backs**, 0 slow; the hit rate is 100.00 % because the PI program loops in 8 KB |
| longest access since the configuration | 55 clocks = 550 ns (the f11 timer allows 640 ns; with the grant it would not matter) |

**The miss counts and the load time, explained** (measured 2026-12-19 with a cold cache right after the configuration, then a warm one, the counters read through the panel):

| Load | Time | Misses | Write-backs | Bytes on the link during the load |
|------|------|--------|-------------|-----------------------------------|
| first after the configuration (cold cache) | 9.5 s | **672** | 160 | bridge read 10,762, wrote 10,891 |
| second (warm cache) | 9.3 s | **258** | 258 | bridge read 10,758, wrote 10,891 |

- **The misses.** The tape is 10,246 bytes = 640 lines of 16 bytes; the cache has 512 lines, direct mapped. Cold: every line is new, 640 misses, plus about 30 of the program that runs afterwards (672); lines 512 to 639 evict the lines 0 to 127
  that were written first, 128 write-backs, plus about 30 (160). Warm (the reset does not clear the cache, the DDR3 bridge is not reset by the CPU): the cache holds the lines of the previous load, indexes 0 to 127 hold lines 512 to 639, the others
  hold the same lines 128 to 511, which the new load writes with the same tags, so they hit. Only the lines 0 to 127 and 512 to 639 conflict: 256 misses and 256 write-backs, plus 2 (258). The earlier figure of 270 was this plus a PI run. Nothing is wrong.
- **The link is not saturated and nothing unwanted is on it.** 21,650 bytes crossed the link in 9.4 s, 2.3 kB/s of the 92 kB/s that 925,000 baud carries: 2.5 %. The panel channel sent 26 bytes in the whole load (LED changes). The cache counters
  are never sent on their own, only as an answer to a request (the host side polls them once a second while `cpu11_panel.py serve` runs, not otherwise).
- **The 9.4 s is the round trip of one byte.** The PC11 pulls the tape byte by byte: the FPGA sends a request token, waits for the answer, reads it, sends the next token. The mean is 0.88 ms per byte, which is what a USB-UART
  of this kind (the CP210x, full speed USB, frames of 1 ms) and the Python bridge add for a token going up and an answer coming down. That it is the latency and not the traffic is inferred from the figures above; the split
  between the USB frames and the Python code was not measured.

## The read-ahead FIFO of the reader (`wb_pc11r`, `FIFO_AW`)

Added after the measurement above. With `FIFO_AW = 5` (`wb_soc` `READER_FIFO_AW`, `QA7_READER_FIFO_AW`) the reader has a **FIFO of 32 bytes** and asks for batches of **16 tokens** whenever 16 places are free
(outstanding tokens plus bytes in the FIFO never exceed the FIFO, so nothing is lost and nothing needs flow control). The host protocol is the old one (one answer byte per token, in order; `cpu11_mux.py` already answered several tokens at once)
with one addition, the token **`02` rewinds the tape**. After every reset (and after the configuration) the reader forgets everything, sends `02`, then waits for **50 ms (`READER_QUIET_US`) without a byte from the host**,
dropping what arrives meanwhile, and only then asks for the tape. The host answers the tokens that came before the `02` first, in order, so the old answers are over before the silence can begin.

A first version counted the answers that were still expected and dropped that many after a reset. **That deadlocked on the board**: the tokens sent after the configuration were never answered, because the bridge was not running yet,
so after the next reset the first 32 real answers were thrown away as "old". Tokens that nobody answers are normal (no host connected, a bridge that is restarted); the silence rule has no counts that can go wrong. The testbench has this case
(`wb_pc11r_fifo_tb.v`, "tokens that nobody answered").

| Load of `pi_f11.lda` (10,647 bytes), `f11_ddr3_rom` | one byte per round trip | read-ahead FIFO of 32 bytes |
|------|------|------|
| reset to the banner | 9.4 s | **0.65 s** (0.5 to 0.7 s in 4 loads in a row, warm and power reset) |
| misses, cold / warm cache | 672 / 258 | 672 / 258 (the same: the link has nothing to do with them) |
| WNS / WHS of the build | +0.202 / +0.018 ns | +0.087 / +0.012 ns |

About 50 ms of the 0.65 s is the silence; the rest is 32 bytes per round trip of the link (about 17 kB/s). A larger FIFO (`FIFO_AW = 6`, batches of 32) or a shorter silence would shorten it; the channel FIFO of `wb_uart_mux` has 64 bytes and
drops what does not fit, which limits the tokens that can be sent back to back. A first build of the read-ahead failed timing at 100 MHz (WNS -1.38 ns, a chain of carries from the counters into the batch decision);
the decision uses the registered counters now. Tests: `wb_pc11r_fifo_tb.v` (throughput, resets with tokens in flight, a stray byte, lost tokens), `sim_bootrom_vm2_fifo` and `sim_bootrom_f11_fifo` (the SoC), the bridge tests
(`ReadAheadTapeTest`: the rewind token, an optional `--lda-blank` that answers zeros after the end of the tape).

## The CPUs on the QA7 started from the boot ROM

One target per CPU, `<cpu>_ddr3_rom`: the clock and the window of the DDR3 target of that CPU (`<cpu>_ddr3`), no preload, an 8 KB cache, the grant, the boot ROM, the reader with the
read-ahead FIFO. The tape is the test program of the CPU made from its image by `mem2lda.py` (`lib/soc/tst/pi_<cpu>.lda`; the t11 has no PI program, `t11.lda` is its test program). Every row was run on the board
with `tools/board_rom_pi_test.py` (4 loads in a row, warm and power resets alternating, the bridge started with `--lda TAPE`; the program must run right after every load) and `cpu11_panel.py info` / `stats`.

| CPU | Target, clock, window | Tape | WNS / WHS | Load (reset to the banner) | Result |
|-----|-----------------------|------|-----------|----------------------------|--------|
| f11 | `f11_ddr3_rom`, 100 MHz, 2 MB | `pi_f11.lda`, 10,647 bytes | +0.087 / +0.012 ns | 0.5 to 0.7 s | PI correct, 4 of 4 loads |
| vm1 | `vm1_ddr3_rom`, 100 MHz, 64 KB | `pi_vm1.lda`, 11,235 bytes (the image starts with JMP @#01622) | +0.618 / +0.033 ns | 0.5 to 0.7 s | PI correct, 4 of 4 loads; panel: DDR3 256 MB, window 64 KB |
| vm2 | `vm2_ddr3_rom`, 100 MHz, 64 KB (strategy NetDelay_low) | `pi_vm2.lda`, 10,647 bytes (PC/PSW pair at 0, start 01622) | +0.014 / +0.018 ns | 0.6 s | PI correct, 4 of 4 loads; longest access 510 ns = the 51 clock timer of the vm2, no error (the grant) |
| vm3 | `vm3_ddr3_rom`, 50 MHz, 2 MB | `pi_vm3.lda`, 10,647 bytes (PC/PSW pair at 0, start 01622) | +0.710 / +0.015 ns | 0.6 s | PI correct, 4 of 4 loads; panel: DDR3 256 MB, window 2 MB |
| lsi | `lsi_ddr3_rom`, 50 MHz, 64 KB | `pi_lsi.lda`, 10,647 bytes (PC/PSW pair at 0, start 01622) | +0.906 / +0.016 ns | 0.6 s | PI correct, 4 of 4 loads; boot mode 01 starts it from 0173000 (mode 00 does not) |
| am4 | `am4_ddr3_rom`, 50 MHz, 64 KB | `pi_am4.lda`, 10,661 bytes (PC/PSW pair at 0, start 01622) | +0.906 / +0.009 ns | 0.6 s | PI correct, 4 of 4 loads; boot mode 01 as the lsi |
| t11 | `t11_ddr3_rom`, 50 MHz, 64 KB | `t11.lda`, 17,010 bytes: the t11 test program zero filled to 16 KB, **its HALT test skipped**, start 01600 (see below) | +0.906 / +0.020 ns | 0.9 s | both messages and the echo of all 256 byte values, 4 of 4 loads |

**The t11 and its HALT test.** The t11 test program (`deps/cpu11/t11/tst/test.mac`) ends its interrupt test with a HALT test: it asserts the halt pin through `IREQ`, executes `HALT` and expects the CPU to re-enter at address 4
(a `JMP @#8$` is planted at 4 and 6), because the T-11 enters its halt sequence at the start address selected by the `BSEL` pins plus 4, and the program is written for the start at address 0 (`BSEL` = 101). Started from the boot ROM the
`BSEL` address is 0173000, the halt sequence enters at 0173004, which is inside the loader, and the loader waits for more tape: the console shows `Interrupt test...` and nothing else. Found by bisecting with patched tapes on the board:
without the whole interrupt test the program ran (banner and echo), with the test cut off just before the HALT test it ran too. The tape `t11.lda` therefore has **that one test skipped** (`mem2lda.py --to 37777 --patch 3042=207`, `RTS PC` at the
start of the HALT test); everything else of the program, including all the interrupt tests, runs as written. It is a property of the test program and of the T-11, not of the boot ROM.

## Not done

- The other QA7 CPUs as `*_rom` targets (only the f11 was run on the board), and a DDR3 target with a 2 KB cache and the loader for the 16-bit CPUs (see [ddr3.md](ddr3.md)).
- Other tape sources behind the reader: a tape ROM in the bitstream (no host at all), the SPI flash; a strap or key to select the source. A key to select "run the ROM" or "start at 0 and keep the memory" for warm resets.
- The disk emulation co-processor behind `wb_bootrom`.

## Summary

| Question | Answer |
|----------|--------|
| What | `wb_bootrom` at 0173000: a read-only slave with `absldr.s`, an absolute loader for `.lda` tapes that does not modify itself; the CPU starts from it after a reset (`rom_start_o`, `rom_boot_o` of the adapters) |
| Result | the QA7 (all seven CPUs, four loads in a row each), the DE0 and the Tang Nano 9K start from it; a tape of 10 KB loads in 0.65 s with the read-ahead FIFO of the reader instead of 9.4 s |
| Not done | a ROM image in the SPI flash ([spiflash.md](spiflash.md)); a boot ROM that also boots RT-11 from the card (the tape `sdboot` does it) |
