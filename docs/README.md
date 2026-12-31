# cpu11-boards documentation

Wishbone peripheral library and board support for the PDP-11 CPU replicas of
[cpu11](https://github.com/yshestakov/cpu11), packaged as FuseSoC cores.

| Document | What is in it |
|----------|---------------|
| [architecture.md](architecture.md) | repository layers, the `wb_soc` SoC, address map, bus and interrupt flow, clocks and resets |
| [uart-mux.md](uart-mux.md) | `wb_uart_mux`: one serial link for several byte-stream channels, frame format, commands, state machines |
| [bootloader.md](bootloader.md) | the PDP-11 bootstrap loader, the paper tape reader on channel 1 (with the read-ahead FIFO), start conventions, tape format, `--lda`; the boot ROM that replaces the self-modifying loader is in [bootrom.md](bootrom.md) |
| [reset-control.md](reset-control.md) | `wb_rst` and the supervisor reset requests, reset sequence, start address and boot mode |
| [host-tools.md](host-tools.md) | `tools/cpu11_mux.py`, the host side of the multiplexer |
| [rt11-plan.md](rt11-plan.md) | notes: RT-11 `.OBJ`/`.OLB` formats and linking with RT-11 libraries (DECUS C) in binutils, ELF/DWARF for source level debugging (not implemented) |
| [gdb-port.md](gdb-port.md) | the PDP-11 port of GDB (C1): what it does, how to build it (`gdb-port/build.sh`), a session on a board, the a.out reader, tests, what does not work |
| [gdb-host.md](gdb-host.md) | the host side of the GDB work (stage 1): RSP server, light client, the Python model of the module, tests, how to try it with `--demo` |
| [wb-dbg.md](wb-dbg.md) | the debug module `wb_dbg`: transport frames, commands and registers, and the record of each stage; **implemented**, tested on all seven CPUs on the QA7 |
| [gdb-plan.md](gdb-plan.md) | the plan the debug module and the GDB work were built from (**implemented**, see [wb-dbg.md](wb-dbg.md), [gdb-host.md](gdb-host.md), [gdb-port.md](gdb-port.md)): why stock GDB cannot be the client, the per-CPU facts, the stages and the decisions |
| [board-de0.md](board-de0.md) | the Terasic DE0 board core: RS-232 link, switches and buttons as panel keys, the seven CPUs compiled with Quartus 13.0sp1 and tested on the board, with and without the debug module, the SDRAM as the RAM, the SD card socket and RT-11 from the card on six CPUs, faster clocks with the SD controller and the SDRAM cache in their own clocks |
| [mem_ctrl.md](mem_ctrl.md) | SDR SDRAM behind the SoC: the OpenCores `mem_ctrl` made a FuseSoC core, the bridge `wb_sdram` with its write-back cache, the Gowin and DE0 controllers (`wb_sdram_sdc`, and `wb_sdram_sdc_cc` with the cache in the clock of the SoC), the results on the Tang Nano 20K and the DE0 |
| [bootrom.md](bootrom.md) | The boot ROM `wb_bootrom` at 0173000 with an absolute (.lda) loader that does not modify itself, how each of the seven CPUs is started from it, the tests |
| [sdcard.md](sdcard.md) | the SD card controller `wb_sdio` (ZipCPU `sdspi`): registers, the CSR and the interrupt, the SD clock and its limits, the own clock domain, the test tapes, results on the DE0, the Nano 9K and the QA7 |
| [rt11_sd.md](rt11_sd.md) | RT-11 from the SD card: the handler `SD.SYS` and `SDSCAN`, volumes as contiguous files on the exFAT partition (`RT11SDIO.INI`), the boot record, the record of the board runs (**implemented**; the t11 does not boot) |
| [wb-sdcopy.md](wb-sdcopy.md) | the copy engine of `wb_sdio` (FIFO to memory as a second bus master): register map, area, tests, decisions, the CPU time left during a stream |
| [dma-plan.md](dma-plan.md) | the plan for taking the SD data off the CPU (options A to D); carried out as D and B |
| [sdsrv.md](sdsrv.md) | `wb_sdsrv`: the SD card for the host through the link, without a CPU |
| [ddr3.md](ddr3.md) | DDR3 on the QA7: the MIG configuration, the Wishbone bridge `wb_ddr3` and `wb_ddr3_cc` (the cache in the SoC clock), the xsim simulation against the real MIG and DDR3 model, milestones |
| [board-nano20k.md](board-nano20k.md) | the Sipeed Tang Nano 20K board core (Gowin GW2AR-18C): vm2 on the USB UART of the BL616, the Gowin build flow, the clock ladder of the vm2 and what was checked |
| [psram.md](psram.md) | the embedded HyperRAM PSRAM of the Tang Nano 9K: controller written from the datasheet (`lib/wb_psram`), board findings and results |
| [spiflash.md](spiflash.md) | the SPI flash of the Tang Nano 9K and `wb_spiflash`, a read-only reader (only 9F, 05, 03), the probe tape `sfprobe`; run on the board: ID `85 60 16`, 4 MB, blank |
| [vt220-plan.md](vt220-plan.md) | idea, not built: a VT220-style text terminal on the HDMI output of the Tang Nano 9K |
| [board-nano9k.md](board-nano9k.md) | the Sipeed Tang Nano 9K board core (Gowin GW1NR-9C): vm2 on the USB UART of the BL702, differences from the Nano 20K, the clock ladder and what was checked |
| [panel.md](panel.md) | `wb_panel`: LEDs and keys over the serial link, protocol, `tools/cpu11_panel.py` |
| [board-qa7.md](board-qa7.md) | the QA7 board core (Artix-7): the clocks of the seven CPUs, the board tests, the microSD slot and RT-11 from the card on the DDR3 targets |
| [verification.md](verification.md) | how every block was checked, the commands, the results and what is not covered |
| [status.md](status.md) | what is ported or written, what is still a skeleton, the plan |

The diagrams are [Mermaid](https://mermaid.js.org/), GitHub and most Markdown viewers render them.

## Quick start

```sh
python3 -m venv .venv && .venv/bin/pip install fusesoc pyserial   # or use an existing FuseSoC venv
git clone https://github.com/yshestakov/cpu11.git deps/cpu11      # the CPU library, ignored by git
fusesoc --config fusesoc.conf core list | grep -E 'yshestakov|1801bm1'

# a block with its test bench
fusesoc --config fusesoc.conf run --build-root /tmp/b --target=sim yshestakov:wb:wb_uart_mux

# the SoC running the PDP-11 test program (a few minutes)
fusesoc --config fusesoc.conf run --build-root /tmp/b --target=sim_vm2     yshestakov:wb:wb_soc
fusesoc --config fusesoc.conf run --build-root /tmp/b --target=sim_vm2_mux yshestakov:wb:wb_soc
```

Always use a `--build-root` outside the repository. Simulation needs Icarus Verilog (`iverilog`, `vvp`).
