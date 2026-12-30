# Sipeed Tang Nano 9K (`boards/nano9k`)

The Tang Nano 9K (Gowin GW1NR-LV9QN88PC6/I5, device name `GW1NR-9C`: 8640 LUT4, 26 BSRAM of 18 Kb = 468 Kb, speed grade C6/I5, 64 Mbit PSRAM in the package)
with the generic `wb_soc`: the vm2, the console, the virtual GPIO panel and the other channels over one serial link on the USB UART of the on-board BL702.
It is the flow of [board-nano20k.md](board-nano20k.md) with another device; read that file for the build flow, the `rPLL` and the link.

**Status (2026-12-25): only the vm2 plain (`vm2_mux_<MHz>`; the panel board ID is 4, `nano9k`), the RAM is the BSRAM (16 KB).** Built with the Gowin IDE 1.9.8 (`gw_sh`), loaded into the SRAM with
`openFPGALoader`. **`vm2_mux_22_5` and `vm2_mux_31_5` (a timing report below the clock, see the ladder) pass `tools/board_link_test.py --chunk 32` 9/9** (PI program on the PDP-11, echo of 20000 random bytes, warm and power reset).
The panel has 2 keys (S1 reset, S2) and 6 LEDs, as the board has (`PANEL_SOC_LEDS(6)`, `PANEL_KEYS(2)`); there are no virtual timer, slow clock and halt keys.
**The PSRAM as the RAM (2026-12-25):** targets `vm2_psram_<MHz>` (PI program) and `vm2_psram_mem_<MHz>` (memory test `MWVOK`), 22.5, 27 and 31.5 MHz, with `wb_psram` (a controller written from the datasheet, see [psram.md](psram.md)) and a 2 KB write-back cache. **Run on the board: `vm2_psram_22_5` and `vm2_psram_27` pass the link test 9/9, `vm2_psram_mem_22_5` and `vm2_psram_mem_27` print `MWVOK`; the panel reports `memory PSRAM 4 MB, window 64 KB`** (memory type 4). The panel shows 10 LEDs: the 6 of the board and 4 virtual memory LEDs (as the SDRAM targets of the 20K; `nano9k.json` names only the 6). The vm2 at 31.5 MHz has a timing report below the clock (Fmax 23..29 MHz) but runs: link test 9/9 and `MWVOK` 9 of 9 on the board (not a margin to rely on). **PI program and link test (9/9) of all seven CPUs from the PSRAM at 22.5 and 31.5 MHz** (`<cpu>_psram_<MHz>`; the t11 its test program), `MWVOK` on all of them. **`wb_dbg` with the PSRAM does not fit on the vm3 and f11 (110 % and 107 % of the logic) and costs about 3600 logic elements on the others** (`<cpu>_psram_dbg_31_5`, build only), see [psram.md](psram.md). **Speed and resources of all seven CPUs on the PSRAM (the `<cpu>_psram_bench_<MHz>` targets with `wb_timer`, vm1 .. t11 at 22.5 and 31.5 MHz run on the board) are in [psram.md](psram.md).** **The vm1** (`vm1_psram_<MHz>`, register RAM in the BSRAM, Fmax 40..43 MHz) passes the link test 9/9 at 22.5, 27, 31.5 and 36 MHz and `MWVOK` at 22.5 and 31.5; 40.5 MHz passes too with another read capture (`PAIR 0`, CK 135 degrees; with the settings of 31.5 MHz it fails, see [psram.md](psram.md)); 22.5 MHz has 3 MHz of margin, 27 MHz only 0.2 MHz (the fitter is noisy). **The lsi, am4 and f11 pass the link test 9/9 from the PSRAM at 22.5, 31.5, 36, 40.5, 45 and 49.5 MHz** (`<cpu>_psram_<MHz>`; 40.5 MHz and above with `PAIR 0`, CK 135 degrees, far above the Fmax of their timing reports; the limit was not found), see [psram.md](psram.md).
The other six CPUs, the debug module `wb_dbg`, the buttons and the LEDs on the board were **not tried**.

## What differs from the Nano 20K

| | Nano 20K | Nano 9K |
|---|---|---|
| FPGA | GW2AR-LV18QN88C8/I7, 20736 LUT, 46 BSRAM | GW1NR-LV9QN88PC6/I5, 8640 LUT, 26 BSRAM; **slower grade** |
| gw_sh device | `GW2AR-LV18QN88C8/I7 -name GW2AR-18C` | `GW1NR-LV9QN88PC6/I5 -name GW1NR-9C` (`gw_project.py` defaults) |
| rPLL | VCO 500..1250 MHz | **VCO 400..1200 MHz**, PFD 3..400 MHz (DS117 table 3-21, GW1NR-9 C6/I5) |
| clock | pin 4 | pin 52 (27 MHz) |
| UART (USB) | BL616, pins 69 / 70, `/dev/ttyUSB2` | BL702, **pin 17 FPGA_TX, pin 18 FPGA_RX**, `/dev/ttyUSB1` |
| buttons | pins 88 / 87, MODE pins, read 1 pressed | **pins 3 / 4 (S1 / S2), 1.8 V bank, 10 K pull-up: read 0 pressed** (`NANO9K_BTN_HIGH 0`) |
| LEDs | pins 15..20, 3.3 V | **pins 10, 11, 13, 14, 15, 16 (LED1..6), bank 3 at 1.8 V (`LVCMOS18`)**, active low |
| memory | embedded SDRAM | embedded PSRAM (HyperRAM, own controller `wb_psram`, docs/psram.md) |
| Fmax of the vm2 | about 55 to 68 MHz | **about 28 to 33 MHz** |

The pins come from the schematic `Tang_Nano_9k_3672_Schematic.pdf` (sheet `GW1NR 9K`); the documents are in `~/work/sipeed`: DS117 (data sheet), UG803 (pinout),
UG284, IPUG525 (PSRAM interface IP; not usable here, see [psram.md](psram.md)). The polarity of the buttons was read back from the board (both read 1 with nothing pressed); S1 pressed was not tried.

## USB ports on the host (Ubuntu, one board)

The FT2232-like device `0403:6010` "JTAG Debugger": **interface 0 is the JTAG channel** (`openFPGALoader`, `/dev/ttyUSB0` on the host that has no other adapter),
**interface 1 is the UART: `/dev/ttyUSB1`**. Do not open `/dev/ttyUSB0` as a serial port (it is the MPSSE channel; it was done once by mistake, the next `gw.sh load` failed with an
unknown IDCODE once and worked after `gw.sh detect`). After a bitstream load the kernel creates the ports again.
**The first `cpu11_mux.py run` after a load did not synchronise** ("no ESC 0xFF from the FPGA yet"), the second start did, in all four loads of the session (the cause was not looked for);
`board_test.sh` starts the bridge up to three times.

## Build and test

```sh
boards/nano9k/gw_fusesoc.sh vm2_mux_31_5        # about 85 s; build root $HOME/work/tmp/nano9k-vm2_mux_31_5
boards/nano9k/gw_batch.sh -j 5 vm2_mux_22_5 vm2_mux_27 ...   # several builds, one RESULT line each (--sweep: the place and route options)
boards/nano9k/board_test.sh link vm2_mux_31_5   # loads into the SRAM, starts the bridge on /dev/ttyUSB1, runs board_link_test.py --chunk 32
boards/nano9k/gen_targets.py [--check]          # writes syn/nano9k_<cpu>_<MHz>.v and the filesets and targets of nano9k.core
```

Files: `nano9k.core`, `nano9k_defs.core` (the macros that the library files need first), `rtl/nano9k_top.v` (the top of the nano20k without the SDRAM branch),
`rtl/nano9k_pll.v`, `syn/nano9k.cst`, `syn/nano9k.sdc`. The vm2 uses about 2800 LUT (32 %) and 30 % of the BSRAM.

## The clock ladder of the vm2

Fmax of the system clock from the timing analysis, default options (`-place_option 1 -route_option 2`); **pass: Fmax at or above the clock**. Link divisor floor(f / 921600).

| Target | PLL (27 * FB / ID) | Fmax, MHz | Result |
|--------|--------------------|-----------|--------|
| `vm2_mux_18` | 2 / 3 | 28.3 | built only |
| `vm2_mux_22_5` | 5 / 6 | 28.0 | **pass, board test 9/9** |
| `vm2_mux_27` | 1 / 1 | 23.8 (p0r1: 30.7, p0r2: 30.3, p0r0: 28.8) | fail with the default options, the others pass; not run on the board |
| `vm2_mux_30` | 10 / 9 | 26.9 | fail |
| `vm2_mux_31_5` | 7 / 6 | 31.6 first build, **30.0** after the board ID change (the same logic otherwise) | no margin or below it; **board test 9/9 with both builds** |
| `vm2_mux_36` | 4 / 3 | 27.1 | fail |
| `vm2_mux_40_5` | 3 / 2 | 33.2 | fail |
| `vm2_mux_45` | 5 / 3 | 31.7 | fail |
| `vm2_mux_49_5` | 11 / 6 | 31.9 | fail |
| `vm2_mux_54` | 2 / 1 | 33.0 | fail |

The fitter is noisy (as on the 20K): the Fmax does not follow the target. The limit is about 33 MHz. A diagnostic design (PLL locked, clocks running, UART TX and RX, button levels, sent
over the UART) is how the pins, the polarity of the buttons and the PLL settings (27 MHz: IDIV_SEL 0, FBDIV_SEL 0, ODIV_SEL 32; 54 MHz: 0, 1, 16) were checked; it is not in the repository.

## Next steps (not done)

- the other CPUs (vm1 vm3 lsi t11 f11 am4): copy their entries from `boards/nano20k/gen_targets.py`; vm3 and f11 with the 32 KB RAM, the MMU RAMs and `wb_dbg` compete for 26 BSRAM
- `wb_dbg` targets, the buttons S1 / S2 and the LEDs on the board
- the PSRAM: other CPUs, the vm2 at 31.5 MHz misses timing in the report but runs; the failing paths are all inside the vm2 (`cpu_0`: reset, `mc_drdy`, `br_iocmd`, `wb_iak`), none in `wb_psram`; the PSRAM logic only makes the placement worse (Fmax 23..24 MHz against 28..33 MHz of the plain vm2). Speed of the PI program from the PSRAM against the BSRAM: not compared

## microSD slot

The board provides a MicroSD slot to extend MicroSD or TF card.
TF (microSD) card pins are located on Bank 2 (VCCO = 3.3V), so you should
set `IO_TYPE=LVCMOS33` in your .cst constraints file.

Below table shows the hardware pinout of MicroSD slot (all pins have `IOSTANDARD LVCMOS33`):

| Pin | sdio signal | SPI      | Notes         |
|-----|-------------|----------|---------------|
|     | SD_DAT2     |          | not connected |
| 38  | SD_DAT3     | CS       | |
| 37  | SD_CMD      | MOSI     | |
| 36  | SD_CLK      | CLK      | | 
| 39  | SD_DAT0     | MISO     | |
|     | SD_DAT1     | | not connected |
|     | SD_CD       | | not connected |

An example of `*.cst` file for TF card slot wired for SPI mode:

```
IO_LOC  "tf_sclk" 36;
IO_PORT "tf_sclk" IO_TYPE=LVCMOS33 PULL_MODE=UP DRIVE=8;

IO_LOC  "tf_mosi" 37;
IO_PORT "tf_mosi" IO_TYPE=LVCMOS33 PULL_MODE=UP DRIVE=8;

IO_LOC  "tf_cs"   38;
IO_PORT "tf_cs"   IO_TYPE=LVCMOS33 PULL_MODE=UP DRIVE=8;

IO_LOC  "tf_miso" 39;
IO_PORT "tf_miso" IO_TYPE=LVCMOS33 PULL_MODE=UP;
```

_External Pull-Ups._ The board includes external 10kΩ pull-up resistors to 3.3V
on CS (pin 38), MOSI (pin 37), and MISO (pin 39), while SCLK (pin 36) has a 0Ω
series resistor. Setting `PULL_MODE=UP` in the .cst file is safe and matches the
idle high state of SPI/SD lines.


In this experiment, we are usinng 64GB Class 10 Micro SDXC card provided by MediaRange.
The MediaRange 64GB microSDXC Class 10 (model MR955) is rated for sequential
read speeds up to 60 MB/s and sequential write speeds up to 15 MB/s.
Workload Fit: Well suited for general storage, Full HD (1080p) recording, and sequential block transfers, but not rated for 4K video or heavy random I/O (no A1/A2 app-performance rating)

The Micro SDXC card meets following key specifications:
* Speed Class: Class 10 (C10) — 10 MB/s minimum sustained write speed;
  frequently paired with UHS Speed Class 1 (U1) and Video Speed Class V10 (same 10 MB/s baseline)
* Bus Interface & Peak Transfer: Commonly UHS-I (up to 104 MB/s theoretical bus max; real-world retail sequential reads are often around 45–100 MB/s depending on the model)
* Capacities: Typically 64 GB, 128 GB, 256 GB, and 512 GB (SDXC tier; some product lines span both SDHC and SDXC)
* File System: exFAT by default (supports files larger than 4 GB; requires an SDXC-compatible host).
* Voltage: Nominal 2.7 V–3.6 V (3.3 V standard signaling; UHS-I modes can negotiate lower signaling voltage on supported hosts)


## SPI flash (read-only probe)

The 32 Mbit flash of the board (PUYA P25Q32U) is on the MSPI pins 59 (SCK), 60 (CS#), 61 (MOSI), 62 (MISO) of bank 1 (3.3 V); the project needs `set_option -use_mspi_as_gpio 1`. Target
`f11_psram_flash_rom_22_5` (`wb_spiflash` on the `x_*` port instead of the SD card, 22.5 MHz, Fmax 35.7 MHz in the build report) and the tape `lib/soc/tst/sfprobe_nano.lda`. Run on the board (SRAM load): ID `85 60 16`, 4 MB, blank in the samples (not the configuration source of the FPGA): [spiflash.md](spiflash.md).
