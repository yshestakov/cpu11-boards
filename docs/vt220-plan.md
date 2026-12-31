# A VT220-style text terminal on the Tang Nano 9K (HDMI): design notes

Status: **idea, nothing designed, built or measured.** These are the notes of a theoretical discussion of 2026-12-26, kept for review. Facts about the board (pins of the HDMI
connector, number of PLLs, the pin sharing of the two PSRAM dies) are from memory and have to be checked against the schematic and the Gowin datasheets before any work.

## The question

The Nano 9K has an HDMI connector. Would it be practical to build a text terminal like the DEC VT220 on it, with a second PSRAM controller on the second HyperRAM die as the
frame buffer? If that is expensive, a simple text console with the glyphs in a ROM is acceptable.

## A second PSRAM controller does not help

As far as I understand the board, the two dies of the PSRAM package share the CK, DQ and RWDS pins and differ only in the chip select. So:

- two controllers cannot run in parallel: they would drive the same pins;
- die 1 gives capacity, not bandwidth. A frame buffer in it competes with the CPU RAM for one HyperBus;
- using it needs a CS#1 output and an arbiter in `wb_psram` (today it drives die 0 only, 4 MB, see [psram.md](psram.md)).

## Text mode without the PSRAM (recommended)

| Item | Size |
|---|---|
| 80 x 24 cells, a character byte and an attribute byte (bold, underline, reverse, blink) | 1,920 x 2 = about 4 KB |
| 132 x 24 cells in 16 bits | about 6 KB |
| font, 256 glyphs x 16 bytes | 4 KB |

The cell RAM and the font ROM need about 4 to 6 BSRAM blocks (18 Kbit each). **The PSRAM builds already use 73 % of the 26 blocks (19, from the report of `vm1`, `vm2` and `vm3` at 31.5 MHz: the cache, the multiplexer FIFOs, the panel, the register and MMU RAMs), so 7 are free: it fits, but not with room to spare, and `wb_sdio` takes its FIFO blocks too.** The font could go into logic (a ROM of LUTs) if the blocks run out.

- **Logic.** Sync generator, cell fetch, glyph lookup, pixel shifter, TMDS encoder and OSER10 serialisers. A guess: a few hundred logic elements plus the encoder. The
  PSRAM builds use 37 to 67 % of the 8,640 (see [psram.md](psram.md)), so it fits next to every CPU; the vm3 (67 %) and f11 (64 %) are the tightest.
- **Clocks.** 640 x 480 at 60 Hz needs a 25.2 MHz pixel clock and 126 MHz for the serialisers. This takes a second PLL; the 9K should have two rPLLs, so the system PLL with
  the PSRAM clock phase stays as it is. To check in the datasheet, as is the speed of the LVDS output cells at 126 MHz.
- **Bus side.** A Wishbone slave on the `x_*` port of `wb_soc` (as `wb_sdio`): cell window, cursor and mode registers. Characters arrive from a PDP-11 program, or from a
  serial channel of the multiplexer (a DL11-style input feeding the escape-sequence parser, in hardware or in a supervisor program).
- **Keyboard.** The board has no USB host: keys come from the host over the UART link (a multiplexer channel).
- **VT220 features** to decide: 80 / 132 columns, double width and height lines, the DEC special graphics and supplemental character sets, soft fonts (DRCS, would need a
  writable glyph RAM), scrolling regions, attributes.

## A frame buffer in the PSRAM

Only graphics would need it (Tektronix or ReGIS emulation, 4 or 8 bits per pixel).

- 640 x 480 at 1 bit per pixel is 38 KB, which still fits in BSRAM.
- 640 x 480 at 8 bits per pixel needs about 25 MB/s of continuous reads. `wb_psram` reads 10 to 12 MB/s sequentially and fills a cache line at about 19 MB/s (measured, see
  [psram.md](psram.md)), so a dedicated burst-read engine into a line buffer would be needed. The HyperRAM also limits the length of one burst (tCSM).
- That engine needs an arbiter against the CPU cache misses, and every video fetch stalls the PDP-11.
- It is real design work.

## Proposed order

1. Text mode: cell RAM plus font ROM in BSRAM, 80 x 24 and 132 x 24, the VT220 attributes, on one CPU (vm2) first.
2. A parser for the escape sequences and the connection to a multiplexer channel.
3. Only if graphics are wanted: the line-buffer engine on the PSRAM, with the arbiter.

## Open questions

- HDMI connector pins and the differential output standard of the 9K (from the schematic `Tang_Nano_9k_3672`).
- The second rPLL: the output ranges, and whether the 126 MHz serial clock fits the I/O.
- Which resolution: 640 x 480 (simplest) or 720 x 400 (the 9 x 16 cells of the VT220 give 80 x 25 with 720 x 400).
- Where the escape-sequence parser lives (hardware, or a program on a supervisor CPU, see the "Direction" section of `AGENTS.md`).

## Summary

An idea only (2026-12-26): a VT220-style text terminal on the HDMI output of the Tang Nano 9K, text mode first (cell RAM and a font ROM in BSRAM, 80 x 24 and 132 x 24), a frame buffer in the PSRAM only if graphics are wanted; nothing designed, built or measured, and the board facts have to be checked against the schematic.
