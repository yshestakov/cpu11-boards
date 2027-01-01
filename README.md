# cpu11-boards

Board support (pin constraints, PLLs, board tops, vendor project settings) for the
[cpu11](https://github.com/1801BM1/cpu11) PDP-11 CPU replicas, as FuseSoC cores.
`cpu11` stays a pure library; this repository only depends on it.

## Setup

    python -m venv .venv && . .venv/bin/activate && pip install fusesoc
    git clone https://github.com/yshestakov/cpu11.git deps/cpu11     # or: fusesoc --config fusesoc.conf library update cpu11
    fusesoc --config fusesoc.conf core list | grep -E 'cpu11|boards'

See `deps/cpu11/docs/fusesoc.md` for the library cores, parameters and the
`wbc_lib` SoC. A board core depends on `1801bm1:cpu11:wbc_lib`, selects the CPU with
the flag `cpu_<name>`, and provides the board top, which defines the RAM
modules `wbc_mem` / `wbc_mem_32k`.

## Layout

    fusesoc.conf
    deps/cpu11/                 upstream CPU library (checkout, ignored)
    lib/wb_common/              bus constants, interconnect, wb_arb (CPU / copy engine arbiter, --target=sim_arb)
    lib/wb_{uart,vic,rst,timer,mem,gpio,pc11r,bootrom,panel,dbg}/   Wishbone peripherals, one core each (`wb_timer`: counters of clocks and bus cycles; `wb_bootrom`: the absolute loader at 0173000; `wb_panel`: LEDs and keys over the link; `wb_dbg`: the debug module)
    lib/wb_{ddr3,sdram,sdram_gw,sdram_sdc}/   RAM bridges with a write-back cache: DDR3 of the QA7, SDRAM of the Nano 20K and of the DE0 (`wb_ddr3_cc`, `wb_sdram_sdc_cc`: the cache in the clock of the SoC)
    lib/wb_sdsrv/               the SD card for the host over the link (docs/sdsrv.md)
    lib/wb_psram/               HyperBus controller + cache for the embedded PSRAM of the Tang Nano 9K (docs/psram.md)
    lib/wb_sdio/                microSD controller bridge (ZipCPU sdspi); COPY = 1: copy engine FIFO to memory (docs/wb-sdcopy.md, lib/wb_sdio/tb/run_copy_tb.sh)
    lib/wb_spiflash/            read-only reader of the SPI flash of the Tang Nano 9K (only the opcodes 9F, 05, 03; docs/spiflash.md), target f11_psram_flash_rom_22_5, tape lib/soc/tst/sfprobe.s
    lib/wb_uart_mux/            serial link multiplexer (escape framing, byte-stream channels)
    tools/cpu11_mux.py          host side of wb_uart_mux (PTY per channel), see its --help
    tools/program_qa7.sh        load a bitstream into the QA7 (Vivado batch; refuses while a bridge holds the serial port; docs/board-qa7.md)
    tools/program_de0.sh        load a bitstream into the DE0 (quartus_pgm in the container of q13.sh, the cable found by listing; the same guard; docs/board-de0.md)
    tools/board_rt11_test.py    the RT-11FB / XM suite of the SD handler on a running board: copies, DIFFERENCES, COPY *.* NL:, XMT, warm resets (docs/rt11_sd.md)
    tools/rt11sd_map.py         exFAT volumes of the RT-11 SD handler: mapping of RT11SDIO.INI, boot record of sector 1 (docs/rt11_sd.md)
    tools/sdsrv.py, sdsrv_volume.py   the SD card on the board through the CPU-less bridge: blocks, volume files, boot record (docs/sdsrv.md)
    tools/simh/                 SIMH model of wb_sdio (fork branch feat/pdp11-sdio-model), test cards, sd_test.sh (tools/simh/README.md)
    rt11/SD.MAC                 RT-11 handler SD.SYS of the SD card volumes, rt11/test: its tests (rt11/README.md)
    lib/cpu_adapt/              per-CPU adapters (flag cpu_<name>)
    lib/soc/                    generic SoC (wb_soc)
    boards/qa7/                 QA7 board (Artix-7, Vivado): all seven CPUs from block RAM and from the DDR3 (`wb_ddr3`, `wb_ddr3_cc`), the microSD slot, RT-11 from the card (tested on the board; RT-11XM on the f11 with a 2 MB window)
    boards/de0/                 Terasic DE0 (Cyclone III, Quartus 13.0sp1): all seven CPUs, plain and with wb_dbg; the SDRAM as RAM (`wb_sdram_sdc`, `wb_sdram_sdc_cc`), the microSD socket and RT-11 on six CPUs (tested on the board)
    boards/nano20k/             Sipeed Tang Nano 20K (Gowin GW2AR-18C): all seven CPUs, plain and with wb_dbg (tested on the board)
    boards/nano9k/              Sipeed Tang Nano 9K (Gowin GW1NR-9C): the vm2 from the BSRAM; all seven CPUs from the embedded PSRAM (`lib/wb_psram`) at 22.5 and 31.5 MHz, lsi, am4 and f11 up to 49.5 MHz; the microSD slot (`wb_sdio`, 1-bit SD mode) with all seven CPUs, RT-11 from the card on six (tested on the board)
    boards/<board>/             board core, rtl/ (top, PLL, RAM), syn/ (constraints)
    sim/  tst/  docs/

Documentation: see `docs/` (architecture, UART multiplexer, reset control, host tools, verification, status).

Status: all seven CPUs run in the generic SoC `wb_soc` on the QA7, the DE0, the Tang Nano 20K and 9K (see `docs/status.md` and the board documents); `wb_rst`, `wb_uart` and `wb_vic` are ported and checked against the originals (`--target=sim`); RT-11 boots from a microSD card on six CPUs of three boards.
Cores are named `yshestakov:wb:<component>`; check one with

    fusesoc --config fusesoc.conf run --target=lint yshestakov:wb:wb_uart

Build outputs go to `build/` (ignored). Do not run vendor builds in parallel. See `AGENTS.md`
for the design rules.

## License

MIT, see `LICENSE`. Every `*.v` and `*.s` file that is part of this project starts with `SPDX-License-Identifier: MIT` (`//` in Verilog, `/` in the PDP-11 assembler sources). The files that are **not** covered by it keep their own notice and have no SPDX line:

- `lib/wb_rst/rtl/wb_rst.v`, `lib/wb_uart/rtl/wb_uart.v`, `lib/wb_vic/rtl/wb_vic.v`, `lib/wb_mem/rtl/wb_mem.v`: ports of files of [cpu11](https://github.com/yshestakov/cpu11) (Copyright 2014-2019 by 1801BM1@gmail.com), which is under CC-BY 3.0 (`deps/cpu11/license.md`);
- `boards/de0/rtl/de0_pll.v`, `boards/de0/rtl/de0_pll_sdram.v` (Altera/Quartus megafunction output), `boards/qa7/rtl/xpll.v` (Xilinx clocking wizard output), `lib/gowin_sdrc/rtl/sdrc_defines.v` (written by the Gowin IP generator).

`deps/` (the cpu11 checkout, the ZipCPU SDIO sources) is not part of this repository and has its own licenses.
