# Terasic DE0 board (`boards/de0`)

The Terasic DE0 (Cyclone III EP3C16F484C6) runs all seven CPUs through the generic `wb_soc` with the console, the virtual panel and the other channels over one RS-232 link, from block RAM and from the SDRAM chip, with a microSD socket and RT-11 from the card on six CPUs.
This page is the board layer, the clocks found for each CPU, the SD card, the faster clocks with the SDRAM cache in its own clock, and what was checked.

**Status (2026-12-31).** The DE0 runs all seven CPUs (vm1, vm2, vm3, lsi, t11, f11, am4) and, on the SDRAM of the board, six of them (not the t11) boot **RT-11 from a microSD card**:
- **Block RAM targets** (2026-12-18/19): each CPU without and with the debug module `wb_dbg`, compiled and timed by Quartus II 13.0sp1, programmed over JTAG (volatile, SRAM) and tested on the board through a USB-RS232 adapter (PL2303) at 460800 baud: the link test (`tools/board_link_test.py`), the debug soak (`tools/board_dbg_test.py --soak`) and a GDB session. All 14 pass. See "The seven CPUs on the DE0" and "Build with Quartus 13.0sp1".
- **RAM in the SDRAM chip** (8 MB, 2026-12-20, [mem_ctrl.md](mem_ctrl.md)): `<cpu>_sdram_rom` (the program is a tape loaded through the boot ROM), the cache and the controller at 100 MHz, the SoC at 50 MHz.
- **The SD card socket** (2026-12-25 to 12-31): `<cpu>_sdram_sd` (register tapes) and `<cpu>_sdram_sd_rom_cp` (the `SD.SYS` configuration of `wb_sdio`, RT-11 from a 64 GB SDXC card; the card at 12.5 MHz, because writes fail at 25 MHz). See "The SD card socket".
- **Faster CPUs on the SDRAM** (2026-12-31): the SoC at 66.7 to 110 MHz with the SD controller in its own clock (`_f80_as`), and with the cache in the clock of the SoC against the 100 MHz of the SDRAM controller (`_cc<MHz>_as`, `wb_sdram_sdc_cc`). See "The SoC at 80 MHz" and "The cache in the clock of the SoC".

## What is where

| Path | Content |
|------|---------|
| `boards/de0/de0.core` | the core `yshestakov:boards:de0`: for each CPU `<cpu>_mux_<MHz>` (plain) and `<cpu>_mux_dbg_<MHz>` (with `wb_dbg`) at the best clock found (table below), `vm2_mux` (100 MHz), `vm2_mux_50`, `vm2_mux_dbg` (100 MHz), and `sim_vm2`; the SDRAM targets `<cpu>_sdram_rom`, `vm2_sdram` (+ `_dbg`), `<cpu>_sdram_sd`, `<cpu>_sdram_sd_rom_cp`, `<cpu>_sdram_sd_rom_cp_f80_as` (vm3 and the others; the am4 `_f67_as`) and `<cpu>_sdram_sd_rom_cp_cc<MHz>_as` (the cache in the clock of the SoC) |
| `boards/de0/rtl/de0_top.v` | the top, the port names of `xen/de0/rtl/de0_top.v` of cpu11 for the ports it uses |
| `boards/de0/rtl/de0_pll.v` | the PLL modules: `de0_pll50/66/75/100`, Altera MegaWizard output copied unchanged from `xen/de0/rtl/de0_alib.v` of cpu11, and `de0_pll65/70/85/90/95/105/110/115/120` (the 100 MHz module with other `altpll` ratios, e.g. 11/5 for 110 MHz; clk1 is the copy phase shifted by half a period) |
| `boards/de0/rtl/de0_pll_sdram.v`, `de0_pll_sdram_f.v`, `de0_pll_soc.v` | the PLLs of the SDRAM targets: the cache and the controller at 100 MHz with the SoC at 50 MHz; one clock F for the SoC, the cache and the controller (`DE0_SDRAM_FAST`, macros of `syn/de0_fast_<MHz>.v`) with a 50 MHz clock for the SD controller; the SoC clock and the 50 MHz of the SD controller on their own PLL next to the 100 MHz one (`DE0_SDRAM_CC`) |
| `boards/de0/rtl/de0_vm1_vcram.v` | the register file RAM of the vm1 (module `vm1_vcram`) for Quartus, with the initial content of the generic one; used with the flag `ram_vendor` of the vm1 core (see below) |
| `boards/de0/syn/de0_pins.tcl` | pin locations, I/O standards and fitter options: the lines of `xen/de0/syn/de0.qsf` for these ports (60 pins), plus `RESERVE_ALL_UNUSED_PINS "AS INPUT TRI-STATED"` so the unused SDRAM, flash, VGA, SD and GPIO pins are not driven |
| `boards/de0/syn/de0_quartus.tcl` | Quartus settings that are not pins: `VERILOG_CONSTANT_LOOP_LIMIT 65536` |
| `boards/de0/syn/de0_speed.tcl` | the speed options of the Quartus compile (fileset `speed`, used by `vm2_mux_120` and `vm2_mux_dbg_110`). It was missing from `main` for a while (added by `ba36a2e` of the branch `feat/improve-de0-board`, which did not reach `main`, while `de0.core` listed it) and was restored byte for byte on 2026-12-31 (#86); the setup of both targets works, the Quartus builds of `vm2_mux_120` and `vm2_mux_dbg_110` were not repeated since |
| `boards/de0/syn/de0_macros_<cpu>.tcl` | the string macros with the ROM file names of the lsi, f11 and am4 (FuseSoC cannot pass a value with quotes to Quartus, so they are set here) |
| `boards/de0/syn/de0.sdc` | clocks (`derive_pll_clocks`, `derive_clock_uncertainty`), false paths for the switches, buttons and the UART |
| `boards/de0/syn/de0_sdram_pins.tcl`, `de0_sd_pins.tcl`, `de0_sdram.sdc`, `de0_sdram_phase.v` | the pins of the SDRAM chip and of the SD socket; the SDRAM pins are not timed and the multicycle paths of the address registers of the controller; the phase of the chip clock (0 ps) |
| `boards/de0/syn/de0_sdram_fast.sdc`, `de0_sdram_cc.sdc`, `de0_fast_<MHz>.v` | the clock groups of the SD clock (read after `de0.sdc`, which derives the PLL clocks), and of the three groups of the `_cc` targets; the clock macros of a target (`DE0_F_MUL`, `DE0_F_DIV`, `DE0_F_HALF`) |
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

The switches and buttons are the keys of the panel (13 keys, `tools/panel_web/boards/de0.json` of the WebUI describes them: 10 slide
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

## The seven CPUs on the DE0

Every target is the SoC of `wb_soc` with the CPU adapter `cpu_adapt_<cpu>` on the top `de0_top.v`; the CPU differs by the parameters of the target (CPU id, RAM size, display registers,
register block, start word) and by its ROM files, the same ones as on the QA7 ([board-qa7.md](board-qa7.md)). Quartus II 13.0sp1, EP3C16F484C6 (speed grade 6), the Quartus speed options of
`syn/de0_speed.tcl` (`OPTIMIZATION_TECHNIQUE SPEED`, physical synthesis with register duplication and retiming, maximum router effort). The table gives the **fastest clock found
that met timing and passed the board tests**, slack in ns (slow 85 C model; "setup slack" is the worst setup slack of the two clocks `clk[0]`/`clk[1]` of the PLL, "min. slack" the minimum over all
analyses including hold):

| CPU | without `wb_dbg`: target, clock | logic elements | setup slack | min. slack | with `wb_dbg`: target, clock | logic elements | setup slack | min. slack |
|-----|----------------------------------|----------------|-------------|------------|-------------------------------|----------------|-------------|------------|
| vm1 | `vm1_mux_95`, **95 MHz** | 3,104 (20 %) | +0.916 | +0.158 | `vm1_mux_dbg_105`, **105 MHz** | 7,983 (52 %) | +0.162 | +0.157 |
| vm2 | `vm2_mux_120`, **120 MHz** | 3,444 (22 %) | +0.290 | +0.128 | `vm2_mux_dbg_110`, **110 MHz** | 8,118 (53 %) | +0.134 | +0.134 |
| vm3 | `vm3_mux_95`, **95 MHz** | 5,338 (35 %) | +0.350 | +0.132 | `vm3_mux_dbg_95`, **95 MHz** | 9,884 (64 %) | +0.556 | +0.130 |
| lsi | `lsi_mux_85`, **85 MHz** | 2,772 (18 %) | +0.353 | +0.119 | `lsi_mux_dbg_90`, **90 MHz** | 7,512 (49 %) | +0.076 | +0.076 |
| t11 | `t11_mux_95`, **95 MHz** | 2,631 (17 %) | +0.266 | +0.131 | `t11_mux_dbg_95`, **95 MHz** | 7,228 (47 %) | +0.505 | +0.150 |
| f11 | `f11_mux_115`, **115 MHz** | 5,259 (34 %) | +0.137 | +0.137 | `f11_mux_dbg_120`, **120 MHz** | 10,491 (68 %) | +0.007 | +0.007 |
| am4 | `am4_mux_65`, **65 MHz** | 2,722 (18 %) | +0.539 | +0.141 | `am4_mux_dbg_70`, **70 MHz** | 7,055 (46 %) | +0.256 | +0.187 |

All 14 have no critical warnings and no unconstrained clocks. 15408 logic elements and 516096 memory bits are the capacity of the device. The margins are thin (0.1 to 0.2 ns, the f11 with `wb_dbg`
only 7 ps): the Quartus result is reproducible (the rebuilt targets give the same numbers, and bitstreams of the same target differ only in 32 bytes of header), but any change of the RTL can move it.
`vm2_mux_120` and `vm2_mux_dbg_110` are described under "Clocks of the vm2 above 100 MHz"; with the default options (without `de0_speed.tcl`) the vm2 closes 100 MHz only
(`vm2_mux`, `vm2_mux_dbg`, `vm2_mux_50`).

### The clock search

Each CPU was built at a ladder of clocks (50, 60, 65, 70, 75, 80, 85, 90, 95, 100, 105, 110, 115, 120, 125, 130, 140, 150 MHz as far as it was useful), plain and with `wb_dbg`; one build takes 2 to 5 minutes.
"Met" means no negative slack in setup or hold; for a failure the worst slack is in brackets (ns). The fitter is noisy (a build at a higher clock can meet timing while a lower one fails by a few
tens of ps), so the boundary is not sharp; the targets are the highest clock that met and passed on the board.

| CPU, variant | met timing at (MHz) | failed at (MHz, worst slack) |
|--------------|---------------------|------------------------------|
| vm1 | 75, 80, 85, 90, **95** | 100 (-0.32), 120 (-0.95), 125 (-1.21), 130 (-1.65), 140 (-1.86), 150 (-2.29) |
| vm1 with `wb_dbg` | 75, 100, **105** | 110 (-0.15), 115 (-0.57), 120 (-0.85), 125 (-0.86), 130 (-1.61), 140 (-1.87) |
| vm2 | 50, 100, 105, 110, 115, **120** (speed options; 100 MHz with the default ones) | 125 (-0.20), 133 (-1.08) |
| vm2 with `wb_dbg` | 100, 105, **110** | 115 (-0.38), 120 (-1.58), 125 (-1.70) |
| vm3 | 75, 85, 90, **95** | 100 (-0.25), 120 (-2.39), 140 (-3.14) |
| vm3 with `wb_dbg` | 75, 85, 90, **95** | 100 (-0.52), 120 (-2.32), 140 (-3.31) |
| lsi | 75, **85** | 90 (-0.03), 95 (-0.58), 100 (-0.91), 120 (-3.00), 140 (-4.08) |
| lsi with `wb_dbg` | 75, 85, **90** | 95 (-0.11), 100 (-1.27), 120 (-2.66), 140 (-3.86) |
| t11 | 75, 85, 90, **95** | 100 (-0.57), 120 (-2.91), 140 (-3.82) |
| t11 with `wb_dbg` | 75, 85, 90, **95** | 100 (-0.27), 120 (-2.28), 140 (-2.87) |
| f11 | 75, 100, 110, **115** | 120 (-0.34), 125 (-0.37), 130 (-0.74), 140 (-1.46) |
| f11 with `wb_dbg` | 75, 100, 110, 115, **120** | 125 (-0.34), 130 (-0.52), 140 (-1.22) |
| am4 | 50, 60, **65** | 70 (-0.10), 75 (-1.10) |
| am4 with `wb_dbg` | 50, 60, 65, **70** | 75 (-0.17) |

The vm2 rows combine builds with the default options and with the speed options, see "Clocks of the vm2 above 100 MHz"; all the other rows are with the speed options.

What limits the clock: the **am4** is by far the slowest on this device (65 to 70 MHz; its microcode ROM into the sequencer), the **lsi** next (85 to 90 MHz), then the **vm3** and **t11** (95 MHz),
the **vm1** (95 MHz; its half-cycle paths between the two clock phases), the **f11** (115 to 120 MHz) and the **vm2** (110 to 120 MHz). The debug module costs the vm2 10 MHz (120 against 110); for the others the variant with `wb_dbg` met the same clock or a few MHz more
(vm1 105 against 95, lsi 90 against 85, am4 70 against 65, f11 120 against 115, vm3 and t11 equal): that is the fitter's noise, not a gain from `wb_dbg`, so nothing measurable is lost. The order differs from the QA7 (Artix-7), where the vm1 and the f11 are the fastest and the am4 and lsi
run at 85 MHz: the Cyclone III is slower and its fitter finds different critical paths.

### What each CPU needed

- **vm1: the register RAM must be initialised.** The register file of the vm1 is a 64-word RAM (`vm1_vcram`) whose first words are zero but whose words 16 to 63 hold the constant and vector generator
  of the microcode (23 non-zero words). The generic module of the vm1 core writes the array from two `always` blocks and sets the content in an `initial` block: Quartus rejects that ("Can't resolve multiple constant drivers"),
  Vivado accepts it. The vm1 core has the flag `ram_vendor` (leave out the generic module, the board provides its own), and `boards/de0/rtl/de0_vm1_vcram.v` is the board's module: one `always` block for both write ports, asynchronous read like the generic one,
  **and the initial content of the generic one**. Two earlier versions started with zeros (the Altera `altsyncram` of the original DE0 project, which reads a `.mif` from a path that is not in the project, and a zero-filled copy of the generic code): they
  compiled, met timing and the link worked, but the CPU did not run (no banner; the debug module reported the CPU parked but did not answer register reads), and the timing numbers were meaningless because the logic of the constants had been optimised away
  (they showed 140 MHz; with the content the vm1 stops at 95 MHz). If a CPU's link works and it does not run, check the initial content of its RAMs first.
- **lsi, f11, am4: ROM file names.** The cores read their microcode with `$readmemb` from files named by string macros (`LSI11_FILE_MICROM`, `F11_FILE_MICROM_000..002`, `M4_FILE_MICROM`). FuseSoC writes macros to the Quartus project script
  without escaping, so a value with quotes breaks the script; they are set by `syn/de0_macros_<cpu>.tcl` with escaped quotes. The ROM files are copied into the project directory by the cores.
- **vm3, f11: 32 KB RAM** (`DE0_MEM_AW=14`) and the display registers at the address of the QA7 (`DE0_GPIO_ADDR`, `_AMASK`, `_SEL`: 1 for the vm3, 0 for the f11). The vm3 MMU RAM and the f11 `dc_mmu` are inferred from the generic modules (the flag
  `ram_vendor` is not needed for them); the f11 uses 5259 logic elements, the debug variant 10491 (68 %).
- **t11: no bus timeout**, so unmapped addresses are acknowledged (`DE0_ACK_UNMAPPED=1`), the IREQ/IVEC registers (`DE0_CPU_REGS=2`) and the start word 5 (`DE0_START=5`, the BSEL pins: start at address 0), as on the QA7. The link test
  with `--program t11` (warm and power reset over the link) passes on the DE0.
- **The panel** reports the clock in a nibble `(MHz - 50) / 5`, valid for 50 to 125 MHz: all the targets are inside that range (65 reads as 65, 70 as 70 ...); a build above 125 MHz would be reported wrongly (a bitstream built after 2026-12-19 also sends the exact clock as a record, op 7, see docs/panel.md; the bitstreams of this table were not rebuilt with it).
- All the targets use `WB_MEM_BYTE_LANES` (see "Build with Quartus 13.0sp1") and the loop limit of `de0_quartus.tcl`.

### Tests on the board

Each target was programmed (`quartus_pgm`, 2 s), the bridge started (`cpu11_mux.py run /dev/ttyUSB0 --baud 460800`, 4 channels, 5 with `wb_dbg`) and:

| Targets | Test | Result |
|---------|------|--------|
| the 7 plain ones | `tools/board_link_test.py` (the t11 with `--program t11`): echo of text, ESC/0xFF/0x80, all 256 values and 20000 random bytes on channel 2; warm and power reset over the link with the banner of the CPU; typing `0`; the PDP-11 calculating 30 digits of PI; channel 1 silent | 9 of 9 checks pass on all 7 |
| the 7 with `wb_dbg` | `tools/board_dbg_test.py --soak`: attach, 10 Ctrl-C stops, 5 breakpoint stops with R0 counting, a free-run write watchpoint, 64 bytes of memory, a register write, then 300 Ctrl-C stops, 200 breakpoint stops, 100 free-run watchpoint stops (R0 +1 each time) and 40 random memory blocks | 11 of 11 checks pass on all 7, 0 bad in every run |
| the 7 with `wb_dbg` | a GDB session with the PDP-11 GDB (`gdb-port/`): `target remote`, `info registers`, `x/2i $pc`, 3 x `stepi`, `info registers` | architecture `pdp11`, the registers in octal, the demo loop disassembled (`inc r0`, `mov r0,*$3000`, `br`), three steps go once round the loop (`pc` back, `r0` +1), on all 7 |

The vm2 was tested more (a C program compiled by `pdp11-aout-gcc` 15.2.0 loaded with `load`, `break add`, `bt`, `finish`, a watchpoint: see "Debugging with GDB"). The bitstreams were tested before the
final rebuild from the cleaned sources; the rebuilt targets have identical logic element counts and slacks and the same `.sof` apart from 32 header bytes.
The panel (`tools/cpu11_panel.py info`) reports each board, CPU and system clock.

## Build with Quartus 13.0sp1

`tools/program_de0.sh FILE.sof` loads a bitstream (the SRAM only): it finds the USB-Blaster by listing the cables (`quartus_pgm -l`; the number in `[1-2]` is the USB port), changes into the directory of the file
(the container sees only the current directory) and **refuses while a process has the serial port of the DE0 open** (stop a bridge by its pid file first). Environment: `Q13`, `DE0_CABLE`, `DE0_PORT`, `PROGRAM_DE0_FORCE=1`.
Tested 2027-01-01 on the board: the guard with a bridge running, the usage message, a load of the card server, of the f11 (channel 2 is then an echo, `sdsrv.py id` fails) and of the card server again.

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

## Debugging with GDB (`<cpu>_mux_dbg_<MHz>`)

The targets `<cpu>_mux_dbg_<MHz>` (and `vm2_mux_dbg`) are the plain ones with `DE0_DEBUG=1` (shown for the vm2; the other CPUs are the same with their target name): the debug module [`wb_dbg`](wb-dbg.md) on channel 4 of the link (5 channels) and the counting loop of the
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

## Clocks of the vm2 above 100 MHz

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

## The SD card socket

The socket (1-bit SD mode, 3.3 V, `de0_sd_pins.tcl`) is on the `x_*` port of `wb_soc` with the macro `DE0_SDIO` ([sdcard.md](sdcard.md)). Two configurations:

| Target | `wb_sdio` | Use |
|--------|-----------|-----|
| `<cpu>_sdram_sd` (the seven CPUs) | the plain registers at 17777400, no interrupt | the register test tapes (`sdtest`, `sdls`, `sdspeed`), run on the board with the 16 MB card, 2026-12-25 |
| `<cpu>_sdram_sd_rom_cp` (macro `DE0_SDCOPY`; vm1, vm2, vm3, lsi, f11, am4) | `BSWAP`, `CSR`, the interrupt (`XIRQ`, vector 0200, BR5), the copy engine (`DMA`, [wb-sdcopy.md](wb-sdcopy.md)), controller in the clock of the SoC, `SD_MAX_HZ` 12.5 MHz (macro `DE0_SD_MAX_HZ`) | the configuration of `SD.SYS` (RT-11 from the card, [rt11_sd.md](rt11_sd.md)) |

**RT-11 with `SD.SYS` on the DE0** (2026-12-31, 64 GB SanDisk SDXC U3 card, OCR `C0FF8000`, block addressed; the owner copied `SYS.DSK` and `RT11SDIO.INI` to the exFAT partition and wrote the boot record of sector 1 with `rt11sd_map.py write --volume SYS.DSK`: START LBA 0x10300, 20481 blocks). The earlier 16 MB SDSC card could not boot (the tape and `.DRBOT` need a block addressed card). Targets `<cpu>_sdram_sd_rom_cp` of vm1, vm2, vm3, lsi, f11 and am4 (the t11 has no RT-11 yet), 50 MHz SoC clock, RAM in the SDRAM, SRAM load (`quartus_pgm`), boot tape `sdboot_nano.lda` over the RS-232 link (`cpu11_mux.py run <Prolific port> --baud 458716 --channels 4 --lda`). The suite after each boot: `SHOW CONFIGURATION`, `RUN SY:SDSCAN`, `COPY *.* NL:`, `COPY` + `DIFFERENCES/BINARY` of `RT11FB.SYS`, `SYSMAC.SML`, `HELP.SAV`, `KMOVLY.MAC` to `.TMP` files, `DELETE`, `DIRECTORY/FREE`.

| CPU | Quartus: logic elements, memory bits, worst setup slack | Result (one boot, one suite) |
|-----|------|------|
| vm1 | 8102 (53 %), 95360 (18 %), +3.195 ns | RT-11FB boots from the card, 4 copies, `DIFFERENCES` clean, 15349 free blocks |
| vm2 | 8246 (54 %), 95360 (18 %), +2.890 ns | the same |
| vm3 | 9979 (65 %), 95360 (18 %), +2.495 ns | the same (`PDP 11/34`, 2048 KB) |
| lsi | 7857 (51 %), 132224 (26 %), +2.959 ns | the same |
| f11 | 9961 (65 %), 134784 (26 %), +2.555 ns | the same (`PDP 11/23`, 2048 KB) |
| am4 | 7538 (49 %), 151680 (29 %), +2.474 ns | the same |

The worst hold slack of the six builds is +0.119 ns (vm1). `SDSCAN` lists `SD0: SYS.DSK LBA 00010300 20481 blocks` (`DISK1.DSK` and `DISK2.DSK` are empty files for the other units). The `.TMP` files were deleted: the card is back to 15349 free blocks.

**The card clock.** With `SD_MAX_HZ` 25 MHz (the QA7 value, card divider 2) the card is identified and read, but **every write fails**: `?PIP-F-Output error SY:X.TMP`, `?PIP-F-Directory I/O error` (vm2, the same card). With the clock limited to 6.25 MHz and to 12.5 MHz the suite passes. The macro `DE0_SD_MAX_HZ` (default 12.5 MHz) sets the limit. **The cause of the 25 MHz failure was found on 2027-01-01: the sample shift** (see "The card at 25 MHz" below); the default stays 12.5 MHz, the 25 MHz target is `f11_sdram_sd_rom_cp_25`. The reads are slower than at 25 MHz: `COPY *.* NL:` (about 4100 blocks, read only) took 2.6 s at 25 MHz (vm2), 3.4 s at 12.5 MHz (am4, 3 runs) and 4.6 s at 6.25 MHz (vm2) by the clock of the test script, which includes about 1.5 s of prompt overhead; the time of the last output byte, closer to the copy itself, is 1.1 s, 1.9 s and 3.1 s. The start-up identification clock of `SD.SYS` is 198 kHz at 50 MHz ([sdcard.md](sdcard.md)), the same as the QA7 ASYNC targets.

Not done at 50 MHz: there is no ASYNC variant of those six targets (the SD controller is in the clock of the SoC, 50 MHz, and the SDRAM controller is synchronous with it); the QA7 `_cc` / ASYNC builds were made for CPU clocks of 85 to 115 MHz and DDR3. One boot and suite per CPU, not the 6 resets of the QA7 runs; no `COPY` timing per CPU. The faster clock with the SD controller in its own clock is the next section.

### The card at 25 MHz: the sample shift (2027-01-01)

The writes that failed at 25 MHz were all the blocks whose CRC ends with a 0 bit: **34 of 64 test blocks, the same ones on every run**, answered with an error in the CMD24 status (`04418118`). Reads were perfect (0 of 256 blocks differed
from the reads at 12.5 MHz). The suspects on the list were not the cause: a clock pin delayed by half a period of the SoC clock (`wb_sdio` `CLK_NEG`, 34 errors as before), the FPGA's weak pull-ups and the maximum drive current on CMD and
DAT0 (34), and the controller in the 100 MHz clock of the cache with the divider 3 (`f/4`, the QA7 way; meets timing with +3.3 ns, but 34 errors at 25 MHz **and at 12.5 MHz** there; the writes pass from 6.25 MHz down).

**The cause is the sample point.** The PHY register (register 4) has the field 20:16, the sample shift: when the controller samples what the card sends back; without SERDES only bits 4:3 count, 0 .. 3 clocks of the controller clock.
The controller resets it to 3 (`DEF_SAMPLE_SHIFT = 5'h18`), but `SD.SYS` and `tools/sdsrv.py` write the whole register with 0 there. The card's CRC status of a write is sampled too early at a fast clock. Tested on the card server
(64 writes to a scratch area, reads compared with a slow read):

| SD clock | Controller clock | Sample shift 0 | 1 | 2 | 3 |
|----------|------------------|----------------|---|---|---|
| 25 MHz (`f/2`, divider 2) | 50 MHz | 34 errors | 34 | 34 | **0** |
| 25 MHz (`f/4`, divider 3) | 100 MHz (cache clock) | 34 | 34 | **0** | **0** |
| 12.5 MHz (`f/4`, divider 3) | 50 MHz | 0 | | | |

**The fix** is in the bridge, not in the software: `wb_sdio` has the parameter `SAMPLE_SHIFT` (default 0: the value the software writes, so no other board changes); when it is not 0, the field 20:16 is forced on every write of the PHY register, from
the CPU and from `wb_sdsrv`. `de0_top.v` takes it from `DE0_SD_SHIFT`. Target **`f11_sdram_sd_rom_cp_25`** (`DE0_SD_MAX_HZ = 25000000`, `DE0_SD_SHIFT = 24` = shift 3, SD clock = SoC clock / 2): Quartus setup +2.25 ns, hold +0.278 ns, 9956 logic elements
(65 %). Board, RT-11FB from the card: four files copied to `SD2:` and compared with `DIFFERENCES/BINARY`, all clean; 6 of 6 resets; **`COPY *.* NL:` of 144 files 1.31 s against 2.34 s at 12.5 MHz**. Not tried: the vm3 and the other CPUs at 25 MHz, RT-11XM
at 25 MHz; the default of the other DE0 SD targets is still 12.5 MHz.

### The SoC at 80 MHz (66.7 MHz for the am4) with the SD controller in its own clock

`vm3_sdram_sd_rom_cp_f80_as` (2026-12-31): the SoC runs faster than the 50 MHz of the targets above, and the SD controller is in an unrelated clock as the QA7 ASYNC targets.

- **One clock F for the SoC, the cache and the SDRAM controller.** In the 50 MHz targets the SoC is half of the cache clock (100 MHz, `WBPS = 2`, aligned edges, `ACK_HOLD 2`): that is not a clock crossing, so the SoC cannot be any other fraction of 100 MHz. `wb_sdram_sdc` runs everything in `wb_clk_i` and supports the SoC on the same clock (`ACK_HOLD 1`), so the new PLL `de0_pll_sdram_f` (macros `DE0_F_MUL`, `DE0_F_DIV`, `DE0_F_HALF` of `syn/de0_fast_80.v`, macro `DE0_SDRAM_FAST`, `WBPS = 1`) puts c0 (cache), c1 (SDRAM controller and chip, phase 0 as before), c2 (SoC) and c3 (SoC, 180 degrees) on F = 50 MHz * 8 / 5 = 80 MHz. No crossing between the SoC and the SDRAM was needed, so no asynchronous SDRAM controller: a separate cache clock would only be needed for a CPU that does not reach the clock of the controller. The SDRAM clock phase 0 works at 80 MHz.
- **The SD controller in c4 (50 MHz)** (`DE0_SDASYNC`: `wb_sdio` `ASYNC = 1`, `CLK_HZ` 50000000, `wb_sdio_cdc` crosses the accesses). `syn/de0_sdram_fast.sdc` makes c4 asynchronous to c0..c3 (`set_clock_groups`). The file must be read after `de0.sdc` (the fileset `fast_sdc` after `constraints`): `de0.sdc` creates the PLL clocks, and the first build had the order wrong, TimeQuest ignored the filter ("could not be matched with a clock", warning 332174) and timed the crossing as ordinary paths (-1.3 ns).
- **Why 80 MHz and a 50 MHz SD clock.** F = 90 MHz: the vm3 misses the setup time by 0.52 ns; the SD controller at 100 MHz (a card at 25 MHz at the divider 3, the divider 2 is f/2 and writes failed): `sdio_top` misses by 2.8 ns on the Cyclone III. So the card stays at 12.5 MHz (`DE0_SD_MAX_HZ`).
- **Quartus (the rebuilt target):** 10191 of 15408 logic elements (66 %), setup slack +0.939 ns (c2, the SoC), hold +0.125 ns, no ignored filter. (The first build, with the constraint in the wrong order and the PLL the same, had +0.175 ns on c2.)
- **Board** (`quartus_pgm`, SRAM; the rebuilt `.sof`; the link at 80 MHz / 174 = 459770 baud, `--baud 459770`): 6 of 6 resets boot RT-11FB from the card (`PDP 11/34`, 2048 KB) and pass the suite (`SDSCAN`, four `COPY` + `DIFFERENCES/BINARY`, 15349 free blocks); the cache counters (`cpu11_panel.py stats`): 99.9 % hits, longest access 64 clocks = 800 ns in all six runs (about 20000 accesses a run count as slow, more than 40 clocks), no error. `COPY *.* NL:` 3.3 s total, 1.8 s to the last byte (at 12.5 MHz and 50 MHz: 3.4 s and 1.9 s with the vm2 / am4). The first build gave the same (6 of 6, 65 clocks).
- **The other CPUs** (2026-12-31, the same targets with `DE0_SDRAM_FAST` / `DE0_SDASYNC`, the same suite, 6 resets each, the bridge `--baud 459770` (the link divisor 174 at 80 MHz, 145 at 66.7 MHz)):

| CPU | Target | Clock | Fmax of the SoC clock | Fmax of the cache / SDRAM clocks | Quartus: logic elements, worst setup, worst hold | Board: 6 resets, longest SDRAM access, `COPY *.* NL:` (total / last byte) |
|-----|--------|-------|------|------|------|------|
| vm1 | `vm1_sdram_sd_rom_cp_f80_as` | 80 MHz | 108.3 MHz (c3 to c2, half period) | 117.3 MHz | 8244 (54 %), +1.656 ns, +0.128 ns | 6 of 6, 65 clocks = 812 ns, 3.3 s / 1.8 s |
| vm2 | `vm2_sdram_sd_rom_cp_f80_as` | 80 MHz | 98.7 MHz | 120.8 MHz | 8314 (54 %), +1.188 ns, +0.130 ns | 6 of 6, 65 clocks = 812 ns, 3.2 s / 1.7 s |
| vm3 | `vm3_sdram_sd_rom_cp_f80_as` | 80 MHz | 86.5 MHz | 103.3 MHz | 10191 (66 %), +0.939 ns, +0.125 ns | 6 of 6, 64 clocks = 800 ns, 3.3 s / 1.8 s |
| lsi | `lsi_sdram_sd_rom_cp_f80_as` | 80 MHz | 86.1 MHz | 113.7 MHz | 7920 (51 %), +0.884 ns, +0.144 ns | 6 of 6, 64 clocks = 800 ns, 3.3 s / 1.8 s |
| f11 | `f11_sdram_sd_rom_cp_f80_as` | 80 MHz | 96.4 MHz | 114.8 MHz | 10058 (65 %), +2.128 ns, +0.129 ns | 6 of 6, 65 clocks = 812 ns, 3.3 s / 1.8 s |
| am4 | `am4_sdram_sd_rom_cp_f67_as` (`syn/de0_fast_67.v`, 50 MHz * 4 / 3) | 66.7 MHz | 67.2 MHz | 87.5 MHz | 7619 (49 %), +0.114 ns, +0.133 ns | 6 of 6, 63 clocks = 945 ns, 3.4 s / 1.9 s |

  **Fmax** is the "Fmax Summary" of TimeQuest (slow 1200 mV 85 C model, the report of the build in the table) of the clock c2 (the SoC and the CPU) and the lower of c0 / c1 (the cache and the SDRAM controller); the SD controller clock c4 is 129 to 150 MHz for a 50 MHz clock, so it limits nothing. The vm1 value is the half-period path from the 180 degrees clock c3 (the vm1 uses both edges) to c2: its own c2 value is 116.1 MHz. It is the Fmax of the one fit made at the clock of the row: the fitter stops optimising when the constraint is met, so a build at a higher clock can reach a little more (the DE0 plain builds of the same CPUs run at 95 to 120 MHz without the SDRAM and the card); the limit is the CPU in every row (the cache / SDRAM clocks have 9 to 28 MHz more than the SoC clock). For the am4 build at 80 MHz the Fmax of c2 was 71.3 MHz, and at 70 MHz it was below 70 MHz (setup slack -0.312 ns).

  Every run: RT-11FB boots from the card, the four `COPY` + `DIFFERENCES/BINARY` are clean, 15349 free blocks, the cache hit rate 99.4 to 100 % (`cpu11_panel.py stats`). The clock counts are of the SoC clock, so the time of the longest access is the same ~800 ns of the SDRAM as at 50 MHz (the cache refill is a burst of the controller). The am4 misses the setup time at 80 MHz by 1.52 ns (85 C model) and at 70 MHz by 0.31 ns, so it runs at 66.7 MHz (slack +0.114 ns, thin); those two builds were run on the board too, see below, and their targets were removed. In the am4 build the TimeQuest log has one "ignored filter" warning (`clk[3]`, the 180 degrees clock: probably unused by the am4, not checked), the clock groups of the others are in effect.
- **The am4 beyond its timing** (2026-12-31, the builds of the targets that were removed, same suite, 6 resets each, `--baud 459770`): the build at 80 MHz (setup slack -1.519 ns in the 85 C model, -0.160 ns in the 0 C model) and the build at 70 MHz (-0.312 ns in the 85 C model) both pass: 6 of 6 resets boot RT-11FB and pass the suite, 15349 free blocks, no error. 80 MHz: longest SDRAM access 65 clocks = 812 ns, `COPY *.* NL:` 3.3 s / 1.8 s; 70 MHz: 64 clocks = 914 ns, 3.4 s / 1.8 s. So the board runs the am4 above the clock that TimeQuest closes (the slow 85 C model is pessimistic for a board at room temperature); this is **not a guarantee**: one suite of 6 resets at room temperature, a build that fails the timing analysis, and the slack was not made good by any margin. The committed target stays at 66.7 MHz, the clock that meets the timing.
- **Not done:** the f11 has the most slack (+2.1 ns at 80 MHz) and could run faster, the vm1, vm2 and lsi are close to 80 MHz (+0.9 to +1.7 ns): the clock ladders (as the DE0 plain builds up to 95 .. 120 MHz) were not tried, only one clock per CPU; the 25 MHz card clock (the failing writes at the divider 2 of the controller: the cause is not known; a clock above 50 MHz for the controller does not close timing); more than one reset series; the t11.

### The cache in the clock of the SoC: `wb_sdram_sdc_cc` (any SoC clock against the 100 MHz of the controller)

The targets above put the SoC, the cache and the controller on one clock, so the SoC clock was the clock of the controller (80 MHz and below, the SDRAM at 80 MHz as well). `lib/wb_sdram_sdc/rtl/wb_sdram_sdc_cc.v` is the counterpart of `wb_ddr3_cc` of the QA7 ([board-qa7.md](board-qa7.md)): the Wishbone slave, the cache arrays, the lookup, the image copy and the statistics run in the clock of the SoC (`wb_clk_i`, any frequency), `sdram_ctrl` and the chip in `mem_clk_i` / `dram_clk_i` (100 MHz, the phase of the chip clock 0 as before), and only whole lines cross.

- **The crossing:** a toggle handshake, one request at a time (as `wb_ddr3_cc` and `wb_sdio_cdc`). A request is `{write the victim line, read a line}`: the cache side writes the request registers and the victim buffer, then changes `req_t`; the controller side sees the toggle through two flops, writes the victim, reads the line (the burst is latched into a register when it has arrived), and changes `ack_t`; the cache side waits for the answer even when the master has dropped the request (the toggles must stay in step). A reset synchroniser per clock (asserted at once, released in the clock of the domain), `ready_o` waits for the controller to be ready once (a flag through two flops) and for the image. No `ACK_HOLD`: a hit is answered in three clocks of the SoC. The signals that cross are listed in the header of the module, and `syn/de0_sdram_cc.sdc` makes the three clock groups asynchronous, so a crossing that is not in the list would show no timing error.
- **A dirty miss takes one burst more** than in `wb_sdram_sdc` (which wrote the victim behind the answer): the controller writes the victim first and then reads, so a read of a line that was a victim before is ordered after its write. The image copy at the start is write-only requests.
- **Simulation** (`fusesoc run --target=sim_cc yshestakov:wb:wb_sdram_sdc`, Icarus, the Micron model, a few minutes): four units, each with its own SoC clock against the controller clock of 10 ns, with periods that are no ratio of it (10.53 ns = 95 MHz, 8.7 ns = 115 MHz, 20 ns = 50 MHz, 7.3 ns = 137 MHz; 32 x 8, 16 x 4, 32 x 8 and 16 x 8 words per cache): the image and no acknowledge before `ready_o`, random 16-bit and byte writes and reads against a model, aborted requests, back to back requests, several refresh intervals. 0 errors, 787 to 1368 dirty evictions per unit (the test passes only if evictions and misses happen in every unit). The unchanged `wb_sdram_sdc` test bench passes too (the model setup). **Two mutations are caught**: no write of the victim (the read of the line returns old data) and no wait for the answer (`xxxx` from the register that was not written yet). A single-flop synchroniser is not caught by a simulation and was not mutated.
- **The DE0 target** (macro `DE0_SDRAM_CC`): two PLLs. `de0_pll_sdram` (controller and chip, 100 MHz, as before) and the new `de0_pll_soc` (the SoC clock F = 50 MHz * `DE0_F_MUL` / `DE0_F_DIV` from `syn/de0_fast_<MHz>.v`, c1 its 180 degrees copy, c2 the 50 MHz clock of the SD controller, `DE0_SDASYNC`): one PLL cannot make 100 MHz and an arbitrary F from one VCO, and the two are not related. `sys_plock` is both locks; `wb_sdram_sdc_cc` gets `CLK_HZ` = 100 MHz (the refresh interval), `SLOW_THR` of 800 ns in clocks of the SoC, and `MEM_10KHZ` is `SYSCLK / 10000` (`lat_max` counts clocks of the SoC: the QA7 lesson of `MEM_10KHZ`). The multicycle paths of `de0_sdram.sdc` (the address registers of the controller side) still match.
- **`vm3_sdram_sd_rom_cp_cc85_as`** (2026-12-31): the vm3 at 85 MHz (50 MHz * 17 / 10: a clock that the one-clock targets could not use against the 100 MHz of the SDRAM) with the SD controller in its own 50 MHz clock. Quartus: 10272 logic elements (67 %), the clocks as built 100.0, 85.01 and 50.0 MHz, setup slack **+0.048 ns** (c0 of the SoC PLL, the CPU), hold +0.139 ns, no ignored filter. **Board** (6 resets, the same suite, `--baud 459459`: the link divisor 185 at 85 MHz): 6 of 6 boot RT-11FB from the card and pass (four `DIFFERENCES` clean, 15349 free blocks), 99.6 to 99.9 % hits, the longest access 70 clocks = 824 ns (the same 800 ns of the SDRAM as in the one-clock targets, in clocks of the SoC), `COPY *.* NL:` 3.2 s total, 1.7 s to the last byte (the same as at 80 MHz). The slack is thin: this is the first clock tried, not a clock ladder.
- **Not done:** a longer series than 6 resets; the phase of the chip clock was not swept again. The other CPUs and the clock ladder are in the next section.

### The clock ladder of the cache in the clock of the SoC (all six CPUs)

With `DE0_SDRAM_CC` the SoC clock is free of the 100 MHz of the SDRAM, so each CPU can run at its own limit. A ladder (2026-12-31) of builds of one scratch target per CPU found it: from a start clock a build in steps of 5 MHz (50 MHz * M / D, `syn/de0_fast_<MHz>.v` with the half period of c1), up while the timing is met, down while it is not, 50 to 130 MHz, the first failing clock ends it. **Met** is: no negative slack of any kind in `*.sta.summary` (setup, hold, recovery, removal; the slow 85 C, slow 0 C and fast models). Six builds in parallel (Quartus runs in the container of `q13.sh`, 16 cores), 13 builds. Every CPU was then programmed with the build of its highest clock that meets the timing and ran the suite: 6 resets, `--baud` = the clock / the link divisor (the divisor is the clock / 459000, rounded down).

| CPU | Target | Highest clock that meets the timing | Quartus there: logic elements, worst setup, worst hold, Fmax of c0 (one fit) | The first clock that fails | The 80 MHz targets (above) | Board: 6 resets, longest SDRAM access, slow accesses (> 800 ns), `COPY *.* NL:` (total / last byte) |
|-----|--------|------|------|------|------|------|
| vm1 | `vm1_sdram_sd_rom_cp_cc110_as` | **110 MHz** | 8507 (55 %), +0.239 ns, +0.133 ns, 133.1 MHz (half period c1 to c0: 123.9) | 115 MHz: -0.361 ns | 80 | 6 of 6, 83 clocks = 755 ns, 0, 3.2 s / 1.7 s |
| vm2 | `vm2_sdram_sd_rom_cp_cc100_as` | **100 MHz** | 8458 (55 %), +0.297 ns, +0.104 ns, 105.9 MHz | 105 MHz: -0.301 ns | 80 | 6 of 6, 78 clocks = 780 ns, 0, 3.2 s / 1.7 s |
| vm3 | `vm3_sdram_sd_rom_cp_cc85_as` | **85 MHz** | 10272 (67 %), +0.048 ns, +0.139 ns, 85.4 MHz | 90 MHz: -0.349 ns | 80 | 6 of 6, 70 clocks = 824 ns, 39, 3.2 s / 1.7 s |
| lsi | `lsi_sdram_sd_rom_cp_cc85_as` | **85 MHz** | 8100 (53 %), +0.724 ns, +0.141 ns, 90.6 MHz | 90 MHz: -0.177 ns | 80 | 6 of 6, 69 clocks = 812 ns, 24, 3.3 s / 1.8 s |
| f11 | `f11_sdram_sd_rom_cp_cc105_as` | **105 MHz** | 10138 (66 %), +0.154 ns, +0.109 ns, 106.7 MHz | 110 MHz: -0.333 ns | 80 | 6 of 6, 80 clocks = 762 ns, 0, 3.3 s / 1.8 s |
| am4 | `am4_sdram_sd_rom_cp_cc65_as` | **65 MHz** | 7748 (50 %), +0.626 ns, +0.150 ns, 67.8 MHz | 70 MHz: -0.058 ns | 66.7 | 6 of 6, 59 clocks = 908 ns, 651, 3.4 s / 1.9 s |

Every run: RT-11FB boots from the card, the four `COPY` + `DIFFERENCES/BINARY` are clean, 15349 free blocks, the hit rate 99.1 to 100 %, no error.

- **What the ladder shows.** The clock of the one-clock targets (80 MHz) was the limit of the SDRAM controller path, not of the CPUs: the vm1 gains 30 MHz, the f11 25 MHz, the vm2 20 MHz, the vm3 and the lsi 5 MHz (their 80 MHz builds had +0.9 and +0.9 ns: the CPU is the limit at 85 MHz). The am4 is the only one that does not gain: 65 MHz is below its 66.7 MHz target of the previous section (+0.114 ns there), because the ladder has a 5 MHz step (66.7 was not tried; the next step, 70 MHz, misses by 0.058 ns, so the limit is between 65 and 70 MHz). The Fmax of c0 is that of the one fit at the clock of the row: it is a hint (the vm1 limit is the half-period path from the 180 degrees clock to c0, 123.9 MHz at 110 MHz), not a limit; the first failing clock is the measured one.
- **The cost of the 100 MHz of the controller.** The longest access is 755 to 908 ns, about the 800 ns of the one-clock targets: a refill of a line (a burst of 8 words, a dirty victim written first) takes the same time of the controller whatever the clock of the CPU, so the faster CPUs wait more clocks of their own (83 clocks at 110 MHz against 59 at 65 MHz). `COPY *.* NL:` takes 3.2 to 3.4 s (1.7 to 1.9 s to the last byte) on every CPU: the time is that of the SD card (12.5 MHz) and of the SDRAM, not of the CPU clock; so a faster CPU does not make this test faster, the RT-11 `SD.SYS` copy is I/O bound. The slow accesses (more than 800 ns in the clocks of the SoC) are 0 for the vm1, vm2 and f11 and a few for the others (the count is of a threshold of 800 ns that the access time is close to).
- **Margins.** The builds meet the timing in all the models of TimeQuest with +0.05 to +0.7 ns, a thin setup margin for the vm3 (+0.048 ns) and the f11 (+0.154 ns). The am4 at 80 MHz and 70 MHz of the previous section ran on the board with negative slack; no build with negative slack was run here.
- **The am4 with a finer ladder** (2026-12-31, scratch builds of `am4_sdram_sd_rom_cp_cc65_as` with the clock macros rewritten in the build directory, the board with the same suite and 6 resets per build): the 5 MHz ladder stopped at 65 MHz (70 MHz fails by 0.058 ns). Between them:

| Clock (50 MHz * M / D) | Quartus | Board (6 resets) |
|------|------|------|
| 65 MHz (13/10) | meets: setup +0.626 ns, hold +0.150 ns, 7748 logic elements | 6 of 6, 59 clocks = 908 ns (above) |
| 66.25 MHz (53/40) | the fitter stops: "Can't implement PLL ... Division and Multiplication cannot be achieved" | not built |
| 66.67 MHz (4/3) | meets: +0.446 ns, +0.148 ns, 7739 | 6 of 6, 60 clocks = 900 ns, 1411 slow (> 800 ns), `COPY *.* NL:` 3.4 s / 1.9 s |
| 67.5 MHz (27/20) | the fitter stops (the same error) | not built |
| 67.65 MHz (23/17) | meets: +0.518 ns, +0.100 ns, 7708 | 6 of 6, 60 clocks = 887 ns, 928 slow, 3.4 s / 1.9 s |
| **67.86 MHz (19/14)** | meets: +0.263 ns, +0.111 ns, 7730 | **6 of 6**, 61 clocks = 899 ns, 1347 slow, 3.4 s / 1.9 s |
| 68.18 MHz (15/11) | fails: -0.106 ns | not run |
| 68.75 MHz (11/8) | fails: -0.033 ns | not run |
| 70 MHz (7/5, the ladder) | fails: -0.058 ns | not run |

  The highest clock that meets the timing is **67.86 MHz**, 2.9 MHz above the 65 MHz target (and above the 66.7 MHz of the one-clock build); every build that meets the timing passes 6 of 6 resets with four clean `DIFFERENCES` and 15349 free blocks each time. Not every clock can be built: the two outputs of `de0_pll_soc` that matter, the SoC clock and the 50 MHz of the SD controller, come from one VCO, so the VCO must be a multiple of 50 MHz (300 to 1300 MHz) and the SoC clock that VCO divided by an integer (50 * k / C): 66.25 and 67.5 MHz are not of that form, 66.67, 67.65, 67.86, 68.18 and 69.23 MHz are (the rule is concluded from the fitter's error, the list of the clocks was not checked against the datasheet). The setup slack is not monotonic in the clock (+0.446 ns at 66.67 MHz, +0.518 ns at 67.65 MHz, +0.263 ns at 67.86 MHz): every clock is a separate fit, and the placement differs from build to build, so the limit found is that of these fits, not a sharp one. The committed target stays at 65 MHz (`am4_sdram_sd_rom_cp_cc65_as`); there is no target for 67.86 MHz.
- **Not done:** a finer ladder for the other five CPUs (the am4 gained 2.9 MHz over the 5 MHz step); a series longer than 6 resets per CPU; the phase of the chip clock (0 ps) was not swept again; a longer test with the CPU busy (the suite is I/O bound); the t11.

### RT-11XM and the copy engine with 2 MB of RAM (2027-01-01)

The `<cpu>_sdram_sd_rom_cp` targets of the f11 and the vm3 already have the 2 MB window (`DE0_MEM_AW = 20`) and the copy engine, so RT-11XM needs no new build: the XM system is a volume on the card, and the handler on it is built with `SDCPY = 1` ([rt11_sd.md](rt11_sd.md) 5.4).
What was missing was a way to put that volume on the card of the board. **`DE0_SDSRV`** (target `vm2_sdram_sd_srv`: the vm2 `_sd_rom_cp` with channel 2 of the link as `wb_sdsrv`, [sdsrv.md](sdsrv.md)) gives the host the card without a CPU: 8857 logic elements, setup slack +2.8 ns at 50 MHz; the bridge runs at 458000 baud, the tool with `--one-bit --divider 3` (the card clock stays 12.5 MHz).

| Step | Result |
|------|--------|
| the card (64 GB SanDisk SN64G) | `SYS.DSK` at LBA `0x10300`, `DISK1.DSK` and `DISK2.DSK` of size 0 (made by `dd if=/dev/null`): `sdsrv_volume.py alloc` gave them 20481 and 4096 blocks (clusters 88 .. 168 and 169 .. 184; `fsck.exfat -n` of the metadata is clean before and after) |
| the XM image in `DISK1.DSK` | 20481 blocks written and verified (about an hour with three reads of every block at 10 KB/s, before the streaming read of [sdsrv.md](sdsrv.md)), the boot record names `DISK1.DSK` |
| `f11_sdram_sd_rom_cp` (9961 logic elements, 65 %, setup +2.555 ns) | RT-11XM boots ("Booted from SD0:RT11XM"), `SHOW CONFIG` 2048 KB; `XMT` `000000` four times; four files copied to `SD2:` and `DIFFERENCES/BINARY` clean; `COPY *.* NL:` 145 files in 2.34 s; 6 of 6 resets |
| `vm3_sdram_sd_rom_cp` (9979 logic elements, 65 %, setup +2.495 ns) | the same: "PDP 11/34 Processor", 2048 KB, `XMT`, copies clean, `COPY *.* NL:` 2.12 s, 6 of 6 resets |
| the way back | the boot record of `SYS.DSK` written back from the saved sector 1; RT-11FB boots again on the f11 |

The SD clock is 12.5 MHz on the DE0 (25 MHz on the QA7), so `COPY *.* NL:` takes twice as long as on the QA7 (1.15 to 1.18 s).

## What was checked

| Check | Result |
|-------|--------|
| `fusesoc run --target=vm2_mux --setup yshestakov:boards:de0` | the Quartus project script: `Cyclone III`, `EP3C16F484C6`, top `de0`, the macros, 18 Verilog files, `source de0_pins.tcl`, `SDC_FILE`, `test.mem` copied into the project directory |
| `fusesoc run --target=sim_vm2 yshestakov:boards:de0` (about 45 minutes) | 18 checks, 0 errors: banner, LED0 follows SW0, INFO (10 LEDs, 13 keys, vm2, 100 MHz, de0), SW3 and BUTTON1 reported, LED8 follows BUTTON1, a virtual press of key 5, BUTTON0 resets the PDP-11, a virtual press of key 10 resets it too |
| `make ... all` in the container (Quartus II 13.0.1 Build 232 SP1, 2026-12-18), from a clean `--setup`, target `vm2_mux` | no errors; `EP3C16F484C6`: 3106 logic elements (20 %), 1272 registers, 134144 memory bits (26 %, two RAM lanes 2 x 65536 and six UART FIFOs), 60 pins, 1 of 4 PLLs; `.sof` of 496886 bytes. TimeQuest, slow 1200 mV 85 C: setup +0.263 ns (`clk[0]`) / +0.379 ns (`clk[1]`), hold +0.334 / +0.358 ns, recovery and removal positive, minimum pulse width positive, no unconstrained clocks; the 0 C model has more slack |
| `wb_mem` tests (`fusesoc run --target=sim` and `sim_byte_lanes yshestakov:wb:wb_mem`) | 7983 checks, 0 errors each; the three mutants of the byte-lane code are caught |
| the `.sof` on the DE0 (`quartus_pgm -c "USB-Blaster[1-2]" -m jtag -o "p;<name>.sof"`, 2 s), the bridge `cpu11_mux.py run /dev/ttyUSB0 --baud 460800 --channels 4`, 2026-12-18 | the link synchronises over RS-232; `tools/board_link_test.py` passes all 9 checks (channel 2 echo of text, ESC/0xFF/0x80, all 256 values and 20000 random bytes; warm and power reset over the link; the banner, typing `0`, the PDP-11 calculating 30 digits of PI; channel 1 silent). `cpu11_panel.py info`: `board de0, CPU vm2, system clock 100 MHz, 10 LEDs, 13 keys`; a held virtual key 11 (BUTTON1) lights LED8, the release clears it |
| the 14 targets of the seven CPUs (see "The seven CPUs on the DE0"): `fusesoc --setup`, `make ... all` in the container, the Quartus numbers, the board tests (link test, debug soak, GDB session), 2026-12-18/19 | all 14 compile, fit and meet timing; all 14 pass the board tests; the rebuild from the cleaned sources gives identical numbers |
| 4 mutations of `de0_top.v` (reset ignores the virtual key, LED8 on the wrong key, timer from SW1, button polarity) | all 4 caught |
| `sim_vm2_panel` of `wb_soc` after adding `PANEL_XLEDS` | 16 checks OK |

Not checked: the physical switches and buttons and the 7-segment digits (only what the panel reports), hours of running, the temperature or voltage margins (the slack is 0.01 to 0.3 ns), a GDB session with a compiled program on the CPUs other than the vm2 (the other six were tested with the demo loop), the simulation of the whole DE0 top for the CPUs other than the vm2 (`sim_vm2` takes 45 minutes).

## Lessons carried over from the QA7 work

- **Slack at a relaxed clock is not Fmax.** The vm1 showed +4.9 ns at 50 MHz and closed at 100 MHz on the QA7: build at the clock you want and keep the failing results in the documents, as here and in [board-qa7.md](board-qa7.md).
- **The implementation options matter as much as the clock**: the vm2 closes 100 MHz with the default Quartus options and 120 MHz with the speed options; the fitter is noisy (a higher clock can meet timing while a lower one fails), so the limit found is that of these fits.
- **Measure the speed on the board** with the debug interface: the counting loop (stop, read R0, run a fixed time, stop, read again, two durations so that the stop latency cancels) gave 1,000,000 and 1,999,000 iterations/s at 50 and 100 MHz for the vm1; keep the runs short enough that the 16-bit R0 does not wrap.
- **Do not trust a quick test**: reprogram the FPGA before concluding anything after an odd result, and link test programs at 0x1000 with `set $sp = 02000`.
- The RS-232 link (460800 baud) is half the rate of the QA7 link: a `load` and the soak tests take about twice as long.

## Not decided or not done

- **Timing.** The margins are 0.05 to 0.7 ns (the block RAM builds 0.01 to 0.2 ns), so the targets are at the edge of what this device does with this fitter. Not tried: other fitter seeds, the incremental or design space exploration flows of Quartus, a safer clock for each CPU as a second target (the clock search table shows which lower clocks met timing).
- **Quartus version.** Only 13.0sp1 was used (the original project was a 12.1 one). `$readmemh` initialises the inferred RAM through generated `.mif` files, checked against `test.mem`; a newer Quartus Prime Lite was not tried.
- **The SD card at 25 MHz.** Writes fail at the divider 2 of the controller (cause unknown, see "The SD card socket"); the card runs at 12.5 MHz, and the speed of the faster CPUs is not limited by it (`COPY` is I/O bound).
- **The t11** runs on the SDRAM from a tape, but has no RT-11 target (see [rt11_sd.md](rt11_sd.md)); a finer clock ladder for the other CPUs was not done (the am4 gained 2.9 MHz over the 5 MHz step).
- **The Quartus builds of `vm2_mux_120` and `vm2_mux_dbg_110`** were not repeated after `syn/de0_speed.tcl` was restored (the results above are of 2026-12-18).
- **The 7-segment display on the panel** (see [panel.md](panel.md)).

## Summary

| Question | Answer |
|----------|--------|
| Board | Terasic DE0, EP3C16F484C6 (speed grade 6), Quartus II 13.0sp1 in a container (`q13.sh`), RS-232 link at 460800 baud (a USB-RS232 adapter) |
| Block RAM targets | all seven CPUs without and with `wb_dbg`, 65 to 120 MHz (vm1 95, vm2 120, vm3 95, lsi 85, t11 95, f11 115, am4 65), link test and debug soak on the board |
| SDRAM | `<cpu>_sdram_rom` at 50 MHz; with one clock for the SoC and the cache (`_f80_as`) up to 80 MHz; with the cache in the SoC clock against the 100 MHz controller (`_cc<MHz>_as`) vm1 110, vm2 100, vm3 85, lsi 85, f11 105, am4 65 (67.86 with a finer ladder) MHz |
| SD card | 1-bit socket, 64 GB SDXC, RT-11 from the card on vm1, vm2, vm3, lsi, f11, am4, 6 of 6 resets at every clock; the card runs at 12.5 MHz by default, at 25 MHz with the sample shift 3 (`f11_sdram_sd_rom_cp_25`: writes work, `COPY *.* NL:` 1.31 s); RT-11XM with 2 MB and the copy engine on the f11 and the vm3 (`DE0_SDSRV` puts the volume on the card) |
| Open | the 25 MHz card clock for the other CPUs and as the default, a seed or exploration sweep of the Quartus builds, the t11 under RT-11 |
