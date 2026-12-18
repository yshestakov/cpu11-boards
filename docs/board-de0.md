# Terasic DE0 board (`boards/de0`)

The DE0 (Cyclone III EP3C16F484C6) with the generic `wb_soc`: PDP-11 CPU, console, the virtual GPIO panel and
the other channels over one serial link on the RS-232 connector.

**Status: compiled and timed by Quartus II 13.0sp1 and run on the board (2026-12-18, vm2 at 100 MHz).** The vm2 target `vm2_mux`
fits the EP3C16F484C6 (3106 logic elements, 20 %; 134144 memory bits, 26 %; 60 pins) and meets timing at 100 MHz in TimeQuest
(worst setup slack +0.263 ns, hold +0.334 ns, slow 85 C model). The `.sof` was programmed over JTAG (volatile, SRAM) and `tools/board_link_test.py` passes on the real board
through a USB-RS232 adapter (PL2303) at 460800 baud. How to build: see "Build with Quartus 13.0sp1" below.

## What is where

| Path | Content |
|------|---------|
| `boards/de0/de0.core` | the core `yshestakov:boards:de0`, targets `vm2_mux` (100 MHz), `vm2_mux_50` (50 MHz), `vm2_mux_dbg` (100 MHz with the debug module), `vm2_mux_120` and `vm2_mux_dbg_110` (the fastest that met timing, with the Quartus speed options), `sim_vm2` |
| `boards/de0/rtl/de0_top.v` | the top, the port names of `xen/de0/rtl/de0_top.v` of cpu11 for the ports it uses |
| `boards/de0/rtl/de0_pll.v` | the PLL modules: `de0_pll50/66/75/100`, Altera MegaWizard output copied unchanged from `xen/de0/rtl/de0_alib.v` of cpu11, and `de0_pll110` and `de0_pll120` (the 100 MHz module with other `altpll` ratios: 11/5 and 12/5, clk1 phase shifted by half a period) |
| `boards/de0/syn/de0_pins.tcl` | pin locations, I/O standards and fitter options: the lines of `xen/de0/syn/de0.qsf` for these ports (60 pins), plus `RESERVE_ALL_UNUSED_PINS "AS INPUT TRI-STATED"` so the unused SDRAM, flash, VGA, SD and GPIO pins are not driven |
| `boards/de0/syn/de0.sdc` | clocks (`derive_pll_clocks`, `derive_clock_uncertainty`), false paths for the switches, buttons and the UART |
| `boards/de0/tb/` | `de0_pll_model.v` (stand-in PLLs for the simulation) and `de0_tb.v` |

## Link to the host

```mermaid
flowchart LR
    subgraph DE0["DE0 board"]
        direction TB
        SOC["wb_soc (vm2) + wb_uart_mux"]
        RS["ADM3202 level shifter"]
        SOC <--> RS
    end
    RS <-- "RS-232, 460800 baud" --> USB["USB-RS232 adapter"]
    USB --> H["host: cpu11_mux.py run /dev/ttyUSB0 --baud 460800"]
```

The serial port of the DE0 is a real **RS-232** port (DB9, ±V levels), not a USB-UART: the host needs a USB-RS232
adapter (an FTDI based one is fine), a 3.3 V USB-UART connected to it would not work. The level shifter on the board is
specified up to 460 kbit/s, so the link runs at **460800 baud** instead of 921600 as on the QA7:

```sh
tools/cpu11_mux.py run /dev/ttyUSB0 --baud 460800 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid
```

At 100 MHz the link divisor is 217 (460829 baud, 0.006 % off); at 50 MHz it is 109 (458716 baud, 0.45 % off, `DE0_LINK_BAUD=458000`).
The channels are the same as on the QA7: 0 console, 1 reader (`DE0_READER=1`) or discarded, 2 echo, 3 panel.

## Switches, buttons, LEDs

The switches and buttons are the keys of the panel (13 keys, `boards/de0.json` of the WebUI describes them: 10 slide
switches and 3 push buttons). A key has the **effective** value: the board OR the virtual press of the host, so everything
can be done remotely. The physical inputs pass two flip-flops of the system clock first (they are asynchronous).

| Key | Pin | Function |
|-----|-----|----------|
| 0 | SW0 | enable the system timer (as in the original DE0 top; the PDP-11 test program prints 0 ticks while it is down) |
| 1 | SW1 | slow clock |
| 2 | SW2 | halt request |
| 3..9 | SW3..SW9 | no function (visible in the panel) |
| 10 | BUTTON0 | reset (a held virtual key holds the reset) |
| 11, 12 | BUTTON1, BUTTON2 | LED8, LED9 follow them |

LED0..LED7 are the status LEDs of the SoC (timer enable, slow clock, halt, ACLO, DCLO, system reset, power reset,
console interrupt); the panel reports 10 LEDs. The four 7-segment digits are the display registers of the SoC (not on the panel).

## Build with Quartus 13.0sp1

On the host `samar` Quartus II 13.0sp1 (Web Edition, supports Cyclone III) runs in a 32-bit podman container through the wrapper `q13.sh`
(`/tank/download/altera/docker`); the generated project is the current directory of the container. The generated Makefile takes a launcher prefix:

```sh
fusesoc --config fusesoc.conf run --build-root <dir> --target=vm2_mux --setup yshestakov:boards:de0
cd <dir>/yshestakov_boards_de0_0.1.0/vm2_mux-quartus
make EDALIZE_LAUNCHER="/usr/local/bin/q13.sh cmd" all     # project, quartus_map, fit, asm, sta: about 2 minutes
# result: yshestakov_boards_de0_0_1_0.sof, *.fit.summary, *.sta.summary
```

Two things were needed for Quartus II 13.0 (found by the first compile, both fixed in the repository):

| Problem | Cause | Fix |
|---------|-------|-----|
| `Error (10106): Verilog HDL Loop error at wb_mem.v(31): loop must terminate within 5000 iterations` | the RAM is cleared in an `initial` loop of 2**13 = 8192 iterations, the Quartus limit is 5000 | `syn/de0_quartus.tcl`: `VERILOG_CONSTANT_LOOP_LIMIT 65536` |
| `Can't fit design in device`: 110697 combinational blocks, 132364 registers, only 3072 memory bits | Quartus 13.0 did not infer a block RAM from `wb_mem`: a byte write as a part-select of one 16-bit array (`ram[a][7:0] <= ...`) makes it build the whole 16 KB RAM from registers (and synthesis took 6 minutes) | `wb_mem` with `WB_MEM_BYTE_LANES`: two byte-wide arrays, the style Quartus infers with byte enables. Opt-in (parameter of `wb_mem.core`, set by the DE0 targets), the default code and the QA7 (Vivado) netlists are unchanged |

The byte-lane version has the same ports and timing. `wb_mem.core` has the targets `sim` and `sim_byte_lanes`: `wb_mem_tb` checks 7983 reads and
writes (random addresses, random byte enables, the image) against a model, both pass; three mutations of the byte-lane code are caught. The initial content survives:
Quartus writes the RAM as two generated `.mif` files, and all 8192 words of them equal `test.mem`.

## Debugging with GDB (`vm2_mux_dbg`)

The target `vm2_mux_dbg` is `vm2_mux` with `DE0_DEBUG=1`: the debug module [`wb_dbg`](wb-dbg.md) on channel 4 of the link (5 channels) and the counting loop of the
debug demo image in the RAM. It needs no board-specific code (`wb_soc` does it); the vm2 core, RAM and link are the same.

```sh
# build and program as above with --target=vm2_mux_dbg, then:
tools/cpu11_mux.py run /dev/ttyUSB0 --baud 460800 --channels 5 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid &
tools/cpu11_gdb.py --dev /tmp/cpu11/ch4 --listen 127.0.0.1:3367 &
gdb -x gdb-port/pdp11.gdbinit -ex "target remote 127.0.0.1:3367"     # the PDP-11 GDB of gdb-port/
tools/board_dbg_test.py                                               # the automatic test (add --soak for the long one)
```

Quartus II 13.0sp1 (2026-12-18): 7743 logic elements (50 %), 135168 memory bits (26 %), setup slack +0.349 ns / +0.597 ns (`clk[1]` / `clk[0]`, slow 85 C model),
minimum slack over all analyses +0.119 ns. On the board: `tools/board_dbg_test.py` passes (attach, 10 Ctrl-C stops, 5 breakpoint stops with R0 counting, a free-run write
watchpoint, 64 bytes of memory, a register write), and a GDB session shows the architecture `pdp11`, the registers in octal, the disassembly of the loop (`inc r0`,
`mov r0,*$3000`, `br`), `stepi`, `break *01010` with `continue` (R0 +1 at each stop), `watch *(short*)03000` (old and new value at each stop), memory and register writes.
The long run `tools/board_dbg_test.py --soak` (2026-12-18, 2 minutes) passes too: 300 Ctrl-C stops at random moments (0 bad), 200 breakpoint stops (0 bad), 100 free-run write watchpoint stops with R0 +1 each time (0 bad), 40 random memory blocks of 1..1024 bytes (0 bad).
A GDB session with a program compiled by `pdp11-aout-gcc` 15.2.0 (`gdb-port/example/main.c`, `-mbm2`): `load` at 0x1000, `break add` (stops at `add+8`), `bt`, `finish`, `watch *(short*)&counter` (0 to 1, 1 to 3, 3 to 6) all work.

## Clocks above 100 MHz

Worst setup slack (ns, slow 85 C model; the minimum over all analyses incl. hold is in brackets where it differs), Quartus II 13.0sp1, EP3C16F484C6 (speed grade 6).
The vm2 closes timing at 100 MHz with the default options (+0.263 ns plain, +0.349 ns with `wb_dbg`) but not much above; with the options of `syn/de0_speed.tcl`
(`OPTIMIZATION_TECHNIQUE SPEED`, physical synthesis of combinational logic, register duplication and retiming with extra effort, maximum router effort, `speed` fileset)
it goes much higher:

| Clock | PLL | plain, default options | plain, speed options | with `wb_dbg`, default | with `wb_dbg`, speed options |
|-------|-----|------------------------|----------------------|------------------------|------------------------------|
| 100 MHz | `de0_pll100` | +0.263 | | +0.349 | |
| 105 MHz | 21/10 | -0.160 | +0.141 | +0.036 | +0.129 |
| 110 MHz | 11/5 | -0.486 | +0.172 | -0.648 | **+0.134** |
| 115 MHz | 23/10 | | +0.135 | | -0.376 |
| 120 MHz | 12/5 | -1.266 | **+0.128** | -1.578 | |
| 125 MHz | 5/2 | -2.062 | -0.198 | -1.704 | |
| 133 MHz | 8/3 | | -1.076 | | |

Targets (the others were experiments and are not kept): **`vm2_mux_120`** (3444 logic elements, 22 %, +0.128 ns) and **`vm2_mux_dbg_110`** (8118 logic elements, 53 %, +0.134 ns),
both with the speed options; the rebuild of the cleaned targets gave the same numbers. The margin is thin (0.13 ns) and the compile takes longer; any change of the RTL can move it.
On the board (2026-12-18): `vm2_mux_120`: `tools/board_link_test.py` passes all 9 checks (100 digits of PI), `cpu11_panel.py info` reports `system clock 120 MHz`;
`vm2_mux_dbg_110`: `tools/board_dbg_test.py --soak` passes (300 Ctrl-C stops, 200 breakpoint stops, 100 free-run watch stops, 40 memory blocks: 0 bad).
Link: 120 MHz gives divisor 260 (461538 baud, +0.16 %), 110 MHz divisor 239 (460251 baud, -0.12 %).
The `wb_dbg` costs 10 MHz here (120 to 110), as it costs clock on the QA7 for the vm1 and f11 ([board-qa7.md](board-qa7.md)).

## What was checked

| Check | Result |
|-------|--------|
| `fusesoc run --target=vm2_mux --setup yshestakov:boards:de0` | the Quartus project script: `Cyclone III`, `EP3C16F484C6`, top `de0`, the macros, 18 Verilog files, `source de0_pins.tcl`, `SDC_FILE`, `test.mem` copied into the project directory |
| `fusesoc run --target=sim_vm2 yshestakov:boards:de0` (about 45 minutes) | 18 checks, 0 errors: banner, LED0 follows SW0, INFO (10 LEDs, 13 keys, vm2, 100 MHz, de0), SW3 and BUTTON1 reported, LED8 follows BUTTON1, a virtual press of key 5, BUTTON0 resets the PDP-11, a virtual press of key 10 resets it too |
| `make ... all` in the container (Quartus II 13.0.1 Build 232 SP1, 2026-12-18), from a clean `--setup`, target `vm2_mux` | no errors; `EP3C16F484C6`: 3106 logic elements (20 %), 1272 registers, 134144 memory bits (26 %, two RAM lanes 2 x 65536 and six UART FIFOs), 60 pins, 1 of 4 PLLs; `.sof` of 496886 bytes. TimeQuest, slow 1200 mV 85 C: setup +0.263 ns (`clk[0]`) / +0.379 ns (`clk[1]`), hold +0.334 / +0.358 ns, recovery and removal positive, minimum pulse width positive, no unconstrained clocks; the 0 C model has more slack |
| `wb_mem` tests (`fusesoc run --target=sim` and `sim_byte_lanes yshestakov:wb:wb_mem`) | 7983 checks, 0 errors each; the three mutants of the byte-lane code are caught |
| the `.sof` on the DE0 (`quartus_pgm -c "USB-Blaster[1-2]" -m jtag -o "p;<name>.sof"`, 2 s), the bridge `cpu11_mux.py run /dev/ttyUSB0 --baud 460800 --channels 4`, 2026-12-18 | the link synchronises over RS-232; `tools/board_link_test.py` passes all 9 checks (channel 2 echo of text, ESC/0xFF/0x80, all 256 values and 20000 random bytes; warm and power reset over the link; the banner, typing `0`, the PDP-11 calculating 30 digits of PI; channel 1 silent). `cpu11_panel.py info`: `board de0, CPU vm2, system clock 100 MHz, 10 LEDs, 13 keys`; a held virtual key 11 (BUTTON1) lights LED8, the release clears it |
| 4 mutations of `de0_top.v` (reset ignores the virtual key, LED8 on the wrong key, timer from SW1, button polarity) | all 4 caught |
| `sim_vm2_panel` of `wb_soc` after adding `PANEL_XLEDS` | 16 checks OK |

Not checked: the physical switches and buttons and the 7-segment digits (only what the panel reports), hours of running, the temperature or voltage margins (the slack at 100 MHz is 0.26 ns), the paper tape reader (`DE0_READER`) and a GDB session.

## Not decided or not done

- **Which CPUs.** Only the vm2 is a target. The other adapters work with the generic RAM, but vm1, vm3 and f11 had vendor
  RAM primitives in the original DE0 project (`*_alib.v`); a Quartus run has to show whether the inferred RAM is enough.
- **Timing.** The vm2 meets 100 MHz on the speed grade 6 device (+0.263 ns, 85 C model), so the fallback `vm2_mux_50` is not needed, and 120 MHz with the speed options
  (see "Clocks above 100 MHz"). The SDC (`derive_pll_clocks`, `derive_clock_uncertainty`, false paths for switches, buttons and UART) went through TimeQuest without unconstrained clocks.
  Fitter seeds and other CPUs were not tried.
- **Quartus version.** The original project is a Quartus II 12.1 one, this build used 13.0sp1. `$readmemh` initialises the inferred RAM
  through generated `.mif` files, checked against `test.mem` (see above); a newer Quartus (Prime Lite) was not tried.
- **The 7-segment display on the panel** (see [panel.md](panel.md)).
