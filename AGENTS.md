# AGENTS.md — cpu11-boards

Instructions for coding agents working in this repo.

## Goal

FuseSoC-based Wishbone peripheral library (`lib/`) and board support (`boards/`) for the PDP-11 CPU replicas of
[cpu11](https://github.com/yshestakov/cpu11) (`vm1 vm2 vm3 lsi f11 am4 t11`). This repo **depends on** `cpu11`
and never modifies it; changes to the CPUs go to `cpu11` and are consumed here by updating `deps/cpu11`.
Read `deps/cpu11/AGENTS.md` and `deps/cpu11/docs/fusesoc.md` first: they hold the lessons about the CPU cores, the
tool quirks (Vivado, Quartus, Icarus) and the old `wbc_lib` SoC that this library replaces.

## Layout

| Path | Contents |
|------|----------|
| `fusesoc.conf` | Registers `cpu11` (git, `deps/cpu11`) and this repo. Use `fusesoc --config fusesoc.conf ...` |
| `deps/cpu11/` | Upstream library checkout, **gitignored, read-only for us** |
| `lib/wb_common/` | `wb_common.vh` (bus constants), `wb_intercon` (1 master → N slaves), `wb_arb` (two masters, fixed priority for the CPU: the arbiter of `wb_soc` `DMA = 1`; `tb/wb_arb_tb.v`, `--target=sim_arb`, 7 mutations caught) |
| `lib/wb_<uart,vic,rst,timer,mem,gpio>/` | One core per peripheral, `rtl/<name>.v`, targets `default`, `lint` (`wb_rst`, `wb_uart`, `wb_vic` also `sim`) |
| `lib/wb_uart_mux/` | `wb_uart_mux`: N byte-stream channels over one serial link, escape framing (`DLE` 0x10 default: `ESC ESC` literal, `ESC 0x80+n` select channel, `ESC 0xFF` resync, `ESC 0xFE` / `0xFD` warm / power reset request pulses `rst_req_o` / `pwr_req_o` for `wb_rst` `sup_rst_i` / `sup_pwr_i`, `ESC 0xFC` asks the mux to resync its direction), per-channel FIFOs that drop and count on overflow; `--target=sim` |
| `lib/wb_psram/` | `wb_psram` (cache + init + image copy), `psram_hb` (HyperBus engine), `psram_io_gw` (Gowin ODDR/IDDR pins); `tb/` model of the W955D8MBYA; `--target=sim` runs with fusesoc (`make` is installed; without it run `iverilog` directly, docs/psram.md) |
| `lib/wb_spiflash/` | `wb_spiflash`: read-only reader of the SPI flash of the Nano 9K (the CPU cannot send an opcode: only 9F, 05, 03 exist in the module; `tb/` with a flash model that fails on any other opcode, `--target=sim`, 10 of 13 mutations caught); written and simulated, **run on the board: ID 85 60 16, 4 MB, blank (first 16 bytes of every 4 KB sector are FF), so it is not the FPGA configuration source**; target `f11_psram_flash_rom_22_5` (the reader on the `x_*` port instead of the SD card, `-use_mspi_as_gpio 1`, built: 22.5 MHz needed, 35.7 MHz Fmax), tape `lib/soc/tst/sfprobe.s`, docs/spiflash.md; the earlier claim that the chip holds the bitstream was wrong (the GW1NR-9 configures from its internal flash) |
| `lib/wb_pc11r/` | `wb_pc11r`: PC11 paper tape reader (PRS 17777550, PRB 17777552), channel 1 of the mux with the request-token / one-byte-answer protocol (`--target=sim`) |
| `docs/` | Documentation with Mermaid diagrams: architecture, uart-mux, reset-control, host-tools, verification, status; `docs/dma-plan.md` (the plan for a DMA of the SD card), `docs/wb-sdcopy.md` (option B: the copy engine of `wb_sdio`, `COPY = 1`, with the arbiter `DMA = 1` of `wb_soc`: registers 17777460 .. 17777472, CSR bit 4 `CPINT`; written and simulated by `lib/wb_sdio/tb/run_copy_tb.sh` and `wb_sdcopy_mut.py`, built as `<cpu>_psram_sd_rom_cp_22_5` for vm1, vm2, vm3, lsi, am4, f11, t11, the register tape `lib/soc/tst/sdcopy.s` passes on the f11 board (22.5 MHz); `SD.SYS` option `SDCPY` is tested on the SIMH model and runs on the f11 board: RT-11FB boots, `COPY *.* NL:` 4.1 s, `DIFFERENCES` clean; CPU time left during a stream (`sdcpuload`, f11 board, 16-sector streams): 7.6 % with the CPU copy, 69.9 % with the engine). Keep it in sync with the code |
| `tools/` | `board_boot_test.py`: boot test of the QA7 target `vm2_boot` (bridge with `--lda lib/soc/tst/boot_test.tape` running); `boot_loader.py` (tests: `test_boot_loader.py`): bootstrap loader RAM images and bootstrap-format tapes (with the restore stub: the loader modifies itself and is reusable only with it) (`lib/soc/tst/build_boot_test.py` rebuilds `boot_<cpu>.mem` and the test tape); `board_link_test.py` (`--program pi|t11`): link and PDP-11 test on a board (needs the bridge running); `cpu11_mux.py`: host side of `wb_uart_mux` (pyserial, one PTY per channel, `reset` subcommand, SIGUSR1/2 reset requests, optional `--pidfile`); `test_cpu11_mux.py`: unit tests, bridge against a model of the FPGA, cross check with the Verilog wire dumps (`CPU11_MUX_SIM_DIR`); `sdsrv.py` / `sdsrv_volume.py`: the SD card of a board through the CPU-less `wb_sdsrv` (blocks; volume files, `alloc`, `put`, `restore`, the boot record; every write needs `--yes-write` and a backup file; docs/sdsrv.md); `rt11sd_map.py`: the exFAT reader of the RT-11 SD volumes (`scan`, `make-ini`) and the boot record of sector 1 (`show`, `write`, `clear`: **writes the card, sector 1 only**), `test_rt11sd_map.py` (needs `mkfs.exfat` / `fsck.exfat` of exfatprogs: `MKFS_EXFAT`, `FSCK_EXFAT`; docs/rt11_sd.md) |
| `tools/simh/`, `rt11/` | SIMH model of `wb_sdio` (a fork of simh/simh, branch `feat/pdp11-sdio-model`, built outside the repo) with `bare.ini`, `rt11.ini`, `make_card.py`, `sd_test.sh`; `rt11/SD.MAC` is the RT-11 handler `SD.SYS` of the SD card volumes and `rt11/SDSCAN.MAC` the program `SDSCAN` that loads its unit table from `RT11SDIO.INI` (18 cases against `rt11sd_map.py`: `tools/simh/scan_cases.py`); `wb_sdio` has the parameter `BSWAP` (registers 10 / 11: FIFOA / FIFOB with the byte order of the PDP-11; set in `nano9k_top.v`), `SD.SYS` uses it with divider 2 (373 -> 519 KB/s raw on the f11, docs/sdcard.md; needs a bitstream with `BSWAP`); reads of more than one sector are one CMD18 with the two FIFOs (`FIFOBS` = register 11; SIMH-tested; on the board: the tape `sdstream` 966 KB/s, and `SD.SYS` itself on the f11 (copies and `DIFFERENCES` ok, `COPY *.* NL:` 4.6 s against 6.5 s, docs/sdcard.md, docs/rt11_sd.md)); `SD.SYS` has the primary boot (`.DRBOT`) and fills SD0: from the boot record in sector 1, the tape `lib/soc/tst/sdboot.s` (`sdboot_nano.lda`) boots RT-11 FB / SJ from the card image in SIMH (`tools/simh/boot_test.sh`), run on the board (f11, `nano9k`, 22.5 MHz: boots RT-11FB from the TF card, `COPY` and `DIFFERENCES` work; the volume file `SYS.DSK` and the sector-1 record are written by the owner, see docs/rt11_sd.md section 8.4) (MACRO-11, V5.3; FB runs on the model and on the boards (f11, vm2, vm1, lsi, am4, vm3; the t11 does not boot it yet), SJ on the model and on the f11 board (boot blocks written by `COPY/BOOT`); labels are addressed PC-relative, source lines under about 130 columns); tests `rt11/test/` (docs/rt11_sd.md, `tools/simh/README.md`) |
| `lib/cpu_adapt/` | `cpu_adapt_<cpu>` adapters from the cpu11 `<cpu>_wb` masters to the library bus; flag `cpu_<name>` |
| `lib/soc/` | `wb_soc`: generic SoC (adapter + intercon + peripherals) |
| `boards/<board>/` | `<board>.core`, `rtl/` (top, PLL, vendor RAM), `syn/` (constraints, tool scripts). Done: `boards/qa7` (Vivado, RT-11XM on the f11 with the 2 MB window `f11_ddr3_sd_rom_cp_2m`, docs/rt11_sd.md 5.4; targets `vm2_mux`, `vm3_mux`, `am4_mux`, `vm2_boot`, `vm3_boot`, `am4_boot` run on the board; `vm2_mux_100` was built and run too; `f11_mux`, `f11_boot`, `t11_mux`, `t11_boot` ran on the board too; the t11 does not restart reliably after a reset, see docs/bootloader.md)); `boards/de0` (Quartus II 13.0sp1 in a podman container on the host `samar`, wrapper `q13.sh`; Cyclone III): all seven CPUs, plain and with `wb_dbg` (`<cpu>_mux_<MHz>`, `<cpu>_mux_dbg_<MHz>`, 65 to 120 MHz), compiled, timed and run on the board; the vm1 needs `de0_vm1_vcram.v` with the initial content of its register RAM; ask the user before programming the board; see docs/board-de0.md); `boards/nano20k` (Sipeed Tang Nano 20K, Gowin GW2AR-18C; `gw_sh` of the Gowin IDE 1.9.8 in `/opt/gowin` and `openFPGALoader` on the host `samar`, wrapper `gw.sh` of the skill `gowin-env`; edalize's Gowin tool is not used, `gw_fusesoc.sh` and `gw_project.py` build; the targets are generated by `gen_targets.py`): all seven CPUs, plain and with `wb_dbg`, 54 MHz and the best clocks of the clock ladders (vm1 85.5, f11 75.6, lsi 72 MHz plain and others), run on the board through the USB UART of the BL616 (921600 baud, `tools/board_link_test.py --chunk 32`: the UART loses bytes in bursts of more than about 64); the bitstream goes into the SRAM only; ask the user before programming the board; see docs/board-nano20k.md |
| `boards/nano9k/` | Sipeed Tang Nano 9K (Gowin GW1NR-9C, C6/I5; copy of the nano20k flow: `gw_fusesoc.sh`, `gw_project.py`, `gw_batch.sh`, `board_test.sh`, targets by `gen_targets.py`): the vm2 from the BSRAM (`vm2_mux_<MHz>`); `vm2_mux_22_5` and `vm2_mux_31_5` pass the link test 9/9 on the board; the UART is `/dev/ttyUSB1` (interface 1 of the FT2232-like "JTAG Debugger"; **`/dev/ttyUSB0` is the JTAG channel, never open it**); the first bridge after a bitstream load does not synchronise, `board_test.sh` restarts it; the RAM can be the embedded PSRAM (`<cpu>_psram_<MHz>`, `<cpu>_psram_mem_<MHz>`; vm2 at 22.5, 27 and 31.5 MHz (31.5 misses timing in the report but runs) and vm1 at 22.5 .. 40.5 MHz and the microSD slot (`wb_sdio`, 64 GB SDXC card, 17777400, interrupt vector 0200 BR5 (`XIRQ` of `wb_soc`; the enable bit IE (bit 6), the request INT (bit 7) and the read-only controller error ERR (bit 5, needs the `sdspi` fork at 2c5bbcd (`o_err`) or later) are the CSR of `wb_sdio` at 17777474, `CSR = 1`, 0 after the reset and the INIT of the CPU: write it with MOV, docs/sdcard.md): targets `<cpu>_psram_sd_rom_22_5` of all seven CPUs and `lsi_psram_sd_rom_49_5`, the boot ROM and the paper tape reader, no image in the PSRAM, the programs are the `.lda` tapes `lib/soc/tst/sd*_nano.lda` (`build_sd_nano.sh`) served by `cpu11_mux.py --lda`; all five tapes (`sdtest`, `sdirq`, `sdls`, `sdrawspeed`, `sdspeed`) pass on all seven CPUs at 22.5 MHz (raw read 0.31 (t11) to 0.50 MB/s (vm2)) and on the lsi at 49.5 MHz (0.74 MB/s raw, 0.58 MB/s file), see docs/sdcard.md; the RAM image targets of the SD programs were removed) and lsi, am4, f11 at 22.5, 31.5, 36, 40.5, 45 and 49.5 MHz run on the board (above 36 MHz the PSRAM read capture changes: `PAIR 0`, CK 135 degrees, `PSRAM_HIGH` in gen_targets.py); the benchmark `<cpu>_psram_bench_<MHz>` of all seven CPUs ran at 22.5 and 31.5 MHz, PI/link test 9/9 for all seven CPUs at 22.5 and 31.5 MHz, `MWVOK` on all; `wb_dbg` + PSRAM (`<cpu>_psram_dbg_31_5`, built only) does not fit on the vm3 and f11, ~3600 logic elements on the others) behind `lib/wb_psram` (own HyperBus controller from the datasheet, the Gowin IP is unusable here; die 0 only, 4 MB; panel memory type 4), see docs/psram.md (speed measured with `wb_timer` by `lib/soc/tst/vm1_psrambench.s`, targets `vm1_psram_bench_<MHz>`; `build_bench.sh` needs `pdp11-aout-as` from `binutils-pdp11-cross`, not installed here: unpacked from the 1801bm1 APT repo into the scratch directory); see docs/board-nano9k.md |
| `sim/`, `tst/`, `docs/` | Shared SoC testbench, PDP-11 test images, documentation |

VLNV: `yshestakov:wb:<component>:<ver>` for the library, `yshestakov:boards:<board>:<ver>` for boards.

## Status

`wb_rst`, `wb_uart` and `wb_vic` are **ported** (`wb_rst` is `wbc_rst` plus the supervisor inputs `sup_rst_i` / `sup_pwr_i`, identical to it when they are low;
`wb_uart` / `wb_vic` identical to `wbc_uart` / `wbc_vic`; proven by lock-step test benches against the originals, `--target=sim`;
`wb_rst` has no bus port: it is the clock/reset/strobe source, not a Wishbone slave; `wb_uart` keeps the original ports, address decoding is up to the interconnect). `wb_intercon`, `wb_mem` (from `wbc_mem_generic`), `wb_gpio` (the display registers of the old SoCs), `wb_pc11r`, `cpu_adapt_vm1`, `cpu_adapt_vm2`, `cpu_adapt_lsi`, `cpu_adapt_vm3`, `cpu_adapt_am4`, `cpu_adapt_f11`, `cpu_adapt_t11` and `wb_soc`
are **written** and run the vm2 and vm1 test programs (`--target=sim_vm2` / `sim_vm1` of `wb_soc`; vm1: 55 lines identical to the old `wbc_vm1` SoC; vm2: its 40 `tty:` lines, the banner `**Press zero to start PI calculation..**`, are identical to the old
`wbc_lib --target=cpu_vm2`; both then idle until the 5 ms limit because the test waits for a key, nothing drives the
UART input; each run takes 6-10 minutes). All `cpu_adapt_*` share one port list (see `cpu_adapt_vm2.v`);
`wb_timer` counts the clocks and the bus cycles of the CPU (`TIMER = 1` of `wb_soc`, 17777500; the SD speed tapes measure with it); the reset and strobe timing stays in `wb_rst`. Never describe a block that is only simulated as run on a board. `boards/qa7` was loaded onto the real board and tested (`tools/board_link_test.py`); `boards/de0` was compiled with Quartus and run on the real DE0 for all seven CPUs (`tools/board_link_test.py`, `tools/board_dbg_test.py --soak`, GDB sessions), with thin timing margins (see docs/board-de0.md). `boards/nano20k` was built with the Gowin IDE and run on the real Tang Nano 20K for all seven CPUs, plain and with `wb_dbg` (link test, `board_dbg_test.py --soak`, GDB sessions also with a compiled program), several builds with margins under 0.5 MHz (see docs/board-nano20k.md); the buttons, the LEDs and the flash were not tried.

## Direction (from the owner)

Planned: a "supervisor CPU" next to the cpu11 SoC that controls the PDP-11 CPU: reset and PLL (re)configuration,
start address/boot mode (`start_i`/`boot_i` of the adapters), and one USB-UART shared between several virtual
devices (cpu11 console, LDA/paper-tape or card reader, supervisor console in ODT style, block device emulation over a
high-speed serial link). So: keep reset, start options and the UART front end controllable from a bus/registers,
not from `config.v` macros or constants. Done so far: `start_i`/`boot_i` of the adapters and `sup_rst_i`/`sup_pwr_i` of
`wb_rst` (ports, exposed as `sup_rst`/`sup_pwr` by `wb_soc`; level requests, a PLL reconfiguration is signalled by
dropping `pll_lock`). Written: `wb_uart_vc` (console channel with a byte stream side, 115200 baud pacing, in `lib/wb_uart`, `--target=sim_vc`)
and `wb_uart_mux` (stage 1, 3 channels: console, reader, supervisor console). Host script `tools/cpu11_mux.py` exists. Wired into `wb_soc` with `MUX = 1` (console on channel 0, `ch1_*` / `ch2_*` stream ports, the mux reset commands feed `wb_rst`); target `sim_vm2_mux`. Still open: bus registers for the reset controls, run-time reset timing, the reader and supervisor channel devices. Not designed yet, do not
invent the register maps without asking.

## Design rules

- **Porting method**: copy the original, rename modules, then add a test bench that runs the port and the original
  (via `depend: [1801bm1:cpu11:wbc_lib]` in a `ref` fileset) in lock step and compares all outputs with `!==`
  (see `lib/wb_rst/tb/wb_rst_tb.v`). Check the test is not vacuous (count the events it exercises).

- **Internal bus**: Wishbone B4 classic, 22-bit byte address, 16-bit data, `sel[1:0]`. 16-bit CPUs (vm1 vm2 lsi am4
  t11) are extended by their adapter. Constants come from `wb_common.vh`.
- **Use the cpu11 `<cpu>_wb` masters directly** (`wbm_*`, `wbi_*` ports). Do not depend on `1801bm1:cpu11:wbc_lib`; the
  old `wbc_<cpu>` wrappers hardcode UART/VIC/RAM and are the thing being replaced. Take behaviour (register maps,
  vector handling, baud divider) from `deps/cpu11/xen/lib/wbc_*.v` when porting, and keep the visible behaviour
  identical until told otherwise.
- **Components know nothing about neighbours**: no hardcoded address, CPU or board; only Wishbone ports and
  parameters. Address map and interrupt wiring live in `wb_soc` (parameters).
- **Start options**: every adapter has `start_i[15:0]` (start address / config word, meaning per CPU, documented in
  each adapter's header) and `boot_i[1:0]` (boot mode). `wb_soc` exposes them as `ext_una` / `ext_boot`; `ext_una`
  also feeds the `rsel` of `wb_vic` (unaddressed read of vm2/f11).
- **Start of a CPU** (from the existing test images of cpu11): vm1 and t11 execute the instruction at address 0 (`JMP`), vm2 reads PC/PSW from words 0/1, vm3/lsi/f11/am4 also use the vector 024/026. Bootstrap images follow this (`tools/boot_loader.py`); all seven have run in simulation (the t11 test tape ends in WAIT: a reset can deadlock the t11 model in a spinning loop).
- **A device on the mux must be lossless by design**: FIFOs drop on overflow, so a device that receives data (the reader) asks for each byte (request token) instead of letting the host push.
- **Per-CPU quirks stay in the adapter** (address width, vector/`wbi_*` path, `ios`, T-11: no bus timeout, no timer,
  vector 100 via internal vector mode).
- **Boards supply only what is board-specific**: pins, PLL, clock/reset conditioning, vendor RAM primitives. Reuse
  pin data from `deps/cpu11/xen/<board>` by reading it, do not copy blindly; record where it came from.
- Do not mix `hdl/syn/rtl` (QBUS) and `hdl/wbc/rtl` variants: the cpu11 `default` targets already give the right one.

## FuseSoC conventions

- CAPI=2 with the colon (`CAPI=2:`) on the first line, 2-space YAML, vim modeline at the end, `description` filled.
- One core per directory, file paths relative to the core file. Anything referenced must be inside the core's directory.
- Targets: `default` (library use, no testbench), `lint` (Icarus, `-g2005`), `sim` (testbench in `sim/` or the
  component), board targets named after the CPU (`vm2`, `t11`, ...).
- Use flags `cpu_<name>` with the `"flag? (fileset)"` syntax to select a CPU. Parameters: `vlogdefine` for macros,
  `vlogparam` for sizes and frequencies.
- Lessons from cpu11 that apply here: Vivado has no global include (use a Tcl `is_global_include`); Quartus macros are
  unescaped (set string defines from Tcl); `$readmemh/b` images need `file_type: mem` with `copyto`; ROM-name defines
  must be listed in the dependency's `default` target; never run Vivado builds in parallel.
- The bridge must know every channel the FPGA uses: an unknown `ESC 0x80+n` is ignored and the bytes that follow land in the channel selected before. `cpu11_mux.py run` defaults to 4 channels (the panel is channel 3); never lower it for a bitstream with `PANEL = 1`.
- Never find a process with `pgrep -f <name>` and kill it from a shell command that contains the same name: the pattern matches your own shell. Use `--pidfile` (`cpu11_mux.py`) or `pgrep -x`.
- Gowin (`boards/nano9k`, `boards/nano20k`): `gw_sh` reads **one** `.cst` only (the last added; a second file is ignored and the ports land on arbitrary pins, 1.8 V: check the pin table of `project.rpt.txt`), so `gw_project.py` merges the CST files of a target; and a `` `default_nettype none`` of one file stays on for the files that follow (the ZipCPU SDIO files never restore it): `gw_project.py` moves the `yshestakov:ip:sdio` files to the end.
- Use `--build-root` outside the repo (scratchpad); `build/` must never appear in commits.

## Validation

Python tools: `python3 -m venv .venv && .venv/bin/pip install pyserial aiohttp` (aiohttp only for `cpu11_panel.py serve`, `quickjs` only for `tools/test_panel_web.py`, which runs the page logic without a browser) (`.venv/` is ignored), tests:
`CPU11_MUX_SIM_DIR=<sim-icarus dir of wb_uart_mux> .venv/bin/python -m unittest tools/test_cpu11_mux.py`.

```sh
. <venv>/bin/activate
fusesoc --config fusesoc.conf core list | grep -E 'yshestakov|1801bm1'
fusesoc --config fusesoc.conf run --build-root <tmp> --target=lint yshestakov:wb:<component>
fusesoc --config fusesoc.conf run --build-root <tmp> --target=lint_<cpu> yshestakov:wb:cpu_adapt
```

Vendor tools: Vivado 2023.2 at `/opt/xilinx/Vivado/2023.2` (`. settings64.sh`); Quartus II 13.0sp1 runs in a container on the host `samar` (`q13.sh`, see `boards/de0`); check Gowin
and others with `--setup` only and say plainly that nothing was built. Never claim a bitstream was built when it was not.

## Conventions

- Keep `deps/cpu11` pointing at a known commit/tag in `fusesoc.conf` (`sync-version`) once the library is used by a board.
- Small commits: one component or one board per commit. Do not commit `build/`, `deps/`, bitstreams, vendor project
  directories or logs.
- Keep `README.md` in sync with layout, cores and targets.
- A new `*.v` or `*.s` file starts with the line `// SPDX-License-Identifier: MIT` (`/ SPDX-License-Identifier: MIT` in an assembler source); a file that is a port of a cpu11 file or comes from a vendor tool keeps its own notice (README.md, "License"). The generated macro files get the line from `gen_targets.py`.
- Don't modify files the user has not asked about; pre-existing uncommitted changes belong to the user.
