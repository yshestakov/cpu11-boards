# SPI flash of the Tang Nano 9K: the read-only reader `wb_spiflash`

Status: **written, simulated and run on the board (2026-12-30, SRAM load, first run)**: JEDEC ID `85 60 16` (PUYA, 2^22 = 4 MB), status `00`, offset 0 read twice `SAME`, the first 16 bytes of all 1024 4 KB sectors and the last 16 bytes of the chip are `FF`: **the chip is blank (at least at those samples), it is not the configuration source of the FPGA**, so the earlier statement that it holds the bitstream was wrong and the whole 4 MB is free for our use. Only samples were read: the rest of each sector was not.

The board has a 32 Mbit serial NOR flash (PUYA P25Q32U) on the dedicated MSPI pins of the FPGA. Nothing here writes it. The aim of the probe is to find out
what is on the chip before anything else is planned (a ROM image for `wb_bootrom`, a read-only `SF.SYS` volume, see the end).

## Pins

From the Sipeed schematic (`Tang_nano_9K_3674_schematics.pdf`, page of the FPGA bank 1 and the flash):

| Signal | FPGA pin | Gowin name | Flash pin |
|--------|----------|------------|-----------|
| `sf_clk`  | 59 | IOR12B / MCLK  | SCLK |
| `sf_cs_n` | 60 | IOR12A / MCS_N | CS# |
| `sf_mosi` | 61 | IOR11B / MO    | SI / SIO0 |
| `sf_miso` | 62 | IOR11A / MI    | SO / SIO1 |

WP# / SIO2 and RESET# / SIO3 of the flash have 4.7 kOhm pull-ups to 3.3 V on the board, no FPGA pin (the schematic shows `R5`, `R6` 4.7K to VCCO0_1_2_3V3). The pins are
dual-purpose configuration pins: the project needs `set_option -use_mspi_as_gpio 1` (`gw_fusesoc.sh` sets it for the targets `<cpu>_psram_flash_*`; checked in the
project file). The pin file is `boards/nano9k/syn/nano9k_flash.cst` (LVCMOS33, bank 1 is 3.3 V in the pin table of the report).

**Answered by the probe: no, the chip is blank.** (Question was: is this chip the configuration source?) The GW1NR-9 has an embedded flash and configures from it, `openFPGALoader` writes it with `-f`
and the external chip with `--external-flash`. So the external chip may be empty or hold Sipeed demo data, and an earlier statement of this project ("the 32 Mbit flash holds
the bitstream, about 3.5 MB are free") was **not verified and is probably wrong**. The probe tells: a configuration bitstream at offset 0 shows as data in the first
sectors; an empty chip is all `FF`. Until it has run, treat the chip as the owner's and never write it.

## The module `lib/wb_spiflash`

Read-only by construction: the CPU never supplies an opcode. It selects an operation and the module sends one of three fixed opcodes: `9F` (JEDEC ID), `05` (status
register 1), `03` (READ with a 24-bit address). No write enable, erase, program or power-down opcode exists in the module. `tb/wb_spiflash_tb.v` logs every opcode
that reaches MOSI and fails on any other.

Registers (word access, `wb_soc` `x_*` slave at 17777400, the window of the SD card, which this target does not have):

| Offset | Name | |
|--------|------|-|
| 00 | ADRL | address bits 15:0 (read/write, ignored while BUSY) |
| 02 | ADRH | address bits 23:16 (bits 7:0) |
| 04 | CTL  | write: 1 = JEDEC ID, 2 = status, 3 = READ, 0 = nothing; a write while BUSY is ignored; read: the last operation |
| 06 | CNT  | number of data bytes minus 1 (0 .. 15) |
| 10 | STA  | bit 0 BUSY, bit 1 DONE (set at the end, cleared by the next start) |
| 12 | SQCTL | sequential read (the "tape" mode): write with bit 0 set (and bit 6 clear) starts READ 03 at ADR with CS# kept low; write with bit 6 (0100) set stops it (CS# high); other values do nothing, so `INC` of the status, which the PC11 loader does, is harmless; read: bit 0 active, bit 7 a byte is ready (like PRS of the PC11) |
| 14 | SQD | read: the byte; the read takes it and the next one is clocked in (SCK stops between bytes while one is unread, so nothing is lost); BUSY is set during the stream |
| 40 .. 56 | RX | the 16 received bytes as 8 words (byte 2n in the low half) |

SPI mode 0, SCK = clock / 8 (2.8 MHz at 22.5 MHz), CS# low for 4 clocks before and after the SCK edges and high for 8 clocks between two operations, MISO sampled in the
second clock of the high phase through two flip-flops.

## Test

The sequential mode (flashboot.md, path B) was added after the first probe run: 344 stream bytes in the testbench with slow and fast readers, stop with a byte waiting, early stop, restart,
ordinary READ after a stream, a write with bit 6, a write of 0 or of the status + 1 does not stop; 23 mutations of the module in all (13 of the first probe, 10 of the stream mode): 19 caught, 4 not: a start outside IDLE (the state machine ignores it: equivalent),
the start byte flag cleared twice (equivalent), and the sampling point one clock early (the model holds MISO steady through the high phase). Stop = bit 6 changed in step 2 of flashboot.md (it was a write of 0).
The probe tape and the
bitstream on the board were built before it and do not contain it.


`fusesoc --config fusesoc.conf run --target=sim yshestakov:wb:wb_spiflash` (about 3 s): a model of the flash (ID, status, READ) behind the Wishbone registers:
the ID, the status, READ of 1 .. 16 bytes at the start, the top and 60 random addresses, register readback, CTL = 0, writes while BUSY, a reset in the middle of an
operation, back to back operations, setup and hold of CS#, and the opcode whitelist. PASS prints the counters (74 commands, 7288 SCK clocks).
Mutations (13 tried; 10 caught): a wrong opcode (05 -> 06, 03 -> 02, 9F -> 90), op 0 starting, writes to the address while BUSY, a CS# gap of 1 clock, no CS# hold, the address byte order,
the RX word order and the count off by one are caught. Not caught: a start while BUSY (the state machine ignores `start` outside `S_IDLE`, so the mutation is
equivalent), and the sampling point moved by one clock either way (the model changes MISO 3 ns after the falling edge and holds it, so any sampling point in the high phase sees the
same bit: it is not a real hold-time check). **Timing against the real chip is what the board run checks.**

## Probe on the board

Tape `lib/soc/tst/sfprobe_nano.lda` (`build_sd_nano.sh`), target `f11_psram_flash_rom_22_5` (F11, 22.5 MHz, boot ROM and paper tape reader, the flash reader instead of the
SD card): load the bitstream into the SRAM (`gw.sh load`, never `flash`), start the bridge with `--lda lib/soc/tst/sfprobe_nano.lda`, it prints the ID, the status, 16 bytes
at 0 (read twice, `SAME` / `DIFF`), the last 16 bytes of the chip and a map of the 4 KB sectors (the first 16 bytes of each one).
The tape has not been run on a simulator (no flash model in SIMH); its first run is on the board.

## Later (not started)

- A ROM image for `wb_bootrom` in the flash: copy at power-up while the CPU is held in reset, a header (magic, length, checksum) with a fallback to the built-in image.
- The owner's suggestion: a larger boot ROM at 0170000 that is switched out of the address space (an address mux) before the RT-11 bootloader starts. Constraints to check
  first: 0170000 .. 0173000 overlaps 0172200 .. 0172377, the MMU registers on the CPUs that have one (are they decoded inside the CPU or on the bus?); the switch-off latch
  must be cleared only by power-up (DCLO), never by the bus INIT, or a RESET instruction under RT-11 would bring the ROM back.
- A read-only `SF.SYS` volume (postponed by the owner).
