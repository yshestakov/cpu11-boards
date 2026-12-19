# Sipeed Tang Nano 20K (`boards/nano20k`)

The Tang Nano 20K (Gowin GW2AR-LV18QN88C8/I7, GW2A-18, 20736 LUT4, 46 BSRAM of 18 Kb) with the generic `wb_soc`: the vm2, the console, the
virtual GPIO panel and the other channels over one serial link on the USB UART of the on-board BL616.

**Status (2026-12-19): the vm2 runs on the board at 60.75 MHz** (`vm2_mux_60_75`). Built with the Gowin IDE 1.9.8 (`gw_sh`), loaded into the
SRAM with `openFPGALoader`, link test `tools/board_link_test.py --chunk 32` 9/9 (PI program on the PDP-11, echo of 20000 random bytes,
warm and power reset over the link). The other CPUs, the buttons and the LEDs were not tried on this board (see the last section).

## What is where

| Path | Content |
|------|---------|
| `boards/nano20k/nano20k.core` | the core `yshestakov:boards:nano20k`: `vm2_mux_54` and the clock ladder `vm2_mux_<MHz>` (`.` is `_`) |
| `boards/nano20k/nano20k_defs.core` | the macros that the library files need before they are parsed (`WB_MEM_BYTE_LANES`); first in the dependency order |
| `boards/nano20k/rtl/nano20k_top.v` | the top: PLL, the `wb_soc`, two buttons as panel keys, six LEDs |
| `boards/nano20k/rtl/nano20k_pll.v` | the `rPLL` (27 MHz in), `clk_n` is the inverted `clk_p` |
| `boards/nano20k/syn/nano20k.cst` | pins (physical constraints) |
| `boards/nano20k/syn/nano20k.sdc` | the oscillator; Gowin derives the PLL clocks itself |
| `boards/nano20k/syn/nano20k_vm2_<MHz>.v` | the macros of one target: clock, link baud, CPU ID, the PLL divisors |
| `boards/nano20k/gw_project.py` | makes the `gw_sh` project script from the EDAM file of FuseSoC (see "Build") |
| `boards/nano20k/gw_fusesoc.sh` | the whole build: FuseSoC setup, `gw_project.py`, `gw_sh`; prints the bitstream and the Fmax |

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

The macros are in Verilog files (`syn/nano20k_<target>.v`). Gowin synthesis keeps a macro for the files that follow it, so `nano20k_defs.core`
(with `WB_MEM_BYTE_LANES`) is the first dependency and the target's file comes before the top.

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
"Max Frequency Summary"). **Pass: Fmax at or above the clock.** All with place algorithm 1 and route algorithm 2 except (1): the first two builds (49.5 and 54 MHz) used the default algorithms, and were not rebuilt. About 2800 LUT (13 %) and 17 % of the BSRAM.

| Target | PLL (27 * FB / ID) | Link divisor (baud) | Fmax, MHz | Result |
|--------|--------------------|---------------------|-----------|--------|
| `vm2_mux_49_5` | 11 / 6 | 53 (933962) | 56.8 (1) | pass |
| `vm2_mux_54` | 2 / 1 | 58 (931034) | 51.7 (1) | **fail** (54.2 before the button fix; the link test 9/9 was made with that build) |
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
| `gw_sh` build of `vm2_mux_54` and the 11 ladder targets | all build (about 45 s each, up to 6 in parallel) |

## Not done

- The other CPUs (vm1, vm3, lsi, t11, f11, am4) and `wb_dbg` (the debug module and GDB) on the Nano 20K.
- The buttons S1/S2 and the LEDs were not tried (S1 was wired to the wrong panel key in the first build and is fixed in the sources; no board test after the fix).
- No long run; no check of the physical pin of the UART beyond the link test (it works).
- The bitstream is loaded into the SRAM only (volatile); programming the flash was not tried.
- The ladder was built once per target with two option sets (see above); the fitter is noisy, other seeds or Gowin versions may do better. A faster clock needs shorter half-cycle paths in the vm2 or a different arrangement of the two clock phases.
