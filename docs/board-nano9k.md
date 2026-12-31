# Sipeed Tang Nano 9K (`boards/nano9k`)

The Sipeed Tang Nano 9K (Gowin GW1NR-9C: 8640 LUT4, 26 BSRAM of 18 Kb = 468 Kb, speed grade C6/I5, 64 Mbit HyperRAM PSRAM in the package) runs all seven CPUs through the generic `wb_soc` on the USB UART of the on-board BL702, from the BSRAM and from the PSRAM, with a microSD slot and RT-11 from the card.
It is the flow of [board-nano20k.md](board-nano20k.md) with another device (read that file for the build flow, the `rPLL` and the link); this page is what differs, the clock ladder and the state of each feature.

**State (2026-12-31)**, built with the Gowin IDE 1.9.8 (`gw_sh`) and loaded into the SRAM with `openFPGALoader`:

| Feature | State | Where |
|---------|-------|-------|
| BSRAM as the RAM (16 KB) | the vm2 only: `vm2_mux_22_5` and `vm2_mux_31_5` pass `tools/board_link_test.py --chunk 32` 9/9 (PI program, echo of 20000 random bytes, warm and power reset) | the ladder below |
| PSRAM as the RAM (`<cpu>_psram_<MHz>`, `wb_psram`, 2 KB write-back cache) | all seven CPUs: PI / link test 9/9 and the memory test `MWVOK` at 22.5 and 31.5 MHz, the speed benchmark; the vm1 up to 40.5 MHz, the lsi, am4 and f11 up to 49.5 MHz | [psram.md](psram.md) |
| `wb_dbg` with the PSRAM | built only (`<cpu>_psram_dbg_31_5`); does not fit on the vm3 and f11 | [psram.md](psram.md) |
| microSD slot (`wb_sdio`, 1-bit, 64 GB SDXC), boot ROM and `.lda` tapes | the five SD tapes pass on all seven CPUs at 22.5 MHz (and on the lsi at 49.5 MHz); RT-11FB boots from the card on six CPUs (not the t11) | [sdcard.md](sdcard.md), [rt11_sd.md](rt11_sd.md) |
| SPI flash probe | `wb_spiflash`: ID `85 60 16` (PUYA, 4 MB), blank in the samples | [spiflash.md](spiflash.md) |
| panel | 2 keys (S1 reset, S2) and 6 LEDs (`PANEL_SOC_LEDS(6)`, `PANEL_KEYS(2)`; no virtual timer, slow clock or halt key); the board ID is 4, `nano9k` | [panel.md](panel.md) |
| buttons and LEDs on the board | not tried | |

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

## Not done

- `wb_dbg` on the vm3 and f11 with the PSRAM (does not fit), the BSRAM targets of the other CPUs (vm3 and f11 with the 32 KB RAM and their MMU RAMs compete with `wb_dbg` for the 26 BSRAM), the buttons S1 / S2 and the LEDs on the board.
- The vm2 at 31.5 MHz with the PSRAM misses timing in the report but runs; the failing paths are all inside the vm2 (`cpu_0`), none in `wb_psram`; the PSRAM logic only makes the placement worse (Fmax 23 .. 24 MHz against 28 .. 33 MHz of the plain vm2).

## microSD slot

The slot is on bank 2 (3.3 V, `IO_TYPE=LVCMOS33`) and is wired for **1-bit SD mode** only (DAT1, DAT2 and the card detect are not connected):

| Pin | SD signal | Notes |
|-----|-----------|-------|
| 36 | `SD_CLK` | a 0 Ohm series resistor, no pull-up |
| 37 | `SD_CMD` | 10 kOhm pull-up to 3.3 V on the board |
| 38 | `SD_DAT3` | 10 kOhm pull-up |
| 39 | `SD_DAT0` | 10 kOhm pull-up |

`PULL_MODE=UP` in the `.cst` is safe (the idle level is high). The card is a 64 GB microSDXC (MediaRange MR955, Class 10, exFAT by default). The macro `NANO9K_SDIO` of `nano9k_top.v` puts the controller of [sdcard.md](sdcard.md) on the `x_*` port of `wb_soc` (pins in `boards/nano9k/syn/nano9k_sd.cst`, fileset `sdio`); the targets are `<cpu>_psram_sd_rom_22_5` of all seven CPUs and `lsi_psram_sd_rom_49_5`; the SD clock is `f / (4 (n - 2))` of the 22.5 MHz.

## SPI flash (read-only probe)

The 32 Mbit flash of the board (PUYA P25Q32U) is on the MSPI pins 59 (SCK), 60 (CS#), 61 (MOSI), 62 (MISO) of bank 1 (3.3 V); the project needs `set_option -use_mspi_as_gpio 1`. Target
`f11_psram_flash_rom_22_5` (`wb_spiflash` on the `x_*` port instead of the SD card, 22.5 MHz, Fmax 35.7 MHz in the build report) and the tape `lib/soc/tst/sfprobe_nano.lda`. Run on the board (SRAM load): ID `85 60 16`, 4 MB, blank in the samples (not the configuration source of the FPGA): [spiflash.md](spiflash.md).

## Summary

| Question | Answer |
|----------|--------|
| Board | Tang Nano 9K, GW1NR-9C, 27 MHz oscillator, UART `/dev/ttyUSB1` (never open `ttyUSB0`, the JTAG channel), 921600 baud |
| Clock limit | the vm2 from the BSRAM about 33 MHz (the fitter is noisy); with the PSRAM the lsi, am4 and f11 reach 49.5 MHz, the vm1 40.5 MHz |
| What runs | all seven CPUs from the PSRAM, the SD card with RT-11 on six, the flash probe; `wb_dbg` + PSRAM only on the CPUs that fit |
| Open | `wb_dbg` on the vm3 and f11, the buttons and LEDs, the identification of the card at 89 kHz with the new `SD.SYS` |
