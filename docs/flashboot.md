# Boot ROM content from the SPI flash: design (not implemented)

Status: **path B chosen by the owner (2026-12-30); the TU58 idea was considered and dropped (a serial protocol emulator inside the FPGA for no gain over B).** Step 1 done: the sequential read mode of `wb_spiflash` (registers SQCTL 012 / SQD 014, simulated, not on a board yet; continuous READ with CS# low and a pause between bytes, simpler than the 16 byte refill described below). The other decisions (range, button, window, slot) are still open and the recommended answers are assumed. No flash write. Facts it rests on: the external 4 MB flash of the Nano 9K is blank and is not the FPGA configuration
source ([spiflash.md](spiflash.md), probe run on the board 2026-12-30); `wb_bootrom` is a 512 byte window at 0173000 with the absolute loader `sw/absldr.s` ([bootrom.md](bootrom.md)).

Goal: change what the PDP-11 boots without rebuilding or reprogramming the FPGA.

## Two ways to carry the bytes

### A. A copier into the BRAM of the boot ROM (the first idea, not recommended)

At power-up a state machine copies a ROM image from the flash into the `wb_bootrom` BRAM while the CPU is held in reset (`wb_rst` `sup_pwr_i`).
- Needs a write port on a BSRAM that keeps its `$readmemh` initial content: not verified for Gowin inference.
- A failure part way through a copy leaves the ROM half overwritten and the built-in image comes back only after a reconfiguration, so it needs a verify pass over the
  whole image first and the copy second, a header (magic, length, checksum), a timeout and the reset hold.
- The size is capped by the window: more than 512 bytes means more address space (the 0170000 idea, below).

### B. The flash as a second tape for the existing loader (recommended)

The absolute loader already loads any `.lda` into RAM and starts it, and a `.lda` already has a checksum per block. `sdboot_nano.lda` boots RT-11 from the SD card that way.
So the flash holds a `.lda` image, and the loader reads it like a paper tape.
- **Reader.** `wb_spiflash` gets a sequential mode that looks like the PC11 reader: a ready bit and a byte register; each read returns the next byte; the module refills 16 bytes at
  a time with READ (03) and counts the address up. It still sends only the three fixed opcodes (the whitelist test stays).
- **Loader.** A new image `absldr_sf.mem` (source `sw/absldr_sf.s`), used only by the flash targets; `absldr.mem` stays byte for byte as it is for the QA7, the DE0 and the
  existing 9K targets. It first reads the header at a fixed flash offset: magic word, then the `.lda` follows. A blank chip (`FF`), a wrong magic or a bad block checksum
  falls through to the paper tape reader, exactly as today. The built-in loader is never overwritten, so the ROM cannot be bricked by a bad image.
- **Size.** Limited by the RAM (4 MB PSRAM), not by a window. The ROM stays 512 bytes if the second reader fits (about 300 bytes are free); else the window grows to 1 KB at 0173000
  (the next free space has to be checked: the entry words at 0173400 are the PC/PSW pair of the vm2).
- **No new format**, no BRAM rewrite, no checksum scheme of our own.

## The window at 0170000 (owner's suggestion 2)

A larger ROM at 0170000 that is switched out of the address space before RT-11 starts. With B the boot code is transient and lives in RAM anyway, so ask what the window gives that the
RAM image does not. If it is still wanted it is a later step, with these constraints: 0170000 .. 0173000 overlaps 0172200 .. 0172377 (PAR/PDR of the CPUs with an MMU) and
very likely MMR3 at 0172516 is near it, whether the adapters decode these inside the CPU or on the bus has to be checked first; the switch-off latch must be cleared only by power-up, never
by the bus INIT (a RESET instruction under RT-11 would bring the ROM back); keep the entries at 0173000 / 0173400 so that the `rom_start` of the adapters does not change.

## Structural point: one external slave slot

`wb_soc` has one `x_*` slave port and the SD card uses it, but the flash boot is only useful together with the card (flash loader, then RT-11 from the card).
- (i) A second optional slave port `y_*` in `wb_soc` (off by default, no change for any existing target). It also keeps the flash reachable for a later read-only volume `SF.SYS`. **Preferred.**
- (ii) Flash registers inside the bootrom window: needs new `wb_soc` ports as well, and they vanish if the ROM is ever switched out.
The address comes from the decode table of `wb_soc` (the SD card has 17777400 .. 17777477; candidates: 17777300 or a free 64 byte block, to be checked against `docs/architecture.md`).
Because `wb_soc` changes, `sim_vm2` (40 `tty:` lines), `sim_vm1` (54) and `sim_lsi` (40) are rerun as after the arbiter refactor and must be identical.

## Writing the flash (never done by the FPGA; a host step, needs the owner's go-ahead)

The chip is written from the host, not by the design. `openFPGALoader` has `--external-flash`, `-o/--offset` (bytes), `--verify`, `--bulk-erase`, `--unprotect-flash`, `--skip-reset`; the
dangerous case is `-f` **without** `--external-flash`, which writes the internal flash that holds the owner's own FPGA image. Rules for the step:
- the owner names the range (offset and length) before anything is written; the plan below proposes 0 .. 0x10000 (64 KB, 16 sectors of 4 KB) for the image; nothing else is touched;
- the command always carries `--external-flash`, `-o`, `--verify`, never `--bulk-erase`; first run it as `--dump-flash`/read to see the tool's behaviour on the blank chip;
- the tool loads its own bridge bitstream into the SRAM, so the design must be loaded again afterwards; no flash write goes through our own bitstream;
- afterwards a `sfprobe` variant (the same tape, header dump) shows the magic and the first bytes: a read-back through our own reader.
The erase unit of the PUYA part (4 KB sector, 32/64 KB block) has to be read from its datasheet; the tool's own erase of the range is used, never our code.

## Recovery

A valid but buggy image would run on every boot. The loader takes the tape path when a button is held at reset: S1 is the reset, S2 (bit 1 of `keys_eff`, `NANO9K_BTN_HIGH`, `nano9k_top.v`)
is free on the target. Wiring it needs one more input of `wb_soc` or a register bit (to be chosen with (i)); the loader reads it at the start.

## Test plan

1. The module testbench gets the sequential mode (refill across 16 byte blocks, the address counting, back to back reads) and keeps the opcode whitelist and its mutations.
2. A `wb_soc` simulation with the flash model holding a tiny `.lda` (the `hello.lda` of `wb_bootrom/sw`): it loads and prints; a blank model leaves the loader on the tape path; a bad block checksum
   also falls to the tape path.
3. Board: the blank chip is the fallback case and can be tested at once with an SRAM load (a tape still boots); the valid-image run waits for the owner's write.
4. The first SD + flash target is built on a CPU with room (vm1, lsi, am4 or a non-`cp` f11), not on the `cp` builds that use 98 % of the logic of the Nano 9K for f11 and vm3.

## Decisions for the owner

1. **Path:** B (the flash as a second tape; recommended) or A (copy into the BRAM)?
2. **Flash range:** 0 .. 0x10000 for the image, or another offset and length (the range is also the only thing a later write may touch)?
3. **Skip button:** S2 held at reset selects the tape path?
4. **0170000 window:** still wanted after B, or dropped?
5. **Slot:** a second optional slave port `y_*` in `wb_soc` (recommended) or flash registers inside the ROM window?
