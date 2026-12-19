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
| `lib/wb_common/` | `wb_common.vh` (bus constants), `wb_intercon` (1 master → N slaves) |
| `lib/wb_<uart,vic,rst,timer,mem,gpio>/` | One core per peripheral, `rtl/<name>.v`, targets `default`, `lint` (`wb_rst`, `wb_uart`, `wb_vic` also `sim`) |
| `lib/wb_uart_mux/` | `wb_uart_mux`: N byte-stream channels over one serial link, escape framing (`DLE` 0x10 default: `ESC ESC` literal, `ESC 0x80+n` select channel, `ESC 0xFF` resync, `ESC 0xFE` / `0xFD` warm / power reset request pulses `rst_req_o` / `pwr_req_o` for `wb_rst` `sup_rst_i` / `sup_pwr_i`, `ESC 0xFC` asks the mux to resync its direction), per-channel FIFOs that drop and count on overflow; `--target=sim` |
| `lib/wb_pc11r/` | `wb_pc11r`: PC11 paper tape reader (PRS 17777550, PRB 17777552), channel 1 of the mux with the request-token / one-byte-answer protocol (`--target=sim`) |
| `docs/` | Documentation with Mermaid diagrams: architecture, uart-mux, reset-control, host-tools, verification, status. Keep it in sync with the code |
| `tools/` | `board_boot_test.py`: boot test of the QA7 target `vm2_boot` (bridge with `--lda lib/soc/tst/boot_test.tape` running); `boot_loader.py` (tests: `test_boot_loader.py`): bootstrap loader RAM images and bootstrap-format tapes (with the restore stub: the loader modifies itself and is reusable only with it) (`lib/soc/tst/build_boot_test.py` rebuilds `boot_<cpu>.mem` and the test tape); `board_link_test.py` (`--program pi|t11`): link and PDP-11 test on a board (needs the bridge running); `cpu11_mux.py`: host side of `wb_uart_mux` (pyserial, one PTY per channel, `reset` subcommand, SIGUSR1/2 reset requests, optional `--pidfile`); `test_cpu11_mux.py`: unit tests, bridge against a model of the FPGA, cross check with the Verilog wire dumps (`CPU11_MUX_SIM_DIR`) |
| `lib/cpu_adapt/` | `cpu_adapt_<cpu>` adapters from the cpu11 `<cpu>_wb` masters to the library bus; flag `cpu_<name>` |
| `lib/soc/` | `wb_soc`: generic SoC (adapter + intercon + peripherals) |
| `boards/<board>/` | `<board>.core`, `rtl/` (top, PLL, vendor RAM), `syn/` (constraints, tool scripts). Done: `boards/qa7` (Vivado, targets `vm2_mux`, `vm3_mux`, `am4_mux`, `vm2_boot`, `vm3_boot`, `am4_boot` run on the board; `vm2_mux_100` was built and run too; `f11_mux`, `f11_boot`, `t11_mux`, `t11_boot` ran on the board too; the t11 does not restart reliably after a reset, see docs/bootloader.md)); `boards/de0` (Quartus II 13.0sp1 in a podman container on the host `samar`, wrapper `q13.sh`; Cyclone III): all seven CPUs, plain and with `wb_dbg` (`<cpu>_mux_<MHz>`, `<cpu>_mux_dbg_<MHz>`, 65 to 120 MHz), compiled, timed and run on the board; the vm1 needs `de0_vm1_vcram.v` with the initial content of its register RAM; ask the user before programming the board; see docs/board-de0.md |
| `sim/`, `tst/`, `docs/` | Shared SoC testbench, PDP-11 test images, documentation |

VLNV: `yshestakov:wb:<component>:<ver>` for the library, `yshestakov:boards:<board>:<ver>` for boards.

## Status

`wb_rst`, `wb_uart` and `wb_vic` are **ported** (`wb_rst` is `wbc_rst` plus the supervisor inputs `sup_rst_i` / `sup_pwr_i`, identical to it when they are low;
`wb_uart` / `wb_vic` identical to `wbc_uart` / `wbc_vic`; proven by lock-step test benches against the originals, `--target=sim`;
`wb_rst` has no bus port: it is the clock/reset/strobe source, not a Wishbone slave; `wb_uart` keeps the original ports, address decoding is up to the interconnect). `wb_intercon`, `wb_mem` (from `wbc_mem_generic`), `wb_gpio` (the display registers of the old SoCs), `wb_pc11r`, `cpu_adapt_vm1`, `cpu_adapt_vm2`, `cpu_adapt_lsi`, `cpu_adapt_vm3`, `cpu_adapt_am4`, `cpu_adapt_f11`, `cpu_adapt_t11` and `wb_soc`
are **written** and run the vm2 and vm1 test programs (`--target=sim_vm2` / `sim_vm1` of `wb_soc`; vm1: 55 lines identical to the old `wbc_vm1` SoC; vm2: its 40 `tty:` lines, the banner `**Press zero to start PI calculation..**`, are identical to the old
`wbc_lib --target=cpu_vm2`; both then idle until the 5 ms limit because the test waits for a key, nothing drives the
UART input; each run takes 6-10 minutes). All `cpu_adapt_*` share one port list (see `cpu_adapt_vm2.v`);
`wb_timer` is a **skeleton**: ports and wiring exist and elaborate with Icarus,
there is no function yet (`wb_timer` returns 0/ack). Say so when reporting;
never describe a skeleton as working. `boards/qa7` was loaded onto the real board and tested (`tools/board_link_test.py`); `boards/de0` was compiled with Quartus and run on the real DE0 for all seven CPUs (`tools/board_link_test.py`, `tools/board_dbg_test.py --soak`, GDB sessions), with thin timing margins (see docs/board-de0.md).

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

Vendor tools: Vivado 2023.2 at `/opt/xilinx/Vivado/2023.2` (`. settings64.sh`); Quartus is not installed; check Gowin
and others with `--setup` only and say plainly that nothing was built. Never claim a bitstream was built when it was not.

## Conventions

- Keep `deps/cpu11` pointing at a known commit/tag in `fusesoc.conf` (`sync-version`) once the library is used by a board.
- Small commits: one component or one board per commit. Do not commit `build/`, `deps/`, bitstreams, vendor project
  directories or logs.
- Keep `README.md` in sync with layout, cores and targets.
- Don't modify files the user has not asked about; pre-existing uncommitted changes belong to the user.
