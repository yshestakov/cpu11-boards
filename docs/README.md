# cpu11-boards documentation

Wishbone peripheral library and board support for the PDP-11 CPU replicas of
[cpu11](https://github.com/yshestakov/cpu11), packaged as FuseSoC cores.

| Document | What is in it |
|----------|---------------|
| [architecture.md](architecture.md) | repository layers, the `wb_soc` SoC, address map, bus and interrupt flow, clocks and resets |
| [uart-mux.md](uart-mux.md) | `wb_uart_mux`: one serial link for several byte-stream channels, frame format, commands, state machines |
| [bootloader.md](bootloader.md) | the PDP-11 bootstrap loader, the paper tape reader on channel 1, start conventions, tape format, `--lda` |
| [reset-control.md](reset-control.md) | `wb_rst` and the supervisor reset requests, reset sequence, start address and boot mode |
| [host-tools.md](host-tools.md) | `tools/cpu11_mux.py`, the host side of the multiplexer |
| [rt11-plan.md](rt11-plan.md) | notes for a decision: RT-11 `.OBJ`/`.OLB` formats and linking with RT-11 libraries (DECUS C) in binutils, ELF/DWARF for source level debugging (nothing implemented) |
| [gdb-port.md](gdb-port.md) | the PDP-11 port of GDB (C1): what it does, how to build it (`gdb-port/build.sh`), a session on a board, the a.out reader, tests, what does not work |
| [gdb-host.md](gdb-host.md) | the host side of the GDB work (stage 1): RSP server, light client, the Python model of the module, tests, how to try it with `--demo` |
| [wb-dbg.md](wb-dbg.md) | **specification**: the debug module's transport frames, commands and registers (nothing implemented) |
| [gdb-plan.md](gdb-plan.md) | **plan, not implemented**: GDB remote debugging of the PDP-11 SoCs with a debug module in the fabric (hardware breakpoints, watchpoints, Ctrl-C), why stock GDB cannot be the client, the per-CPU facts and the decisions needed |
| [board-de0.md](board-de0.md) | the Terasic DE0 board core: RS-232 link, switches and buttons as panel keys, what was and was not checked (no Quartus yet) |
| [mem_ctrl.md](mem_ctrl.md) | Notes for adapting the OpenCores `mem_ctrl` (SDR SDRAM) and giving it FuseSoC metadata: what it is, what it is not for, a plan, the risks |
| [bootrom.md](bootrom.md) | The boot ROM `wb_bootrom` at 0173000 with an absolute (.lda) loader that does not modify itself, how each of the seven CPUs is started from it, the tests |
| [ddr3.md](ddr3.md) | DDR3 on the QA7: the MIG configuration, the Wishbone bridge `wb_ddr3` (write-back cache) and its xsim simulation against the real MIG and DDR3 model, milestones |
| [de0-notes.md](de0-notes.md) | notes for continuing on the DE0: what carries over from the QA7 work (tools, lessons, clocks), the differences, first steps on the new machine |
| [board-nano20k.md](board-nano20k.md) | the Sipeed Tang Nano 20K board core (Gowin GW2AR-18C): vm2 on the USB UART of the BL616, the Gowin build flow, the clock ladder of the vm2 and what was checked |
| [panel.md](panel.md) | `wb_panel`: LEDs and keys over the serial link, protocol, `tools/cpu11_panel.py` |
| [board-qa7.md](board-qa7.md) | the QA7 board core: pins, clock, build result, how to run |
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
