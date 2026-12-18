# Terasic DE0 board (`boards/de0`)

The DE0 (Cyclone III EP3C16F484C6) with the generic `wb_soc`: PDP-11 CPU, console, the virtual GPIO panel and
the other channels over one serial link on the RS-232 connector.

**Status: compiled and timed by Quartus II 13.0sp1 (2026-12-18), simulated, never on the board.** The vm2 target `vm2_mux`
fits the EP3C16F484C6 (3106 logic elements, 20 %; 134144 memory bits, 26 %; 60 pins) and meets timing at 100 MHz in TimeQuest
(worst setup slack +0.263 ns, hold +0.334 ns, slow 85 C model). The bitstream (`.sof`) was not programmed, the pin assignments were
not checked on a real board. How to build: see "Build with Quartus 13.0sp1" below.

## What is where

| Path | Content |
|------|---------|
| `boards/de0/de0.core` | the core `yshestakov:boards:de0`, targets `vm2_mux` (100 MHz), `vm2_mux_50` (50 MHz), `sim_vm2` |
| `boards/de0/rtl/de0_top.v` | the top, the port names of `xen/de0/rtl/de0_top.v` of cpu11 for the ports it uses |
| `boards/de0/rtl/de0_pll.v` | the four PLL modules (`de0_pll50/66/75/100`), Altera MegaWizard output copied unchanged from `xen/de0/rtl/de0_alib.v` of cpu11 |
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

## What was checked

| Check | Result |
|-------|--------|
| `fusesoc run --target=vm2_mux --setup yshestakov:boards:de0` | the Quartus project script: `Cyclone III`, `EP3C16F484C6`, top `de0`, the macros, 18 Verilog files, `source de0_pins.tcl`, `SDC_FILE`, `test.mem` copied into the project directory |
| `fusesoc run --target=sim_vm2 yshestakov:boards:de0` (about 45 minutes) | 18 checks, 0 errors: banner, LED0 follows SW0, INFO (10 LEDs, 13 keys, vm2, 100 MHz, de0), SW3 and BUTTON1 reported, LED8 follows BUTTON1, a virtual press of key 5, BUTTON0 resets the PDP-11, a virtual press of key 10 resets it too |
| `make ... all` in the container (Quartus II 13.0.1 Build 232 SP1, 2026-12-18), from a clean `--setup`, target `vm2_mux` | no errors; `EP3C16F484C6`: 3106 logic elements (20 %), 1272 registers, 134144 memory bits (26 %, two RAM lanes 2 x 65536 and six UART FIFOs), 60 pins, 1 of 4 PLLs; `.sof` of 496886 bytes. TimeQuest, slow 1200 mV 85 C: setup +0.263 ns (`clk[0]`) / +0.379 ns (`clk[1]`), hold +0.334 / +0.358 ns, recovery and removal positive, minimum pulse width positive, no unconstrained clocks; the 0 C model has more slack |
| `wb_mem` tests (`fusesoc run --target=sim` and `sim_byte_lanes yshestakov:wb:wb_mem`) | 7983 checks, 0 errors each; the three mutants of the byte-lane code are caught |
| 4 mutations of `de0_top.v` (reset ignores the virtual key, LED8 on the wrong key, timer from SW1, button polarity) | all 4 caught |
| `sim_vm2_panel` of `wb_soc` after adding `PANEL_XLEDS` | 16 checks OK |

Not checked: the pin assignments on a real board (the `.sof` was not programmed), the 7-segment and switch functions, the console on the RS-232 connector, the temperature or voltage margins (the slack at 100 MHz is 0.26 ns).

## Not decided or not done

- **Which CPUs.** Only the vm2 is a target. The other adapters work with the generic RAM, but vm1, vm3 and f11 had vendor
  RAM primitives in the original DE0 project (`*_alib.v`); a Quartus run has to show whether the inferred RAM is enough.
- **Timing.** The vm2 meets 100 MHz on the speed grade 6 device (+0.263 ns, 85 C model), so the fallback `vm2_mux_50` is not needed. The SDC
  (`derive_pll_clocks`, `derive_clock_uncertainty`, false paths for switches, buttons and UART) went through TimeQuest without unconstrained clocks; whether
  a higher clock closes was not tried.
- **Quartus version.** The original project is a Quartus II 12.1 one, this build used 13.0sp1. `$readmemh` initialises the inferred RAM
  through generated `.mif` files, checked against `test.mem` (see above); a newer Quartus (Prime Lite) was not tried.
- **The 7-segment display on the panel** (see [panel.md](panel.md)).
