# Sipeed Tang Nano 20K (`boards/nano20k`)

The Tang Nano 20K (Gowin GW2AR-LV18QN88C8/I7, GW2A-18, 20736 LUT4, 46 BSRAM of 18 Kb) with the generic `wb_soc`: a PDP-11 CPU (all seven, each without and with the debug module
`wb_dbg`: vm2 is the best explored, the others at 54 to 85.5 MHz), the console, the virtual GPIO panel and the other channels over one serial link on the USB UART of the on-board BL616.

**Status (2026-12-19): the vm2 runs on the board at 60.75 MHz** (`vm2_mux_60_75`). Built with the Gowin IDE 1.9.8 (`gw_sh`), loaded into the
SRAM with `openFPGALoader`, link test `tools/board_link_test.py --chunk 32` 9/9 (PI program on the PDP-11, echo of 20000 random bytes,
warm and power reset over the link). **The other six CPUs (vm1, vm3, lsi, t11, f11, am4) also pass the link test 9/9 at 54 MHz and at their best clock** (vm1 85.5, f11 75.6, lsi 72, t11 58.5, am4 58.5, vm3 54 MHz;
see "The other six CPUs"). **All seven also run with `wb_dbg`** (`<cpu>_mux_dbg_54`): `tools/board_dbg_test.py --soak` passes 11/11 on each and GDB works, also with a program compiled by GCC (see "The debug
module and GDB"). The buttons and the LEDs were not tried on this board (see the last section).

## What is where

| Path | Content |
|------|---------|
| `boards/nano20k/nano20k.core` | the core `yshestakov:boards:nano20k`: `vm2_mux_54` and the clock ladder `vm2_mux_<MHz>` (`.` is `_`), and `<cpu>_mux_<MHz>` for vm1, vm3, lsi, t11, f11, am4 at 40.5 to 90 MHz (the clock ladders), and `<cpu>_mux_dbg_<MHz>` (with `wb_dbg`) for all seven at 49.5 and 54 MHz |
| `boards/nano20k/nano20k_defs.core` | the macros that the library files need before they are parsed: `WB_MEM_BYTE_LANES`, and per CPU (flag `cpu_<cpu>`) `WB_SOC_CPU` and the ROM file names (`syn/nano20k_early_<cpu>.v`); `gw_project.py` puts these files first |
| `boards/nano20k/rtl/nano20k_top.v` | the top: PLL, the `wb_soc`, two buttons as panel keys, six LEDs |
| `boards/nano20k/rtl/nano20k_pll.v` | the `rPLL` (27 MHz in), `clk_n` is the inverted `clk_p` |
| `boards/nano20k/syn/nano20k.cst` | pins (physical constraints) |
| `boards/nano20k/syn/nano20k.sdc` | the oscillator; Gowin derives the PLL clocks itself |
| `boards/nano20k/syn/nano20k_<cpu>_<MHz>.v` | the macros of one target: clock, link baud, CPU ID, the PLL divisors, and the settings of the CPU (RAM size, GPIO addresses, `CPU_REGS`, ...) |
| `boards/nano20k/gw_project.py` | makes the `gw_sh` project script from the EDAM file of FuseSoC (see "Build") |
| `boards/nano20k/gw_fusesoc.sh` | the whole build: FuseSoC setup, `gw_project.py`, `gw_sh`; prints the bitstream and the Fmax |
| `boards/nano20k/gen_targets.py` | writes the macro files `syn/nano20k_<cpu>[_dbg]_<MHz>.v` and the filesets and targets between the markers of `nano20k.core` from the lists in the script (`--check` compares only; the committed files are exactly its output) |
| `boards/nano20k/gw_batch.sh` | builds several targets at a time, one `RESULT` line each with the Fmax and the logic; `--sweep` tries the place and route option combinations |
| `boards/nano20k/board_test.sh` | loads builds into the board and runs the link test, the debug test with a GDB session, or the GDB session with a compiled program (`link`, `dbg`, `gdb`) |

## The board

| Signal | Pin | Note |
|--------|-----|------|
| `clk27` | 4 | 27 MHz oscillator |
| `led[5:0]` | 15..20 | active low, show `leds[5:0]` of the SoC (the panel reports all 8) |
| `key[0]`, `key[1]` | 88, 87 | S1 (reset), S2; **dedicated MODE pins**, need `set_option -use_mode_as_gpio 1`; read 1 when pressed |
| `uart_rxd`, `uart_txd` | 70, 69 | to and from the BL616 (the second port of the USB device `0403:6010` "20K's FRIEND": `/dev/ttyUSB2` on `samar`) |

The panel (board ID 3) has 5 keys: 0 enable the timer, 1 slow clock, 2 halt (these three only from the host), 3 = S1 reset (the physical button or the
host), 4 = S2 (reported only). `/dev/ttyUSB1` of the same device is the JTAG channel used by `openFPGALoader`: **do not open it as a serial port**.

```mermaid
flowchart LR
    subgraph Nano["Tang Nano 20K"]
        FPGA["GW2AR-18C<br/>wb_soc + wb_uart_mux"] <-->|"pins 69 / 70"| BL["BL616<br/>(USB UART, JTAG)"]
    end
    BL <-->|"USB"| PC["host: /dev/ttyUSB2<br/>tools/cpu11_mux.py run ... --baud 921600"]
```

## Build

```sh
boards/nano20k/gw_fusesoc.sh vm2_mux_60_75        # about 45 s; build root $HOME/work/tmp/nano20k-vm2_mux_60_75
gw.sh load <build root>/yshestakov_boards_nano20k_0.1.0/vm2_mux_60_75-icarus/impl/pnr/project.fs   # SRAM, volatile
```

`gw.sh` is the wrapper of the skill `gowin-env` (`gw_sh` needs `LD_PRELOAD=/lib/x86_64-linux-gnu/libfreetype.so.6` on Ubuntu 24.04; Gowin's
`programmer_cli` does not run there, `openFPGALoader` is used). Then:

```sh
tools/cpu11_mux.py run /dev/ttyUSB2 --baud 921600 --channels 4 --link-dir <dir> --pidfile <dir>/pid
tools/board_link_test.py --link-dir <dir> --pidfile <dir>/pid --chunk 32
```

### Why `gw_project.py`

edalize 0.6.8 has a Gowin tool, but it stops with `KeyError: 'file_type'` on include files (`wb_common.vh`), has no include path and refuses
`vlogdefine` parameters. So the targets use `default_tool: icarus` only to have FuseSoC write the sources and the EDAM file (`*.eda.yml`), and
`gw_project.py` turns that file into the `gw_sh` script: `add_file` for the sources (in FuseSoC order), the include path, `-looplimit 65536`
(`wb_mem` fills its RAM in loops of 8192 iterations, the default limit is 2000), `-use_mode_as_gpio 1`, `-place_option 1`, `-route_option 2`.

The macros are in Verilog files (`syn/nano20k_<cpu>_<MHz>.v`, string macros with quotes are no problem there). Gowin synthesis keeps a macro for the files that
follow it, so the files of `nano20k_defs.core` (`WB_MEM_BYTE_LANES`, `WB_SOC_CPU`, the ROM file names) must come first: FuseSoC lists the CPU cores before
them, and their files read the ROM names from macros, so `gw_project.py` moves the defs files to the front of the project. Without that the am4
microcode ROM was not found (`Cannot open file '../../../../rom/mc.rom'`), the CPU was swept away and the build showed 704 LUT and a Fmax of 136 MHz:
**a build with a CPU that is far smaller or faster than expected is a build without its ROM** (check `gowin.log` for `Cannot open file`).

## The clock

The system clock comes from the `rPLL` (UG286, DS102): `f(CLKOUT) = 27 MHz * FBDIV / IDIV` with `FBDIV = FBDIV_SEL + 1`, `IDIV = IDIV_SEL + 1`
(PFD = 27 / IDIV, 3..500 MHz); **ODIV does not divide the output**, it only sets the VCO: `f(VCO) = f(CLKOUT) * ODIV`, which must be in
500..1250 MHz (ODIV is one of 2, 4, 8, 16, 32, ...; the output may be up to 625 MHz). A wrong setting builds without a warning: the PLL stays
unlocked (`LOCK = 0`) and free-runs at another frequency (about 117 MHz here), so the SoC is silent. It was found with a small design that sends
`LOCK` and the counts of the two clocks over the UART.

The second phase of the system clock (`sys_clk_n`, used by the vm2 for its half-cycle paths) is the **inverted** `clk_p`: the `CLKOUTP` output
with `PSDA_SEL = "1000"` (180 degrees) did not give a working CPU on the board, the inverter does.

## The clock ladder of the vm2

Clocks that the PLL can make from 27 MHz (`IDIV <= 9`) and the Fmax of the system clock from the timing analysis of the build (`impl/pnr/project_tr_content.html`,
"Max Frequency Summary"). **Pass: Fmax at or above the clock.** All with place algorithm 1 and route algorithm 2 (the 49.5 and 54 MHz rows were first built with the default algorithms, 56.8 and 51.7 MHz, and were rebuilt with `p1 r2`). About 2800 LUT (13 %) and 17 % of the BSRAM.

| Target | PLL (27 * FB / ID) | Link divisor (baud) | Fmax, MHz | Result |
|--------|--------------------|---------------------|-----------|--------|
| `vm2_mux_49_5` | 11 / 6 | 53 (933962) | 61.7 | pass |
| `vm2_mux_54` | 2 / 1 | 58 (931034) | 54.3 | pass (+0.3; the link test 9/9 of 54 MHz was made with an earlier build, before the button fix: 54.2 MHz) |
| `vm2_mux_58_5` | 13 / 6 | 63 (928571) | 58.5 | no margin (+0.05) |
| `vm2_mux_59_4` | 11 / 5 | 64 (928125) | 59.5 | no margin |
| **`vm2_mux_60_75`** | 9 / 4 | 65 (934615) | **68.4** | **pass, board test 9/9** |
| `vm2_mux_63` | 7 / 3 | 68 (926471) | 55.4 | fail |
| `vm2_mux_67_5` | 5 / 2 | 73 (924658) | 54.0 | fail |
| `vm2_mux_72` | 8 / 3 | 78 (923077) | 59.8 | fail |
| `vm2_mux_75_6` | 14 / 5 | 82 (921951) | 52.2 | fail |
| `vm2_mux_81` | 3 / 1 | 87 (931034) | 70.7 | fail (below 81) |
| `vm2_mux_85_5` | 19 / 6 | 92 (929348) | 57.5 | fail |
| `vm2_mux_90` | 10 / 3 | 97 (927835) | 58.1 | fail |

The fitter is noisy: the Fmax does not follow the target (a build for 81 MHz reaches 70.7 MHz, one for 63 MHz only 55.4), so a higher target is worth a try.
The limit is the set of half-cycle paths of the vm2 (rising to falling edge of the same clock, data delay about 8 ns), not the PLL.

**Place and route options** (`vm2_mux_81`, Fmax in MHz): defaults 60.8; `-place_option 1` 66.5; `-route_option 2` 62.2; `-route_option 1` 59.4; both 1 and 2: 70.7;
`-retiming 1`, `-resource_sharing 0`, `-pipe 0`, `-symbolic_fsm_compiler 0` and `-rw_check_on_ram 0` made no difference. All six combinations of `-place_option 0/1` and
`-route_option 0/1/2` for six targets (Fmax, MHz):

| Target | p0 r0 | p0 r1 | p0 r2 | p1 r0 | p1 r1 | p1 r2 |
|--------|-------|-------|-------|-------|-------|-------|
| 58.5 | 56.8 | 56.5 | 58.9 | 58.5 | 58.8 | 58.5 |
| 59.4 | 60.4 | 60.7 | 59.5 | 59.7 | 60.7 | 59.5 |
| 60.75 | 61.7 | 63.5 | 66.7 | 66.6 | 66.5 | **68.4** |
| 63 | 48.7 | 49.0 | 51.3 | 54.2 | 54.7 | 55.4 |
| 67.5 | 53.7 | 54.6 | 56.3 | 54.7 | 53.8 | 54.0 |
| 72 | 59.1 | 59.1 | 59.1 | 58.1 | 58.5 | 59.8 |

(The 58.5 and 59.4 rows pass only by a hair or not at all in some columns; 60.75 passes in every combination, with 12 % of margin only in `p1 r2`.)

## The other six CPUs

Targets `<cpu>_mux_<MHz>` (the macros and the settings are those of the DE0 targets of the same CPU: `image_<cpu>`, 32 KB RAM and the GPIO
addresses of the vm3 and f11, `CPU_REGS` 1 for the vm1, `CPU_REGS` 2, `ACK_UNMAPPED` 1 and start word 5 for the t11), all with place algorithm 1 and route
algorithm 2, one build per clock (the sweep of the other options is below). The vm1 uses the generic register RAM (no `ram_vendor`, no `de0_vm1_vcram.v` as on the DE0: the Gowin tool takes it as it is and the vm1 runs).

### The clock ladders

Fmax of the system clock in MHz from the timing analysis of each build, per target clock. **Pass: Fmax at or above the clock**; failing builds are marked `(fail)`,
the **best** build (the highest clock that passes) is in bold:

| CPU | clock: Fmax |
|-----|-------------|
| vm1 | 40.5: 81.0, 49.5: 83.3, 54: 83.5, 63: 81.5, 67.5: 82.1, 72: 78.7, 75.6: 75.7, 81: 81.9, **85.5: 85.6**, 90: 80.8 (fail) |
| vm3 | 40.5: 44.8, 49.5: 49.5, **54: 54.3**, 58.5: 52.5 (fail), 60.75: 51.0 (fail), 63: 60.3 (fail) |
| lsi | 40.5: 67.5, 49.5: 66.3, 54: 70.9, 58.5: 69.9, 60.75: 63.7, 63: 70.0, 67.5: 72.5, **72: 72.2**, 75.6: 74.6 (fail) |
| t11 | 40.5: 59.2, 49.5: 56.7, 54: 61.2, **58.5: 59.0**, 60.75: 58.6 (fail), 63: 59.6 (fail), 67.5: 61.0 (fail), 72: 63.2 (fail) |
| f11 | 40.5: 75.1, 49.5: 75.2, 54: 76.7, 60.75: 70.1, 63: 75.2, 67.5: 68.2, 72: 78.0, **75.6: 76.0**, 81: 78.8 (fail), 85.5: 81.1 (fail) |
| am4 | 40.5: 61.6, 49.5: 60.7, 54: 60.0, **58.5: 60.0**, 60.75: 54.2 (fail), 63: 55.5 (fail), 67.5: 60.6 (fail), 72: 61.0 (fail) |

Targets above the best clock: the vm1 fails at 90 MHz (80.8), the f11 at 81 and 85.5, the lsi at 75.6, the t11 at every clock from 60.75 to 72 MHz, the am4 at every clock from 60.75 to 72 MHz, the vm3 at 58.5, 60.75 and 63.
As on the vm2 the fitter is noisy: the Fmax does not follow the clock (the vm1 gets 85.6 at 85.5 MHz but 75.7 at 75.6; the t11 passes at 58.5 and fails at 60.75, 63, 67.5 and 72).
The vm3 gains nothing over the first pass (54 MHz, +0.3). The f11 and the vm3 are the biggest (about 20 % of the LUTs); unlike the DE0 (where the am4 was the slowest CPU) the
**vm1 is the fastest** here and the vm3 the slowest.

### The best builds on the board

Link test `tools/board_link_test.py --chunk 32` (the t11 with `--program t11`), the panel reports the CPU. Margin: Fmax minus the clock.

| CPU | Target | Clock, MHz | Link divisor | Fmax, MHz | Margin, MHz | LUT | Link test |
|-----|--------|------------|--------------|-----------|-------------|-----|-----------|
| vm1 | `vm1_mux_85_5` | 85.5 | 92 | 85.64 | +0.14 | 2525 | 9/9 |
| f11 | `f11_mux_75_6` | 75.6 | 82 | 76.03 | +0.43 | 4102 | 9/9 |
| lsi | `lsi_mux_72` | 72 | 78 | 72.23 | +0.23 | 2335 | 9/9 |
| t11 | `t11_mux_58_5` | 58.5 | 63 | 59.04 | +0.54 | 2294 | 9/9 |
| am4 | `am4_mux_58_5` | 58.5 | 63 | 59.98 | +1.48 | 1639 | 9/9 |
| vm3 | `vm3_mux_54` | 54 | 58 | 54.29 | +0.29 | 4249 | 9/9 |

(The vm2 is in its own section: `vm2_mux_60_75`, 60.75 MHz, 9/9.) The panel of these bitstreams rounds the clock down in steps of 5 MHz (85.5 MHz shows as 85, 75.6 as 75, 72 as 70, 58.5 as 55, 54 as 50); builds made after the clock record was added to `wb_panel` (docs/panel.md) show it exactly.
The builds with the least margin are the vm1 at 85.5 MHz (+0.14) and the lsi at 72 MHz (+0.23): they are the first to check again after any change.

The first pass of the other six CPUs, **`<cpu>_mux_54` for each**, also passes the link test 9/9 (vm1, vm3, lsi, t11, f11, am4; link divisor 58).

### The place and route option sweep

For the 13 targets just above the best builds, all six combinations of `-place_option 0/1` and `-route_option 0/1/2` (`p<place> r<route>`; `p1 r2` is the default of
`gw_project.py`). Fmax in MHz, the best combination in bold; **no build reaches its clock** (the last column: best Fmax minus the clock):

| CPU | Clock | p0 r0 | p0 r1 | p0 r2 | p1 r0 | p1 r1 | p1 r2 | Best | Margin |
|-----|-------|-------|-------|-------|-------|-------|-------|------|--------|
| vm1 | 90 | 84.6 | 85.5 | **85.7** | 76.2 | 80.9 | 80.8 | p0 r2 | -4.3 |
| vm1 | 94.5 | 88.6 | 87.7 | **90.2** | 84.6 | 82.9 | 87.0 | p0 r2 | -4.3 |
| vm1 | 99 | 76.0 | 77.1 | 76.5 | 79.7 | **85.0** | 83.5 | p1 r1 | -14.0 |
| f11 | 81 | 73.1 | 72.6 | 75.3 | 76.2 | 75.6 | **78.8** | p1 r2 | -2.2 |
| f11 | 85.5 | 75.9 | 75.9 | 76.9 | 77.3 | 77.8 | **81.1** | p1 r2 | -4.4 |
| lsi | 75.6 | 70.8 | 71.2 | 71.4 | 72.9 | 74.0 | **74.6** | p1 r2 | -1.0 |
| lsi | 81 | 74.1 | **75.8** | 74.6 | 72.9 | 75.2 | 74.7 | p0 r1 | -5.2 |
| t11 | 60.75 | 52.6 | 52.7 | 53.3 | 57.4 | 56.6 | **58.6** | p1 r2 | -2.1 |
| t11 | 63 | 57.3 | 57.7 | 58.5 | 58.8 | 58.5 | **59.6** | p1 r2 | -3.4 |
| am4 | 60.75 | 54.5 | **54.5** | 54.2 | 53.6 | 54.0 | 54.2 | p0 r1 | -6.2 |
| am4 | 63 | 53.9 | 54.1 | 54.0 | 54.8 | 54.9 | **55.5** | p1 r2 | -7.5 |
| vm3 | 58.5 | 48.8 | 48.9 | 50.5 | 50.5 | 51.8 | **52.5** | p1 r2 | -6.0 |
| vm3 | 60.75 | 48.9 | 51.2 | 51.6 | **51.7** | 51.5 | 51.0 | p1 r0 | -9.1 |

`p1 r2` is the best combination for 7 of the 13 targets; `p0 r2` wins 2, `p0 r1` 2, `p1 r1` 1 and `p1 r0` 1, so there is no combination that
is always the best and none of the others beats `p1 r2` where it matters (the closest miss is the vm1 at 94.5 MHz with `p0 r2`: 90.2 MHz, 4.3 MHz short). The best builds above (built with `p1 r2` only, their own clocks were not swept) stay the best of the six CPUs:
vm1 85.5, f11 75.6, lsi 72, t11 58.5, am4 58.5 and vm3 54 MHz. The sweep was one build per combination (no seeds).

## The debug module and GDB

Targets `<cpu>_mux_dbg_<MHz>` (49.5 and 54 MHz): the same as the plain ones plus `NANO20K_DEBUG = 1` (`wb_dbg` on channel 4 of the link, the bridge needs `--channels 5`)
and the counting-loop demo image of the DE0 debug targets (`image_dbg_demo_vm1`, `_vm2`, `_t11`; the lsi, f11 and am4 use the vm3 one). Fmax of the system clock in MHz
(pass: at or above the clock) and logic (LUT4 + ALU):

| CPU | 49.5 MHz | 54 MHz |
|-----|----------|--------|
| vm1 | 62.8 (6126) | 64.8 (6040) |
| vm2 | 51.8 (6522) | 57.5 (6491) |
| vm3 | 50.4 (7949) | 54.09 (7901) |
| lsi | 64.5 (6038) | 58.8 (6012) |
| t11 | 60.2 (5972) | 61.6 (5864) |
| f11 | 60.0 (7850) | 60.4 (7755) |
| am4 | 61.6 (5304) | 62.7 (5300) |

The debug module adds about 3600 LUT to every CPU (the vm2: 2800 to 6500); with it the vm3 (38 % of the device) and the f11 (37 %) are the biggest, the am4 the smallest (25 %). All 14 pass the timing analysis;
the vm3 at 54 MHz (+0.09 MHz) and the vm2 at 49.5 MHz (+2.3) have the least margin.

**Board test at 54 MHz** (`<cpu>_mux_dbg_54`; bridge on `/dev/ttyUSB2` with `--channels 5`, `tools/cpu11_gdb.py --dev <link-dir>/ch4 --listen 127.0.0.1:3368`):

```sh
tools/board_dbg_test.py --port 3368 --soak
build/gdb-pdp11/obj/gdb/gdb -batch -nx -x gdb-port/pdp11.gdbinit -ex "target remote 127.0.0.1:3368" -ex "info registers pc sp r0" -ex "x/3i \$pc" -ex stepi -ex stepi -ex stepi -ex detach
```

| CPU | `board_dbg_test --soak` | GDB session |
|-----|-------------------------|-------------|
| vm1 | 11/11, ALL OK | architecture pdp11, registers in octal, loop disassembly, 3 `stepi` |
| vm2 | 11/11, ALL OK | the same |
| vm3 | 11/11, ALL OK | the same |
| lsi | 11/11, ALL OK | the same |
| t11 | 11/11, ALL OK | the same |
| f11 | 11/11, ALL OK | the same |
| am4 | 11/11, ALL OK | the same |

The 11 checks: attach, 10 free runs stopped by Ctrl-C, 5 breakpoint stops, a write watchpoint in free run, memory and register access, and the soak (300 Ctrl-C stops at random moments,
200 breakpoint stops, 100 free run watchpoint stops and 40 random memory blocks of 1..1024 bytes, **0 bad in all of them on every CPU**, 2 to 3 minutes per CPU).
The GDB session stops in the demo loop (`inc r0` / `mov r0, @#3000` / `br`), shows `The target architecture is set to "auto" (currently "pdp11")`, `pc`, `sp` and `r0`
in octal, and three `stepi` move the PC along the loop. The demo loop is the program of this session; a compiled C program follows below.

The memory blocks of up to 1024 bytes of the soak pass although a plain write burst of more than about 64 bytes loses bytes on this board (next section): the debug protocol
is a request and reply exchange, which probably keeps the bursts short (not checked: the host program and the bridge were not changed for this board).

### The clock ladders of the debug builds

Targets `<cpu>_mux_dbg_<MHz>` from 49.5 to 72 MHz, default place and route options (`p1 r2`), one build per clock. Fmax of the system clock in MHz, **pass: at or above the clock**
(`(fail)` below it), the **best** build (the highest clock that passes) in bold:

| CPU | clock: Fmax |
|-----|-------------|
| vm1 | 49.5: 62.8, 54: 64.8, 58.5: 71.2, 60.75: 60.9, 63: 68.7, **67.5: 70.3**, 72: 62.3 (fail) |
| vm2 | 49.5: 51.8, **54: 57.5**, 58.5: 55.0 (fail), 60.75: 59.5 (fail), 63: 51.0 (fail), 67.5: 57.2 (fail) |
| vm3 | 49.5: 50.4, **54: 54.1**, 58.5: 47.6 (fail), 60.75: 51.9 (fail) |
| lsi | 49.5: 64.5, 54: 58.8, 58.5: 59.6, 60.75: 61.1, **63: 66.3**, 67.5: 63.1 (fail) |
| t11 | 49.5: 60.2, 54: 61.6, 58.5: 61.6, **60.75: 61.0**, 63: 59.7 (fail), 67.5: 65.8 (fail) |
| f11 | 49.5: 60.0, 54: 60.4, **58.5: 58.7**, 60.75: 59.6 (fail), 63: 58.0 (fail), 67.5: 56.0 (fail), 72: 60.3 (fail) |
| am4 | 49.5: 61.6, 54: 62.7, **58.5: 61.2**, 60.75: 57.0 (fail), 63: 58.1 (fail), 67.5: 60.8 (fail) |

| CPU | Best build | Clock, MHz | Fmax, MHz | Margin, MHz | LUT |
|-----|------------|------------|-----------|-------------|-----|
| vm1 | `vm1_mux_dbg_67_5` | 67.5 | 70.35 | +2.85 | 6152 |
| lsi | `lsi_mux_dbg_63` | 63 | 66.30 | +3.30 | 5973 |
| t11 | `t11_mux_dbg_60_75` | 60.75 | 61.02 | +0.27 | 5845 |
| f11 | `f11_mux_dbg_58_5` | 58.5 | 58.67 | +0.17 | 7704 |
| am4 | `am4_mux_dbg_58_5` | 58.5 | 61.16 | +2.66 | 5233 |
| vm2 | `vm2_mux_dbg_54` | 54 | 57.54 | +3.54 | 6491 |
| vm3 | `vm3_mux_dbg_54` | 54 | 54.09 | +0.09 | 7901 |

The debug builds gain less than the plain ones (the best builds pass the board test, below the ladder): the vm1 reaches 67.5 MHz (85.5 plain), the lsi 63 (72), the t11 60.75 (58.5 plain: here the debug build is the higher one, by fitter luck), the f11 58.5 (75.6), the am4 58.5 (58.5), and the
vm2 and vm3 stay at 54 MHz, where every higher clock fails (the vm3 at 54 MHz has +0.09 MHz). The fitter is noisy in the same way (the vm1 has +12.7 MHz at 58.5 but only +0.15 at 60.75; the vm2
fails at 58.5, 60.75, 63 and 67.5). The t11 at 60.75 MHz (+0.25) and the f11 at 58.5 MHz (+0.2) have the thinnest margins. No option sweep was made for the debug builds.

**Board test of the best debug builds** (2026-12-19; `tools/board_dbg_test.py --soak` and the GDB session of "The debug module and GDB", bridge with `--channels 5`):

| CPU | Build | `board_dbg_test --soak` | GDB session | Panel |
|-----|-------|-------------------------|-------------|-------|
| vm1 | `vm1_mux_dbg_67_5` (67.5 MHz) | 11/11, ALL OK, 0 bad | architecture pdp11, octal registers, disassembly, 3 `stepi` | system clock 65 MHz |
| lsi | `lsi_mux_dbg_63` (63 MHz) | 11/11, ALL OK, 0 bad | the same | 60 MHz |
| t11 | `t11_mux_dbg_60_75` (60.75 MHz) | 11/11, ALL OK, 0 bad | the same | 60 MHz |
| f11 | `f11_mux_dbg_58_5` (58.5 MHz) | 11/11, ALL OK, 0 bad | the same | 55 MHz |
| am4 | `am4_mux_dbg_58_5` (58.5 MHz) | 11/11, ALL OK, 0 bad | the same | 55 MHz |
| vm2 | `vm2_mux_dbg_54` (54 MHz) | 11/11, ALL OK, 0 bad | the same | 50 MHz |
| vm3 | `vm3_mux_dbg_54` (54 MHz) | 11/11, ALL OK, 0 bad | the same | 50 MHz |

The run times of the soak are the same for every clock (the 300 Ctrl-C stops about 57 s, the 200 breakpoint stops 52 s, the 100 watchpoint stops 18 s): the link, not the CPU, sets the pace.
The vm2 and vm3 are the 54 MHz builds of the first test, run again. The panel of these bitstreams shows the clock rounded down in steps of 5 MHz (an exact clock record came later). The GDB session with a compiled program (next section) was made with the 54 MHz builds only,
not with these faster ones.

### GDB with a compiled program

`gdb-port/example/main.c` (`add()` stores the sum in the global `counter`, `main` calls it five times and loops) compiled by `pdp11-aout-gcc` 15.2.0 for each CPU and debugged on the `<cpu>_mux_dbg_54`
build of the same CPU (2026-12-19). The option is the CPU's: **`-mbm1` for the vm1, `-mbm2` for the vm2, `-m10` for the vm3, lsi, t11, f11 and am4** (all of them remove the `setd`/`seti`
that GCC puts at the start of `main` and that trap on a CPU without an FPU; `-m10` is the base PDP-11 instruction set, which every CPU here has).

```sh
pdp11-aout-gcc -O0 -mbm2 -c gdb-port/example/main.c -o vm2.o
pdp11-aout-ld -Ttext 0x1000 -e _main -o vm2.out vm2.o          # 0x1000: away from the vectors and the demo code (see docs/gdb-port.md)
# bridge with --channels 5 on /dev/ttyUSB2 and tools/cpu11_gdb.py --dev <link-dir>/ch4 --listen 127.0.0.1:3368, then
build/gdb-pdp11/obj/gdb/gdb -batch -nx -x gdb-port/pdp11.gdbinit vm2.out -ex "set remotetimeout 30" -ex "target remote 127.0.0.1:3368" -ex load \
    -ex 'set $sp = 02000' -ex 'set $pc = main' -ex "break add" -ex continue -ex bt -ex finish -ex delete \
    -ex 'watch *(short*)&counter' -ex continue -ex continue -ex continue -ex detach
```

The same output on all seven CPUs: `load` puts `.text` (0x62 bytes) at 0x1000 and `.data` at 0x1062, `break add` stops at 0x1012 (after the prologue),
`bt` shows `#0 add`, `#1 main`, `finish` returns to `main` (0x104c), and the hardware watchpoint on `counter` stops three times with the old and new values `0 -> 01`, `01 -> 03`, `03 -> 06` (octal,
the stop is one instruction after the store, at `add+30`; the vm1 code from `-mbm1` is 4 bytes shorter there: `add+26`). So the unwinder and the debug module work with the vm1, vm3, lsi, t11, f11 and am4 as they did before only on the vm2 (DE0, QA7).
Still no source level debugging (the PDP-11 GCC emits no debug information), and only this one small program.

## The USB UART of the board loses bytes in bursts

The BL616 has no flow control towards the FPGA: a host write of more than about 64 bytes at 921600 baud loses bytes in the middle (256 bytes in one
write: 66 came back; 64-byte pieces with 3 ms between them, or traffic paced at 90 kB/s, pass). The SoC is not the cause: the echo of 2048 bytes
paced at 90 kB/s (98 % of the line rate) is exact. `tools/board_link_test.py --chunk 32` writes the echo test data in pieces (`--chunk-gap`, default 3 ms).
Other host programs (the panel, GDB, a terminal) send short messages and are not affected.

The link divisor is chosen so that the FPGA is **not slower** than the host (a slower echo overflows the FIFO of the channel), at most about 1.5 % faster.

## What was checked

| Check | Result |
|-------|--------|
| PLL lock and clock count (diagnostic design over the UART) | `LOCK = 1`, 54 MHz |
| UART loopback through the FPGA (`tx = rx`), 921600 baud | exact |
| `vm2_mux_54` (before the button fix): link test with `--chunk 32` | 9/9 |
| `vm2_mux_60_75`: link test with `--chunk 32` | 9/9; the panel reports board 3, vm2, 60 MHz, 8 LEDs, 5 keys |
| `vm1/vm3/lsi/t11/f11/am4_mux_54`: link test with `--chunk 32` | 9/9 each; and the best builds, vm1 85.5, f11 75.6, lsi 72, t11 58.5, am4 58.5 MHz: 9/9 each (see "The other six CPUs") |
| `<cpu>_mux_dbg_54` for the seven CPUs: `board_dbg_test.py --soak` and a GDB session | 11/11 each, 0 bad in the soak; GDB stops, shows the registers and steps (see "The debug module and GDB") |
| the best debug builds (vm1 67.5, lsi 63, t11 60.75, f11 58.5, am4 58.5, vm2 and vm3 54 MHz): `board_dbg_test.py --soak` and a GDB session | 11/11 each, 0 bad in the soak (see "The clock ladders of the debug builds") |
| `<cpu>_mux_dbg_54` for the seven CPUs: a C program compiled by `pdp11-aout-gcc`, `load`, `break add`, `bt`, `finish`, a watchpoint | the same output on all seven (see "GDB with a compiled program") |
| `gw_sh` build of `vm2_mux_54`, the 11 ladder targets and the 51 targets of the other six CPUs (18 first-pass, 33 clock search) and the 14 debug targets | all build (about 45 s to 1 min each, up to 6 in parallel) |

## Not done

- An option sweep for the debug targets (the clocks 49.5 to 72 MHz were built with the default options only); the option sweep of the other six CPUs covered only the 13 targets just above the best builds.
- GDB with a bigger program than the 4-function example, and source level debugging (the PDP-11 GCC has no debug output).
- The buttons S1/S2 and the LEDs were not tried (S1 was wired to the wrong panel key in the first build and is fixed in the sources; no board test after the fix).
- No long run; no check of the physical pin of the UART beyond the link test (it works).
- The bitstream is loaded into the SRAM only (volatile); programming the flash was not tried.
- The ladder was built once per target with two option sets (see above); the fitter is noisy, other seeds or Gowin versions may do better. A faster clock needs shorter half-cycle paths in the vm2 or a different arrangement of the two clock phases.
- A long run of any CPU (hours); only the link test (a few minutes) was done.

## Summary

| Question | Answer |
|----------|--------|
| Board | Tang Nano 20K (GW2AR-18C), the 27 MHz oscillator, the USB UART of the BL616 (`/dev/ttyUSB2`, never open `ttyUSB1`), 921600 baud with `--chunk 32` (the UART loses bytes in bursts of more than about 64) |
| What runs | all seven CPUs, plain and with `wb_dbg`; link test 9/9, `board_dbg_test.py --soak` 11/11 and GDB sessions (also with a program compiled by GCC) |
| Best clocks (plain) | vm2 60.75, vm1 85.5, f11 75.6, lsi 72, t11 58.5, am4 58.5, vm3 54 MHz; several builds have margins under 0.5 MHz |
| RAM | the BSRAM; the embedded SDRAM through `wb_sdram` / `wb_sdram_gw` ([mem_ctrl.md](mem_ctrl.md)) |
| Not done | the buttons and LEDs on the board, a long run, programming the flash, a GDB session with a bigger program, an option sweep of the debug builds |
