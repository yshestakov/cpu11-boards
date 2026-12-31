# Status and plan

**Revision of 2026-12-31.** Everything is verified in simulation (Icarus Verilog) or in software, and all seven CPUs have been run on the QA7, the DE0, the Tang Nano 20K and the Tang Nano 9K (per board in the table below and in the board documents); RT-11 boots from a microSD card on six CPUs of three boards.
This page is what is ported or written, what runs on which board, the plan and the known limits.

## What runs on which board

| Board | What is verified | Details |
|-------|------------------|---------|
| `boards/qa7` (QMTech XC7A35T, Vivado 2023.2) | **all seven CPUs** (vm1, vm2, vm3, lsi, am4, t11, f11) on the board: the link and the console (`<cpu>_mux`), with the debug module and GDB (`<cpu>_mux_dbg*`), the bootstrap loader (`vm2_boot`, `vm3_boot`, `am4_boot`, `f11_boot`, `t11_boot`), the clocks explored for every CPU (75 to 125 MHz), **the 256 MB DDR3 as RAM** (`*_ddr3*`, all seven), **the boot ROM** with the absolute loader and the read-ahead reader (`*_ddr3_rom`, all seven) | [board-qa7.md](board-qa7.md) (the clock table of the seven CPUs), [ddr3.md](ddr3.md), [bootrom.md](bootrom.md), [wb-dbg.md](wb-dbg.md), [gdb-port.md](gdb-port.md) |
| `boards/de0` (Terasic DE0, Cyclone III, Quartus II 13.0sp1) | per [board-de0.md](board-de0.md) (2026-12-19): all seven CPUs, each without and with `wb_dbg`, compiled, timed and tested on the board (link test, debug soak, GDB). Per [mem_ctrl.md](mem_ctrl.md) (2026-12-20): the 8 MB SDRAM as RAM through `wb_sdram_sdc` with a write-back cache, all seven CPUs started from the boot ROM with the PI tape (`<cpu>_sdram_rom`, the results are in that document) **Since 2026-12-25:** the microSD socket (`<cpu>_sdram_sd`), **RT-11 from a 64 GB card on six CPUs** (`<cpu>_sdram_sd_rom_cp`, the card at 12.5 MHz), the SoC at 66.7 to 110 MHz with the SD controller in its own clock and the SDRAM cache in the SoC clock (`wb_sdram_sdc_cc`) | [board-de0.md](board-de0.md), [mem_ctrl.md](mem_ctrl.md) |
| `boards/nano20k` (Sipeed Tang Nano 20K, Gowin GW2AR-18C) | per [board-nano20k.md](board-nano20k.md) (2026-12-19): the vm2 at 60.75 MHz, the other six CPUs pass the link test at their best clocks, all seven also with `wb_dbg`; per [mem_ctrl.md](mem_ctrl.md): the embedded SDRAM works through the OpenCores `mem_ctrl` (`wb_sdram`) and a PDP-11 runs from it (a path with the Gowin IP, `wb_sdram_gw`, is in the repository too) | [board-nano20k.md](board-nano20k.md), [mem_ctrl.md](mem_ctrl.md) |
| `boards/nano9k` (Sipeed Tang Nano 9K, Gowin GW1NR-9C) | the vm2 from the BSRAM; **all seven CPUs from the embedded PSRAM** (`lib/wb_psram`, 22.5 .. 49.5 MHz); the microSD slot with the register tapes on all seven CPUs and **RT-11 from the card on six**; the SPI flash probe | [board-nano9k.md](board-nano9k.md), [psram.md](psram.md), [sdcard.md](sdcard.md), [spiflash.md](spiflash.md) |

## Blocks

| Block | State | Notes |
|-------|-------|-------|
| `wb_rst` | ported, extended | identical to `wbc_rst` with the supervisor inputs low; request inputs `sup_rst_i`, `sup_pwr_i` added |
| `wb_uart`, `wb_vic` | ported | identical to `wbc_uart`, `wbc_vic` |
| `wb_uart_vc` | written | console channel with a byte-stream side, 115200 baud pacing |
| `wb_uart_mux` | written | up to 5 channels on the QA7 (console, reader, supervisor or echo, panel, debug), escape framing, reset commands |
| `wb_intercon`, `wb_mem`, `wb_gpio` | written | decoder with base and mask (now 6 slaves), inferred RAM, the two display registers of the old SoCs |
| `cpu_adapt_vm1`, `_vm2`, `_vm3`, `_lsi`, `_am4`, `_f11`, `_t11` | written, **all seven run in `wb_soc` and on the QA7** | console output identical to the old `wbc_<cpu>` SoCs; each adapter also exports the constants that make its CPU start from 0173000 (`rom_start_o`, `rom_boot_o`) |
| `wb_soc` | written, **all seven CPUs** | `MUX`, `PANEL`, `DEBUG`, `READER` (+ `READER_FIFO_AW`), `MEM_EXT` (the RAM outside: DDR3, SDRAM) with `MEM_GNT`, `BOOT_ROM`, the panel memory record and statistics |
| `wb_arb`, copy engine of `wb_sdio` (`COPY = 1`) | written, simulated, built for vm1 / vm2 / vm3 / lsi / am4 / f11 / t11 at 22.5 MHz (all meet 22.5 MHz; `sdcopy` and `sdcpuload` pass on the board on all seven); register tape `sdcopy` passes on the f11 board; `SD.SYS` `SDCPY` runs on the f11 board (boot, `COPY`, `DIFFERENCES`; `COPY *.* NL:` 4.1 s against 4.6 s); tape `sdcpuload` on the f11 board: CPU time left during a 16-sector stream 7.6 % with the CPU copy, 69.9 % with the engine | `wb_arb`: fixed-priority arbiter of `wb_soc` `DMA = 1` (`wb_arb_tb`, 7 mutations caught). Engine: FIFO to memory, registers 17777460 .. 17777472, `CPINT` = CSR bit 4 (`wb_sdcopy_tb`, 19 mutations caught); +295 .. +423 LUT, f11 and vm3 at 98 % CLS. [wb-sdcopy.md](wb-sdcopy.md) |
| `wb_pc11r` | written | PC11 reader at 177550 on channel 1; the request/answer protocol; **read-ahead FIFO** (`FIFO_AW`, 32 bytes, batches of 16 tokens, rewind token, 50 ms silence after a reset): a 10 KB tape loads in 0.65 s instead of 9.4 s |
| `wb_bootrom` | written, **on the QA7 for all seven CPUs** | read-only slave at 0173000 with `sw/absldr.s`, an absolute (.lda) loader that does not modify itself; [bootrom.md](bootrom.md) |
| `wb_spiflash` | written, simulated (74 commands, 10 of 13 mutations caught); **run on the board: ID 85 60 16, 4 MB, blank** | read-only reader of the SPI flash of the Nano 9K: only the opcodes 9F, 05 and 03 can be sent; target `f11_psram_flash_rom_22_5`, tape `sfprobe`; [spiflash.md](spiflash.md) |
| `wb_panel`, `tools/cpu11_panel.py` | written, **on the QA7** | virtual LEDs and keys on a channel; INFO with the board, CPU, clock, **the memory record** (type and size of the RAM, the window) and **the statistics record** (the cache counters of the DDR3 or SDRAM bridge); web server and WebUI; [panel.md](panel.md) |
| `wb_dbg` | written, **tested on the QA7 on all seven CPUs** | registers and memory of a parked CPU, step, `BPT`, four comparators, `RUN`, `HALT`, data watchpoints over channel 4; [wb-dbg.md](wb-dbg.md) |
| GDB for the PDP-11 (`gdb-port/`, `tools/cpu11_gdb.py`) | works, **local only**: the sources are a branch of a separate worktree, the patches are in `gdb-port/patches/` | a session on a board, also with a program compiled by GCC; [gdb-port.md](gdb-port.md), [gdb-host.md](gdb-host.md) |
| `wb_ddr3`, `wb_ddr3_cc`, `wb_hostmem` | written, simulated with the real MIG model in xsim, **on the QA7** (`wb_ddr3_cc`: the cache in the SoC clock, RT-11 at 85 to 125 MHz) | write-back cache of 16-byte lines in front of the Xilinx MIG 7-series DDR3; the bring-up tester; milestones M0 to M4 done, all seven CPUs run from the DDR3; [ddr3.md](ddr3.md) |
| `wb_sdram`, `wb_sdram_gw` (+ `gowin_sdrc`), `wb_sdram_sdc`, `wb_sdram_sdc_cc` | written (other machines); `wb_sdram_sdc_cc` (the cache in the clock of the SoC) simulated and run on the DE0 (vm3, 85 MHz) | SDRAM bridges with a write-back cache: the OpenCores `mem_ctrl` path, the Gowin IP of the Tang Nano 20K, the `sdram_ctrl` of the DE0; [mem_ctrl.md](mem_ctrl.md) |
| `wb_timer` | written, **run on the QA7 and the DE0** | counters of clocks and bus cycles (`TIMER = 1`, 17777500) for the speed measurements; the system tick still comes from `wb_rst` |
| `wb_sdio` (+ `wb_sdio_cdc`), `wb_sdsrv` | written, simulated, **run on the DE0, the Nano 9K and the QA7** | the SD card controller bridge (registers, `BSWAP`, CSR, interrupt, copy engine, own clock domain) with the ZipCPU `sdspi`; the host SD server over the link; the RT-11 handler `SD.SYS`; [sdcard.md](sdcard.md), [rt11_sd.md](rt11_sd.md), [sdsrv.md](sdsrv.md) |
| `tools/cpu11_mux.py` | written | host side of the link: PTYs per channel, the tape service for the reader (`--lda`, `--lda-repeat`, `--lda-blank`, the rewind token), resets |
| test tools | written | `board_link_test.py`, `board_boot_test.py`, `board_dbg_test.py`, `board_echo_soak.py`, `board_rom_pi_test.py`, `ddr3_test.py` |

## What the QA7 runs, in short

- **Clocks.** The best clock of each CPU without and with the debug module (vm1 125, vm2 100, vm3 85, lsi 85, am4 90, t11 75, f11 115 MHz without it) is in the table of [board-qa7.md](board-qa7.md), with the slack of the routed designs. The margins of the plain targets were rebuilt on 2026-12-19 after the panel change and moved by up to 0.2 ns (the vm2 at 100 MHz has +0.003 ns).
- **DDR3 as RAM.** Every CPU runs from the 256 MB DDR3 (`<cpu>_ddr3`): at 50 MHz (`ui_clk / 2`, no clock crossing), the f11 at 100 MHz (`ui_clk`); with the grant also the vm1 and vm2 at 100 MHz (`vm1_ddr3_100`, `vm2_ddr3_100`). With `MEM_GNT` the bus timer of the CPU stands still while the RAM answers, so a slow access cannot cause a bus error (the vm2 memory test at 100 MHz fails without it and passes with it). The cache counters are readable on the panel.
- **Boot ROM.** `<cpu>_ddr3_rom`: the DDR3 is empty after the power-up, the CPU starts from the ROM, the absolute loader reads a tape from the host through the reader channel (the PI program, for the t11 its test program with its HALT test skipped, see below) in 0.5 to 0.9 s. Run on the board, four loads in a row per CPU, warm and power resets alternating.
- **Debugging.** `wb_dbg` plus the RSP server and the PDP-11 port of GDB.

## History: the T-11

The T-11 is the CPU with the most surprises; its notes are collected here.

- **Restart.** The model did not restart reliably after a reset caught it in the middle of a bus cycle: fixed in `t11_wb` (a supervised cold restart); `t11_boot` loads the `BR .` tape in 52 of 52 resets, `t11_mux` passes the link test 20 of 20 (details in [bootloader.md](bootloader.md)).
- **Console stall.** Two causes, both in the vector strobe of `t11_wb`: see the section below.
- **No bus timeout.** The T-11 waits for READY forever; `wb_soc` acknowledges unmapped addresses (`ACK_UNMAPPED`).
- **Started from the boot ROM.** `BSEL` = 110 starts it at 0173000. The halt sequence of the T-11 re-enters at the `BSEL` address plus 4, which is inside the ROM, so the HALT test at the end of the t11 test program (it plants a `JMP` at address 4) cannot run in this mode. The tape `t11.lda` has that test skipped; everything else runs ([bootrom.md](bootrom.md)).

## History: the T-11 console stall (found with the 200 us timer tick, fixed in `t11_wb`)

With a timer tick of 200 us the T-11 test program stopped printing after 28 characters (the board did the same about once
in a thousand characters with the normal 20 ms tick). Cause: the T-11 runs the interrupt acknowledge cycle (SEL = 10) for
every interrupt, also for a request with the internal vector (the timer), and `t11_wb` gave the vector strobe to the VIC
every time. If the UART transmitter requested an interrupt while the CPU had already latched the timer request, the VIC
acknowledged (and cleared) the UART request in a cycle that was not for it; the UART request is edge triggered, so nothing
raised it again. Fix in `t11/hdl/wbc/rtl/t11_wb.v`: `wbi_stb_o` is given only if the core latched an external vector
request (`t11_virq` sampled while the core's PI output is high, which matched the core's own latch registers in all
10412 latches of a run). Checked in simulation: the 200 us configuration runs (40 rounds of the echo test), `sim_t11` is
identical to the old SoC, `sim_boot_t11` passes.

On the board (`t11_mux` and `t11_boot` rebuilt with the fix and the panel; WNS +0.671 and +0.604 ns): `t11_boot` loads
the `BR .` tape in 52 of 52 resets, `t11_mux` passes the link test 20 of 20. The no-reset echo soak, which stalled within
about 1000 characters before the fix, ran **1091 rounds (about 280000 characters) before it stalled once**: the fix
removed the common failure (about 300 times rarer), **a second, rarer stall mechanism is still there** and not
understood yet. The simulation hunts could not reach that rate (about 3300
characters per hour of wall time against one stall per 280000 on the board), the board is the fast way to reproduce it.

**Caught on the board** with `t11_mux_dbg` (QA7 target with `QA7_PANEL_DEBUG=1`: the panel shows 7 more LEDs with the state of the
console UART, `tools/board_echo_soak.py` runs the echo soak and reads them): a stall after 48520 characters (8 s). State at the
stall: the transmitter is **ready and its interrupt enabled** (LED9, LED8), **no request** (LED12) and **no request memory**
(LED14), while the echo stops with characters waiting in the transmit ring. The last LED changes show the request and its memory
being set and then cleared by an acknowledge. So a transmitter interrupt was acknowledged without the interrupt service routine
sending a character or disabling the interrupt; as the UART request is edge triggered nothing raises it again.

**The second cause, and a correction of the first fix.** The first fix sampled the pin VEC while the core's PI output was high and
claimed to match the core's latch in 10412 of 10412 latches. That check compared one clock after each latch, **not at the
acknowledge cycle**, and the pin can change between the latch and the acknowledge (the core latches several bus cycles earlier):
a simulation that compared at the start of every acknowledge cycle found `vec_lat` different from the core's latched VEC in 1 of
1066 cycles (the core had latched the timer, the pins already showed the UART request), the original bug through a narrower
window. The real fix: `t11.v` gets one output, `pin_vlat` (the core's own latched VEC, not a pin of the chip), and `t11_wb`
strobes the vector source only when it is 1. Checked in simulation over 3012 acknowledge cycles (2897 external, 115 internal):
0 strobes wrongly given, 0 wrongly withheld; `sim_t11` identical to the old SoC, `sim_boot_t11` passes, the pin-level T-11
testbench output is identical to the committed version.

**On the board** (`t11_mux_dbg` rebuilt with the fix, WNS +0.533 ns): the echo soak ran **7680000 characters in 19 minutes without a
stall**, against a stall after 48520 characters with the first fix and one per at most 280000 before; at that rate about 27 stalls
would be expected. `t11_mux` and `t11_boot` rebuilt with the final core (`pin_vlat`, from the files of cpu11 commit d5bdd09; WNS +0.935 and
+0.212 ns) and tested on the board: `t11_boot` loads the `BR .` tape in 52 of 52 resets; `t11_mux` passes the link test 20 of 20
(`--attempts 1`), a virtual reset (key 0) prints both T-11 messages, and the no-reset echo soak ran **7680000 characters in 19
minutes without a stall**. The results quoted above for these two targets, from the first fix, are superseded by this.

## Plan

The owner's goal is a **supervisor CPU** next to the PDP-11 SoC: it controls the reset and the PLL
configuration, the start address and boot mode, and shares one USB-UART between the PDP-11 console, a
reader (LDA) channel, its own console and a block device emulation.

Done towards it: start options as ports (`start_i`, `boot_i`), the reset request inputs of `wb_rst`, the
multiplexer with the reset commands, the console channel, the host script, **the absolute loader in a ROM and the reader channel with read-ahead**.

Open, in rough order:

1. **A tape source that needs no host** behind the reader: a tape ROM built into the bitstream, or the SPI flash; a key to choose "run the ROM loader" or "start at 0 and keep the memory" for warm resets ([bootrom.md](bootrom.md)). The loader of the ROM is host independent already, the tape is not.
2. **Bus registers** for the reset requests and for the start options, run-time configurable reset timing.
3. **Block device emulation** (floppy, RL02): a packet channel with a length and a CRC, a storage backend in the host script, and an I/O co-processor behind the window of `wb_bootrom` (the module was kept open for it).
4. **DDR3:** a window of 4 MB; a check of the speed grade limit of 400 MHz (the clock crossing for SoC clocks that are not `ui_clk` or `ui_clk / 2` is done: `wb_ddr3_cc`).
5. **More boards.**
6. **GDB:** the PDP-11 port was local only when [gdb-port.md](gdb-port.md) was written (2026-12-17); source level debugging needs DWARF from GCC for the PDP-11 ([gdb-port.md](gdb-port.md), "What does not work"). The RT-11 notes ([rt11-plan.md](rt11-plan.md)) are a plan, nothing is implemented.
7. **Flow control per channel** if the drop policy of the multiplexer turns out to be a problem in use (the read-ahead reader keeps its tokens below the 64 bytes of a channel FIFO by design).

## Known limits

- The link uses 108 clocks per bit at 100 MHz and 921600 baud, 0.5 % off; the other side must tolerate it (USB-UART chips do). The QA7 targets choose their clock so that the divisor is close to 925000 baud.
- Channel bytes that do not fit into a FIFO are dropped (counted), not delayed.
- `wb_uart_vc` has no break or parity reception.
- `wb_gpio` writes reg1 only for odd byte addresses, a quirk of the old SoC kept on purpose.
- The test images in `lib/soc/tst/` are copied from cpu11 (`xen/tst/`), prebuilt with the PDP-11 toolchain of its docker image; the images exist for all seven CPUs, the tapes (`pi_<cpu>.lda`, `t11.lda`) are made from them by `lib/wb_bootrom/sw/mem2lda.py`.
- A load of a 10 KB tape takes about 0.65 s with the read-ahead reader (9.4 s without): 32 bytes per round trip of the USB-UART, plus 50 ms of silence after every reset.
- The DDR3 windows are 64 KB (16-bit CPUs) and 2 MB (vm3, f11); the cache is write-back with 16-byte lines, 8 or 32 KB. The vm2 at 100 MHz closes timing by 14 ps with the strategy of its target.
- A reset does not clear the DDR3 cache; with the 8 KB cache of the `*_ddr3_rom` targets the first load after the configuration has about 640 misses, a reload about 256 (the lines that conflict).
- The PDP-11 port of GDB is a set of patches on upstream `binutils-gdb` ([gdb-port.md](gdb-port.md)), not a repository of its own.

## Summary

| Area | State |
|------|-------|
| Library | the peripherals, the CPU adapters and `wb_soc` (all seven CPUs), the multiplexed link, the panel, the debug module, the boot ROM, the RAM bridges (DDR3, SDRAM, PSRAM), the SD controller with its copy engine and own clock domain: written, simulated and run on boards |
| Boards | QA7 (all seven CPUs, DDR3, RT-11), DE0 (all seven CPUs, SDRAM, RT-11 on six, up to 110 MHz with the SDRAM), Tang Nano 20K (all seven CPUs, SDRAM), Tang Nano 9K (all seven CPUs from the PSRAM, RT-11 on six) |
| Software | RT-11 `SD.SYS` and `SDSCAN` ([rt11_sd.md](rt11_sd.md)), the PDP-11 GDB (local patches), the host tools |
| Open | the t11 under RT-11, a host-free tape source, bus registers for the reset requests, block device emulation, source level debugging; the list in "Plan" |
