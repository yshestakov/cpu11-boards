# SD card on the DE0 with the ZipCPU SDIO controller (plan)

Status: **plan, nothing built or run yet.** Written on 2026-12-25 after reading the sources of
[ZipCPU/sdspi](https://github.com/ZipCPU/sdspi) (checked out at a7403ac). The card is a 16 MB SD card in the DE0 socket.

## What the board gives

From the DE0 User Manual v1.1, section 4.10 and Table 4.14 (the same pins are in `xen/de0/syn/de0.qsf`; `boards/de0/syn/de0_sd_pins.tcl`): the socket is wired to
`SD_CLK` (PIN_Y21), `SD_CMD` (PIN_Y22), `SD_DAT0` (PIN_AA22), `SD_DAT3` (PIN_W21) and `SD_WP_N` (PIN_W20, active low). The manual says "SPI and 1-bit SD mode" and its own demonstration limits the card to 2 GB. `DAT1` and `DAT2` are not connected and there is no card-detect pin. So the
only native mode is **1-bit SD** (3.3 V, up to 25 MHz). 4-bit SDIO is impossible on this board; the controller is
configured with `NUMIO = 1`. `DAT3` is not used in SD mode (the card pulls it up): leave it an input.

## The controller

`ZipCPU/sdspi` holds two controllers. The SPI one is `rtl/spi/`; the SD/SDIO/eMMC one is `rtl/sdio/` (the name "sdspi" is only the
repository). Licence **GPL-3.0**: check that this is acceptable for cpu11-boards before the code goes into the repository (or keep it as a
separate library, like `sdram_controller`).

| File | Role |
|---|---|
| `sdio/sdio.v` | the host controller (everything but the pins) |
| `sdio/sdwb.v` | its Wishbone slave: 32-bit data, `i_wb_addr[3:0]` (16 registers), FIFO RAM of `2**LGFIFO` bytes |
| `sdio/sdfrontend.v` | the pin side (IO buffers, SD clock, sampling); three variants chosen by `OPT_SERDES` / `OPT_DDR` |
| `sdio/sdio_top.v` | wrapper of both, with the AXI-Lite and Wishbone variants selectable; the one to instantiate first |
| `bench/verilog/mdl_sdio.v`, `tb_wb.v` | an SD card model and a Wishbone testbench |
| `sw/emmcdrv.c`, `diskio.c` | the C driver (command sequences: the reference for the PDP-11 driver) |

Settings for the DE0:

- `NUMIO = 1`, `OPT_EMMC = 0`, `OPT_SERDES = 0`, `OPT_DDR = 0`, `OPT_DMA = 0`, `OPT_1P8V = 0`, `OPT_CARD_DETECT = 0` (tie `i_card_detect` high).
  `OPT_DDR = 1` wants DDR IO cells and is not needed: with both options 0 the SD clock is the system clock / 2 at most (divider 0 .. 2; section "The SD clock, read from `sdckgen.v`").
- Clock the controller from the 50 MHz clock of the SoC: SD clock 25 MHz at most (the divider 2; the **earlier text said 12.5 MHz, which was wrong**, see the section "The SD clock, read from `sdckgen.v`"), no clock crossing. A 100 MHz SoC clock would give 50 MHz,
  which is over the limit of a card in the default speed mode: `wb_sdio` limits the divider (`CLK_HZ`, `SD_MAX_HZ`) or runs the controller in its own clock (`ASYNC = 1`).
- `LGFIFO = 10` or 11 (1 or 2 KB, one or two M9K blocks): enough for a 512-byte block. The data moves by the CPU through the FIFO registers (`FIFOA`, `FIFOB`),
  no DMA master is needed.
- `i_hsclk` is not used without SERDES; tie it to the clock.
- `o_int` can feed a vector of `wb_vic` later; the first driver polls.

Registers (word index in `sdwb.v`): 0 `CMD`, 1 `ARG`, 2 `FIFOA`, 3 `FIFOB`, 4 `PHY` (clock divider, width, ...), 8 `TRIM`, 9 `RXTRIM`
(TRIM is for the SERDES front end only).

## Integration into cpu11-boards

1. **Core.** The upstream `sdspi.core` is CAPI=1 and lists only the SPI files, so it is of no use. Write a CAPI=2 core `yshestakov:ip:sdio`
   in the fork of the repository on a `fusesoc` branch (as for `sdram_controller`), with the `rtl/sdio` files (without the AXI and DMA
   leaves if they are not needed: check the `generate` blocks) and register the fork in `fusesoc.conf`.
2. **`lib/wb_sdio`** (own core): the bridge between the 16-bit `wb_soc` slave bus and the 32-bit Wishbone of `sdwb`, plus the instance of `sdio` with the
   parameters above, with the pins as ports. The bridge is the real work. PDP-11 words are 16 bits and `CMD`/`ARG` are 32 bits, so every register
   takes two words: low half at +0, high half at +2. A write of the high half starts the 32-bit write with the low half latched earlier; a read of the
   low half starts the 32-bit read and latches the high half for the next read. The FIFO registers transfer a whole 32-bit word per access, so one
   512-byte block is 128 such accesses (256 PDP-11 word accesses).
   `sdwb` has `o_wb_stall` and an ack: check that it never withdraws the ack in the middle of a pair.
3. **Address.** A 64-byte window (16 registers x 4 bytes) in the I/O page, free: for example 17777400..17777477 (the used ones are 17777550 reader, 17777560
   UART, 17777700..17777777 the CPU registers and the GPIO). Add a parameter `SDIO` to `wb_soc` (or a slave port like `mem_*` and place the bridge in the board
   top, which keeps `wb_soc` free of a GPL dependency).
4. **Board.** `de0_top.v` with a macro `DE0_SDIO`: ports `de0_sd_clk`, `de0_sd_cmd` (inout), `de0_sd_dat0` (inout), `de0_sd_dat3` (input); pin
   locations in `syn/de0_sd_pins.tcl` (done, included only with the macro, as `de0_sdram_pins.tcl`); weak pull-up on `CMD` and `DAT0` if
   the card needs it. New targets `<cpu>_sdram_sd` next to `<cpu>_sdram_rom`.
5. **Simulation first.** The bench of the repository (`bench/verilog`, a card model `mdl_sdio`) with the Wishbone bridge in front, run with Icarus
   (the repository has Verilator and Icarus flags). Check Quartus 13 on `sdio.v`: 25 kLoC with `generate`, `{{{` folds and a few constructs
   that Quartus 13 may reject (the same kind of work as for the Gowin IP: `--setup`, then `quartus_map`).
6. **PDP-11 test** (`lib/soc/tst/sdtest.s`, loaded by the boot ROM tape as the soak): CMD0, CMD8, ACMD41, CMD2/3/7, CMD17 of block 0, print the
   first bytes and the 0x55AA signature on the console. The command sequence follows `sw/emmcdrv.c`. Later: a write/read-back test of a block, then a
   small block-device driver (RK05 or MSCP style) so that RT-11 or a test program can use it.

## Points to settle on the board

- A 16 MB card is an old SD 1.x (SDSC, byte addressed, `CMD8` answers illegal command) or even an MMC. The controller issues commands, the driver has to do the
  initialisation for such cards. MMC needs `CMD1` and is a different path; look at the card first.
- The sample point on `CMD` and `DAT0` (`DEF_SAMPLE_SHIFT`, `PHY` register) must be found on the board at the first run; with 12.5 MHz it is not critical.
- The pins of the SD socket on the DE0 are 3.3 V, the card is powered by the board: nothing to switch.
- The card is not hot-plug safe in this design (no card-detect): insert it before the power-up or reset the controller from the driver.

## Effort

Core and bridge (items 1 and 2): small, simulation included. Item 5 (Quartus 13 on the foreign RTL) is the risk. The first
run on the board with a console dump of block 0 is a day's work after that, the driver for RT-11 more.

## Test program (2026-12-25, run on the DE0)

`lib/soc/tst/sdtest.s`, tape `sdtest.lda` (1329 bytes, start 01000), loaded by the boot ROM like `memsoak.lda`. It is read-only: CMD0, CMD8, CMD55 + ACMD41 until ready, CMD2 (CID), CMD3
(RCA), CMD7, CMD17 of block 0, then prints on the console the CID, the RCA and the OCR, the first 32 bytes of the block (as 16-bit words, first byte = high byte), the last word
(a boot signature 0x55AA shows as `55AA`) and `OK`, or `FAIL <stage> <status>` where the stage is the command (`0 8 A 2 3 7 R`) and the status the high and low half of the CMD register.
The controller keeps its default clock (100 kHz at 100 MHz), CMD and DAT are push-pull (the PHY register is written first). The same sequence with the same PHY bits is what
`lib/wb_sdio/tb/wb_sdio_tb.v` runs against the card model (4655 accesses, passes), and the program itself ran on the board (below).

```sh
lib/soc/tst/build_sd.sh            # sdtest.lda and sdls.lda (pdp11-aout-as -I, ld, mkmem.py, mem2lda.py); TMPDIR for the scratch directory
```

The routines are in `lib/soc/tst/sdlib.s` (included by `sdtest.s` and `sdls.s`): `sdinit`, `readsec` (a sector number in `lbal:lbah` to 512 bytes in the byte order of the card), `setphy`, `cmd`, the console output.
This assembler (`pdp11-aout-as`) reads a number without a leading zero as **decimal** (`13(r4)` is 13, not 11): write the octal numbers with the zero.

Run it with `vm2_sdram_sd` loaded on the DE0 and the tape served on channel 1 (`tools/cpu11_mux.py --lda` or the tape server used for the soak), console on channel 0.
If the card is an MMC, ACMD41 never gets ready (stage `A`): MMC uses CMD1.

**Run on the board, 2026-12-25** (`vm2_sdram_sd` programmed with `quartus_pgm`, the tape served by `cpu11_mux.py --lda lib/soc/tst/sdtest.lda` on the PL2303 adapter, which is `/dev/ttyUSB3` now: the
numbers of the USB serial devices change, look at `/dev/serial/by-id`). The 16 MB card initialised at the first attempt: CID `0150 4153 3031 3642 437D 08CA 1600 55DB`, RCA `CA16`, OCR `80FF8000` (ready, not high
capacity: an SDSC card), CMD7 and CMD17 answered with the status `0001` (no error), the last word of block 0 is `55AA`, the program printed `OK`. Block 0 is a valid MBR: zeros up to the partition table at offset 0x1BE, one entry (boot flag 0, start CHS 0/1/26, type 0x01 = FAT12, start LBA 57, 29063 sectors = 14.2 MB), signature `55AA`
(the dump is in the form the program prints it: 8 words of 2 bytes per line, the first byte of a word is the high byte). It has not been compared with a host read of the card, but it is far too
structured to be a transfer fault. An earlier version of the program printed the first words as `0000 04D6 04D6 ...`: that was a bug of the program (`put16` clobbers r3, which was the pointer of the dump, so it
printed the vector table at 040), not the card.

The first run printed `FAIL` with a status of `FFFF FFFF`: the program's own wait for CMD17 (65536 polls) was shorter than the read of 512 bytes at the default clock (the divider 0xFC at 50 MHz
is about 50 kHz, a block takes about 80 ms), so the wait is 32 times longer now. The clock of the SD card is the next thing to speed up (the PHY register).

## The SD clock and the root directory of the FAT12 volume (`sdls.s`, 2026-12-25, run on the DE0)

`lib/soc/tst/sdls.s`, tape `sdls.lda` (start 01000), same hardware and tape service as above.

**The clock.** The divider is the low byte of the PHY register. With `OPT_DDR = OPT_SERDES = 0` the SD clock goes down as 1 / n (the smallest divider is 2; the default 0xFC is about 100 kHz on a 100 MHz clock). **The first guess of this section, the system clock / (2 * n), was wrong:
the throughput measured below says the clock is lower for the larger dividers (n = 16 needs 5.4 ms for 4112 bits, so at most 0.8 MHz: about the system clock / (4 * n) or a little less); the exact values were not measured on the pins.** The program reads block 0 at the default divider as the reference, then at n = 2, 3, 4, 6, 8, 12, 16 and compares the 512 bytes: **all seven read the same bytes as the
reference** (n = 2: **25 MHz** at the 50 MHz clock of the DE0, see the section "The SD clock, read from `sdckgen.v`", included). It keeps the fastest passing divider plus one step as a margin (`USE 0003`: 12.5 MHz at 50 MHz, the value of this line was 8.3 MHz before the generator was read). A new divider takes effect at the next edge of the SD clock, so the PHY register
reads back the old value for a while after a write (the first test of the bridge saw that). One card, one board, room temperature, one read per divider: not a stress test.

**The volume.** Block 0 is an MBR, the partition starts at LBA 57 (`PART 0000 0039`) and is FAT12 with 32 sectors per cluster, 2 FATs of 3 sectors, 512 root entries; the root directory is at LBA 0x40 (57 + 1 reserved
+ 2 * 3 = 64, 32 sectors). The program prints the entries that are in use with their 8.3 names (long file name entries are skipped), the size in decimal or `<DIR>`, `<VOL>` for the volume label:

```
SD card, FAT12 root
CID 0150 4153 3031 3642 437D 08CA 1600 55DB
RCA CA16  OCR 80FF 8000
CK 0002 0000 .. CK 0010 0000        (the divider and the number of words that differ from the reference)
USE 0003
PART 0000 0039 SPC 0020 FATS 0002 0003 ROOT 0000 0040 0200
DCIM         <DIR>
MISC         <DIR>
PRIVATE1     <DIR>
FSEVEN~1     <DIR>
ECP_SH~1     <DIR>
SYSTEM~1     <DIR>
FILES 0006
```

Six directories and no file in the root (a camera card that was also on a Mac and a Windows PC: `FSEVEN~1` is `.fseventsd`, `SYSTEM~1` is `System Volume Information`). The `ECP_SH~1` and `PRIVATE1` names are the short names
of long names that the program does not decode. 
### Following the FAT chain (subdirectories and files, 2026-12-25)

After the root the program lists every directory it found (one table of 16 names with their first clusters: the directories of the subdirectories are appended, so the tree is walked), cluster after cluster along the
FAT12 chain: cluster n is at `data + (n - 2) * spc` (`data` = root + 32 root sectors), its FAT entry is the 12-bit field at the byte `n + n / 2` of the FAT (the upper 12 bits of the 16-bit word for an odd n),
0xFF8 .. 0xFFF end the chain; two sectors of the FAT are read for each lookup, so an entry that crosses the end of a sector is no problem. For every file the program also follows the chain, counts the clusters
and compares them with what the size needs (`(size + 511) / 512` sectors, in clusters of `spc` sectors): `ok` or `BAD`.

```
DCIM       :0002
.            <DIR>
..           <DIR>
100_PANA     <DIR>
...
ECP_SH~1   :02D2
KEY-6    DAT 946  1 cl ok
KEY-11   DAT 112  1 cl ok
...
100_PANA   :0004
P1000001 JPG 1722774  106 cl ok
P1000002 JPG 2087047  128 cl ok
P1000004 JPG 2064997  127 cl ok
P1000005 JPG 2198924  135 cl ok
P1000006 JPG 1782635  109 cl ok
P1000007 JPG 1781065  109 cl ok
END
```

The photos have chains of 106 to 135 clusters of 16 KB, all consistent with the sizes; the FAT of 3 sectors is crossed many times (the entries of the clusters up to about 900 are at the byte offsets up to 1350). The
file `P1000003` is not there (deleted or never written). Not done: reading the content of a file, long file names, FAT16/FAT32, writing.

**A trap of this assembler** (found on the way): a conditional branch reaches only 127 words and `pdp11-aout-as` does **not** report a branch that is too far, it wraps the offset (a `br` to the end of a routine that had grown
became a jump back into another routine and the program restarted at random). `lib/soc/tst/brcheck.py <linked a.out>` lists the branches that leave their routine or are near the limit (the largest here is 99 words; the three "cross-function" hits in `putdec`/`crlf` are the table `pow10` read as code); keep the routines short.

### Hex dump of small files (2026-12-25)

While it walks the tree `sdls` dumps every file of `DUMPMAX` (2048) bytes or less right after its line, following the chain of clusters (`dumpfile`, `dumpsec`, `put8` in `sdlib.s`): the offset, 16 bytes in hex, the characters.
The photos are bigger and are not dumped. The four small files of this card (run on the DE0, the output ends with the last byte of the file, 946 bytes = `03B1` for `KEY-6.DAT`):

```
FSEVEN~1     36  1 cl ok
0000 38 45 32 45 41 32 32 39 2D 33 38 31 43 2D 34 33  8E2EA229-381C-43
0010 33 33 2D 41 46 32 36 2D 37 44 42 37 44 38 34 30  33-AF26-7DB7D840
0020 33 36 36 42                                      366B
...
INDEXE~1     76  1 cl ok
0000 7B 00 34 00 33 00 39 00 44 00 34 00 43 00 33 00  {.4.3.9.D.4.C.3.
...
0040 42 00 44 00 30 00 33 00 45 00 7D 00              B.D.0.3.E.}.
```

`FSEVEN~1` (the `.fseventsd` of a Mac) holds a UUID, `INDEXE~1` (`IndexerVolumeGuid` of Windows) a GUID in UTF-16: `{439D4C34-AB7F-4CB6-A38D-5CFEEADBD03E}`. The two `KEY-*.DAT` files
(946 and 112 bytes) are binary (ASN.1 data of a camera / the card, starting with `30 82`). The dump ends at the size of the file, and a short last line is padded.
Compared with a host read of the card? No: the readable contents (a UUID and a GUID, text of the right length) and the chain check are the evidence.

### Reading a large file and the speed (`sdget.s`, `tools/sd_fetch.py`, 2026-12-25, run on the DE0)

`sdget.s` (tape `sdget.lda`) finds `/DCIM/100_PANA/P1000001.JPG` by name (`finddir`: the entries of the root or of the clusters of a directory against 11 characters), then
1. reads the first 256 KB of the file at each divider of the table (`speeds`) through the chain of clusters, throws the data away and prints the ticks of the line clock (`SPD <divider> T <ticks>`),
2. sends the whole file on the console: `DATA <size>`, CR LF, the raw bytes, CR LF, `END <sum of the bytes mod 65536> <ticks>`.

`tools/sd_fetch.py OUT.jpg` runs it (the bridge with `--lda lib/soc/tst/sdget.lda` is running): it presses the virtual key SW0 (the line clock), resets the CPU, receives the bytes, compares the sum
and the length and prints the times of the host and of the CPU. The console is paced at `BAUD_RATE` (115200 in the other targets: 11.5 KB/s, 150 s for this file), so there is a target
`vm2_sdram_sd_fast` with the macro `DE0_BAUD_RATE = 400000` (the console shares the 458000 baud link; the link carries about 45 KB/s, the console 40 KB/s).

**The file.** 1,722,774 bytes, 2560 x 1920 pixels, a JPEG of a camera. It was received twice, in two separate runs (once with `sd_fetch.py` and once by hand): the files are identical (`cmp`), the sum of the bytes
is the same on the host and in the program (`9A45`), the file starts with `FFD8`, ends with `FFD9` and shows as a picture without a visible fault. 45.6 s on the host clock, 2279 ticks = 45.58 s on the CPU clock: the clock is right.

**The speed of the card** (256 KB = 512 sectors, 20 ms ticks, the whole path: FIFO, the copy with SWAB by the CPU, FAT lookups for the 16 clusters):

| divider | ticks | time | KB/s | ms per sector | the whole file |
|---|---|---|---|---|---|
| 2 | 15 | 0.30 s | 874 | 0.59 | 2.0 s |
| 3 | 20 | 0.40 s | 655 | 0.78 | 2.6 s |
| 4 | 29 | 0.58 s | 452 | 1.13 | 3.8 s |
| 6 | 48 | 0.96 s | 273 | 1.88 | 6.3 s |
| 8 | 66 | 1.32 s | 199 | 2.58 | 8.7 s |
| 12 | 103 | 2.06 s | 127 | 4.02 | 13.5 s |
| 16 | 139 | 2.78 s | 94 | 5.43 | 18.3 s |

Beyond the divider 4 the time per sector grows by 0.35 .. 0.37 ms for each step of the divider: the card's clock is the limit (4112 bits a sector), at the divider 2 and 3 the copy by the CPU
(about 0.2 .. 0.25 ms a sector, 128 words with 2 accesses of the bridge each) is a good part of the time. The 20 ms tick is coarse (15 ticks = +-7 %).

**The transfer of the file** is limited by the console: 1,722,774 bytes at 40 KB/s are 43.1 s, 45.6 s were measured. The 2.5 s more are the 3365 sector reads that do not overlap with the sending
(0.75 ms a sector at the divider 3); the card (655 KB/s) is 16 times faster than the console.

**The line clock** (`tickt.s`, a test of it): vector 0100 with the key SW0 on (`LED0` shows it), the program has to lower the priority of the CPU (an `RTI` with PSW 0, the loader leaves 7). It is 50 Hz and was counted
without loss while the CPU was busy with the bridge (a 32 bit read of `wb_sdio` in every step of a loop). A word of caution of this assembler (the second one): `/` starts a comment, there is no division in an expression (`$NSEC/0200` is
`$NSEC`), and a 32-bit constant does not fit a 16-bit immediate: the first version of the speed test read one sector instead of 512 and printed `T 0000`.

### Speed with the hardware counter (`wb_timer`, `sdspeed.s`, 2026-12-25, run on the DE0)

`wb_timer` (17777500, 16 bytes; `DE0_TIMER`, the parameter `TIMER` of `wb_soc`) counts the clocks (20 ns at 50 MHz) and the bus cycles of the CPU as two 32 bit counters; reading the low word latches the high word, a write to
`CLK_L` clears both, `KHZ` (010) reads 50000 (C350). `sdspeed.lda` reads the first 256 KB of `/DCIM/100_PANA/P1000001.JPG` at each divider (the bitstream `vm2_sdram_sd_fast` with the timer; 7,858 LEs, setup slack +2.79 ns):

| divider | CLK (hex) | time | KB/s | ms/sector | bus cycles/sector |
|---|---|---|---|---|---|
| 2 | 00EE22D7 | 312.1 ms | 820 | 0.61 | 6402 |
| 3 | 01335517 | 402.8 ms | 636 | 0.79 | 8259 |
| 4 | 01C2A348 | 590.7 ms | 433 | 1.15 | 12106 |
| 6 | 02D6C808 | 952.6 ms | 269 | 1.86 | 19517 |
| 8 | 03F048C1 | 1321.6 ms | 194 | 2.58 | 27072 |
| 12 | 061E28D3 | 2052.8 ms | 125 | 4.01 | 42045 |
| 16 | 084C295A | 2784.2 ms | 92 | 5.44 | 57021 |

The line-clock numbers (15, 20, 29, ... 139 ticks) agree to within a tick. The bus cycles per sector grow with the divider because the CPU polls the controller while the card transfers.

### 4-bit mode (2026-12-26, QA7)

The controller supports it (`sdio_top` `NUMIO = 4`); `wb_sdio` takes the parameter `NUMIO` (default 1) and the port `sd_dat_io[NUMIO-1:0]` (the DE0 socket has only DAT0, so it stays at 1). The card is switched with
ACMD6 (argument 2) and the width field of the PHY register (bits 11:10 = 01): `set4` in `lib/soc/tst/sdlib.s`. Measured on the QA7 (all four lines wired), see [board-qa7.md](board-qa7.md): the same data, the transfer 3.8 times faster, the
access time per block unchanged.

### Multi-block read (2026-12-26, QA7)

`readmulti` in `lib/soc/tst/sdlib.s` (CMD18, then a data-only command for each next block into the other FIFO, CMD12 before the last block is copied out; the PHY register needs the clock-shutdown bit, `shdn`). The data is the same as with
CMD17 and 1.5 to 5.7 times faster on the QA7 card: see [board-qa7.md](board-qa7.md). The testbench of `wb_sdio` does the same sequence against the card model (two blocks on four lines: PASS).


### All seven CPUs on the DE0 (`<cpu>_sdram_sd`, 2026-12-26)

The seven targets `vm1`, `vm2`, `vm3`, `lsi`, `t11`, `f11`, `am4` `_sdram_sd` (SDRAM, boot ROM, `wb_sdio` at 17777400, `wb_timer` at 17777500) were built with Quartus 13.0sp1 (`vm2` earlier, the other six on 2026-12-26)
and each was programmed on the DE0 with `quartus_pgm`, then `sdtest.lda` was run through the boot ROM (`cpu11_mux.py --lda`, the PL2303 adapter, 458000 baud).
The four targets `vm1`, `lsi`, `f11` and `am4` had never been built: they lacked the `sdio` fileset and stopped in synthesis (fixed in `de0.core`).

| CPU | logic elements | smallest slack (setup or hold, all corners listed by `sta.summary`) | `sdtest` |
|---|---|---|---|
| vm1 | 7,741 (50 %) | +0.124 ns | OK, `LAST 55AA` |
| vm2 | 7,858 (51 %) | +0.112 ns (fast-corner hold) | OK (earlier runs) |
| vm3 | 9,627 (62 %) | +0.248 ns | OK, `LAST 55AA` |
| lsi | 7,429 (48 %) | +0.119 ns | OK, `LAST 55AA` |
| t11 | 7,221 (47 %) | +0.126 ns | OK, `LAST 55AA` |
| f11 | 9,616 (62 %) | +0.136 ns | OK, `LAST 55AA` |
| am4 | 7,193 (47 %) | +0.118 ns | OK, `LAST 55AA` |

On every CPU the card initialised on the first attempt, the CID, RCA and OCR are the same (`CID 0150 4153 3031 3642 437D 08CA 1600 55DB`, `RCA CA16`, OCR `80FF8000`), and the 512 bytes of block 0 printed by `sdtest` are
identical on all six (the same checksum of the printed text as the first `vm2` run). What this does **not** show: `sdls`/`sdget`/`sdspeed` were not run on the other CPUs (only the register-level path of `sdtest`), the
CPUs were not compared at other SD clock dividers, and the MMU-on memory (vm3, f11 above 64 KB) is not exercised by the SD programs. `vm3` was programmed from a build whose log lost its final "make exit" line
(the files are complete, its fit and timing summaries exist); the other five finished with exit 0.

## Tang Nano 9K (2026-12-27)

The microSD slot of the Nano 9K (pins in [board-nano9k.md](board-nano9k.md), "microSD slot": CLK 36, CMD 37, DAT3 38, DAT0 39, bank 2, 3.3 V; external 10 kOhm pull-ups on CMD, DAT3 and DAT0, a 0 Ohm series resistor on CLK; DAT1, DAT2 and the card detect are not wired) is
**1-bit SD mode**, the same `wb_sdio` as on the DE0 (`NUMIO = 1`, `LGFIFO = 10`) at 17777400 on the `x_*` port of `wb_soc`. Macro `NANO9K_SDIO` of `nano9k_top.v` (ports `sd_clk sd_cmd sd_dat0 sd_dat3`), pins in `boards/nano9k/syn/nano9k_sd.cst`, fileset `sdio` of `nano9k.core`.
Targets `<cpu>_psram_sd_rom_22_5` (all seven CPUs, RAM in the PSRAM, boot ROM and `.lda` tapes, [below](#boot-rom-and-lda-tapes-on-the-nano-9k-2026-12-27)) and `lsi_psram_sd_rom_49_5`.

**History:** the first runs of 2026-12-27 (the tables of this section up to the interrupt) were made with targets that carried each program as a RAM image in the PSRAM (`<cpu>_psram_sd_<MHz>`, `_sd_speed_`, `_sd_ls_`, `_sd_fspeed_`, `_sd_irq_`; `sdnano.s`, the `.mem` images, `image_sd*` of `wb_soc`). Those targets and files were **removed** when the boot ROM and the tapes
(the same programs, `lib/soc/tst/sd*_nano.lda`) replaced them; the git history has them. Where the text below names such a target, the tape of the same program runs on `<cpu>_psram_sd_rom_<MHz>`.

Differences from the DE0 and the QA7:

- **The program is an `.lda` tape** loaded by the boot ROM (the first targets carried a RAM image that `wb_psram` copied into the PSRAM; see the history above): `build_sd_nano.sh` makes `sdtest_nano.lda`, `sdirq_nano.lda`, `sdrawspeed_nano.lda`, `sdls_nano.lda`, `sdspeed_nano.lda`.
- **The SD clock** is the system clock / (4 x (divider - 2)) for the divider 3 and up, the system clock / 2 below (this line said / (4 x divider): see the section "The SD clock, read from `sdckgen.v`"; the PHY divider of the controller counts system clocks): at 22.5 MHz the divider 0xFC of the DE0 would give 22 kHz, so the tape sets 027 octal (about 240 kHz, `PHYINIT` of `sdtest.s`; the DE0 and QA7 builds of `sdtest.s` keep 0374).
- **SDHC / SDXC**: the card of this board is a 64 GB microSDXC. `sdlib.s` sent ACMD41 without HCS (written for cards of 2 GB or less), which leaves a high capacity card busy for ever; it now sets HCS (bit 30) when CMD8 was answered by the card (the error bit of the CMD8 status is clear: the card answered; a card that does not answer, an SD 1.x card, is initialised as before). On the 9K card the OCR is `C0FF8000` (ready and CCS: high capacity). **The DE0 and QA7 programs and tapes were not rebuilt or re-run with this change** (the committed `.lda` files are the old ones).
- **Gowin**: see "FuseSoC conventions" in `AGENTS.md` (one `.cst`, the `default_nettype` leak of the controller files).

### Results on the Nano 9K (2026-12-27)

The card in the slot is a 64 GB microSDXC (MBR with three partitions, the first is FAT12 at LBA 0x800, see [the FAT12 volume](#the-fat12-volume-of-the-card-2026-12-27); an earlier version of this line said "one exFAT partition from LBA 0x8000", which was wrong for this card and was never checked on the board; CID `FE34 3253 4400 0000 2000 0002 5201 A5E7`, RCA 1, **OCR `C0FF8000`**: ready, CCS = high capacity, block addressed).

**`sdtest` (init, CMD17 of block 0) on all seven CPUs**, targets `<cpu>_psram_sd_22_5` (RAM in the PSRAM, 22.5 MHz, one run each, the card in the slot all the time): vm1, vm2, vm3, lsi, am4, f11 and t11 print the same CID, RCA and OCR and
the same block 0 (the MBR, `LAST 55AA`) and `OK`.

| CPU | logic elements | Fmax in the report | `sdtest` |
|---|---|---|---|
| vm1 | 5,288 | 37.8 MHz | OK |
| vm2 | 5,528 | 30.6 MHz | OK |
| vm3 | 7,215 | 27.0 MHz | OK |
| lsi | 5,171 | 34.3 MHz | OK |
| am4 | 4,462 | 35.1 MHz | OK |
| f11 | 6,804 | 35.3 MHz | OK |
| t11 | 5,132 | 32.3 MHz | OK |

(the logic element counts are the `LUT,ALU,ROM16` lines of the reports of the builds). These numbers are what the program printed, not a comparison of the CPUs.

**Raw read speed** (`sdrawspeed.s`, now the tape `sdrawspeed_nano.lda`; these first figures: image targets `<cpu>_psram_sd_speed_<MHz>`, removed; `wb_timer` counters): the first 512 sectors (256 KB) read one by one with CMD17 into the RAM (the PSRAM) and thrown away, 1-bit SD mode, for each divider of the PHY register (the SD clock is
derived from the system clock by the divider; **dividers 1 and 2 take the same time**, so the fastest clock is that of the divider 2 (the formula was not checked on a scope: the times scale roughly with the divider and the system clock). One run each.

| CPU, clock | divider | time for 256 KB | KB/s | ms per sector | bus cycles per sector |
|---|---|---|---|---|---|
| vm2, 22.5 MHz | 1 / 2 | 0.526 s | 498 | 1.03 | 4,343 |
| | 3 | 0.718 s | 365 | 1.40 | 5,954 |
| | 4 | 1.102 s | 238 | 2.15 | 9,178 |
| | 6 | 1.869 s | 140 | 3.65 | 15,627 |
| | 8 | 2.638 s | 99 | 5.15 | 22,087 |
| lsi, 22.5 MHz | 1 / 2 | 0.681 s | 385 | 1.33 | 3,270 |
| | 3 | 0.873 s | 300 | 1.71 | 4,238 |
| | 4 | 1.258 s | 208 | 2.46 | 6,174 |
| | 6 | 2.027 s | 129 | 3.96 | 10,046 |
| lsi, 49.5 MHz | 1 / 2 | 0.356 s | 736 | 0.70 | 3,789 |
| | 3 | 0.444 s | 591 | 0.87 | 4,755 |
| | 4 | 0.618 s | 424 | 1.21 | 6,687 |
| | 6 | 0.967 s | 271 | 1.89 | 10,553 |
| | 8 | 1.316 s | 199 | 2.57 | 14,424 |

The speed grows with the system clock because the SD clock is derived from it (no DDR, no SERDES): **a faster card clock needs a faster system clock or a different front end** (the card and the slot allow 25 MHz and 4 bits; this slot has only DAT0, 1-bit). At the fastest clock the transfer is
the SD clock plus the copy by the CPU (128 words with 2 bridge accesses each), see the DE0 numbers above; the vm2 is faster than the lsi at the same clock in this test (the lsi needs more bus cycles for the copy loop? **not investigated**). The multi-block read (CMD18) and files from a FAT volume were not run on the 9K.

The first run of `lsi_psram_sd_speed_22_5` and `_49_5` after a bitstream load printed nothing twice (the banner too) and ran on the repeat, the known transient of the first bridge after a load.

### The FAT12 volume of the card (2026-12-27)

The card was partitioned with three entries: 1: type 0E, LBA 2048 (0x800), 28,672 sectors (14 MB), **FAT12** (the BPB says so; this one holds the JPEG); 2: type 0E, LBA 0x7800, 496,624 sectors (242 MB), FAT16; 3: type 0C, LBA 0x81800, about 60 GB, FAT32. `sdfat.s` (FAT12 only) mounts the **first** partition.

**`sdls` (root directory), `<cpu>_psram_sd_ls_<MHz>`** on the vm2 at 22.5 MHz: `PART 0000 0800 SPC 0008 FATS 0002 0010 ROOT 0000 0828 0200` (the partition at LBA 0x800, 8 sectors per cluster, 2 FATs of 16 sectors, 512 root entries), one file: `IMG_20~1 JPG 2579818` (2,579,818 bytes, 630 clusters, the chain is followed to its end: `ok`).
The clock test of `sdls` (block 0 read again at the dividers 2 .. 8) passed all five, so `USE 0003`.

**Read speed of that file, `<cpu>_psram_sd_fspeed_<MHz>`** (`sdspeed.s` with `NANO = 1`: the file in the root, the first 512 sectors = 256 KB read through the chain of clusters and thrown away, `wb_timer`, one run each):

| CPU, clock | divider | time for 256 KB | KB/s | ms per sector | bus cycles per sector |
|---|---|---|---|---|---|
| vm2, 22.5 MHz | 2 | 0.674 s | 389 | 1.32 | 5,505 |
| | 3 | 0.913 s | 287 | 1.78 | 7,514 |
| | 4 | 1.391 s | 188 | 2.72 | 11,531 |
| | 6 | 2.348 s | 112 | 4.59 | 19,572 |
| | 8 | 3.306 s | 79 | 6.46 | 27,617 |
| lsi, 49.5 MHz | 2 | 0.454 s | 577 | 0.89 | 4,809 |
| | 3 | 0.563 s | 465 | 1.10 | 6,014 |
| | 4 | 0.781 s | 336 | 1.53 | 8,425 |
| | 6 | 1.216 s | 216 | 2.37 | 13,244 |
| | 8 | 1.651 s | 159 | 3.22 | 18,062 |

Reading through the file system is 22 to 28 % slower than the raw sectors of the table above (498 and 736 KB/s at the divider 2): one lookup of the FAT per cluster of 8 sectors, and the clusters are not read with CMD18.
Not done on the 9K: the transfer of the whole file to the host (`sdget.s` needs the line clock, which these targets do not have, and `ena_timer` is tied low), the FAT16 and FAT32 volumes, CMD18 reads. The first run of `lsi_psram_sd_fspeed_49_5` printed nothing twice before the third run worked (the known transient after a load).
The programs are `sdls.s` and `sdspeed.s` (`NANO = 1`, tapes `sdls_nano.lda` and `sdspeed_nano.lda`, built by `build_sd_nano.sh`); the file name `IMG_20~1JPG` is in `sdspeed.s` (`namef`).

### The interrupt of the controller (2026-12-27)

`wb_sdio` gives `irq_o`, a pulse of one clock (command done, a block received or sent, an error, the card is not busy any more). `wb_soc` with `XIRQ = 1` (the Nano 9K SD targets) latches it until the CPU takes the vector and feeds it to `wb_vic` as one more source: **vector 0200, priority BR5** (`X_VEC`, `X_PRIO`). `wb_vic` takes the lowest index among the pending requests whatever their priority, so the order in `wb_soc` follows the priority: debug (7), console receiver and transmitter (7), the peripheral (5) last; a masked request of a lower level cannot hide a console request. Without an enable bit (the first version) the PSW of the CPU was the only mask: a request that nobody took stayed pending and was taken at the first drop of the priority, with a vector nobody had set up. The bridge has an enable bit now, see [the CSR](#the-control-and-status-word-of-wb_sdio-csr--1-2026-12-27) below. A reset (DCLO) or the INIT of the CPU clears the request.

The four CPUs with a single request line (vm1, vm2, lsi, am4) see the levels 7 and 5 of `wb_vic` as the same request (`irq_i[7] | irq_i[5]` in `cpu_adapt_*`, the PSW bit 7 masks it); vm3, f11 and t11 have the four levels.

**Test `sdirq.s`** (first run as the RAM image of the removed targets `<cpu>_psram_sd_irq_<MHz>`; now the tape `sdirq_nano.lda`): after the initialisation (polled, PSW 0340) it installs the handler at 0200 and runs three CMD17 reads: *MASK* at the PSW priority 7 (the counter of the handler must stay 0000, then at priority 0 the pending request is taken at once: 0001), *WAIT* (priority 0, the CPU sleeps in `WAIT` until the interrupt ends it) and *POLL* (the library routine `readsec` polls, the handler counts the interrupt as well). Result on the board, one run each, **`OK` on all seven CPUs** (vm1, vm2, vm3, am4, f11, t11 at 22.5 MHz, lsi at 49.5 MHz): `MASK 0000 0001`, `WAIT 0001 0001`, `POLL 0001`. The vm2 ran an earlier build (the SD source was not yet the last source of the VIC); the others ran the final RTL.

Two things that cost time: (1) the PSW is changed with an `RTI` (`psw0`, `psw7` in `sdirq.s`) because the PSW is not addressable on every CPU (the effect of a direct write to 177776 on the vm2 was not isolated); (2) `sdvec` overwrites the vectors 4 .. 0374 with an RTI, including the start vector 024 of vm3, lsi, f11 and am4, and `wb_psram` copies the image only after the power-up, not at a warm reset: a warm reset then starts the CPU at the RTI and nothing is printed (the "first run after a load prints nothing" of the other runs may have the same cause, not checked). `sdirq.s` writes the start vector back after `sdvec`.

**Test `sdint1.s`** (2026-12-27, tape `sdint1_nano.lda`, read only; written after the review of the SIMH model, which had the interrupt level-sensitive): the request is an **edge** latched by `wb_soc`. *ONCE*: IE = 1 and an ISR that never clears INT, two CMD17 at priority 0: exactly **one** interrupt (INT stays set, there is no new rising edge). *SPUR*: with priority 7 a CMD17 latches the request (the ISR has not run: `PRE 0000`), then a CSR write clears INT and IE, then priority 0: the latched request **is still taken** (one entry, `SPUR 0001`): a handler must tolerate an entry with INT clear. Result on the vm1 (Nano 9K, SRAM load) and on the SIMH model: `ONCE 0001 SPUR 0001 PRE 0000`, `OK`. Not run on the other six CPUs: the request path is the same `wb_soc` latch for all of them.

### The control and status word of `wb_sdio` (`CSR = 1`, 2026-12-27)

The question was whether a driver needs a CSR with an interrupt enable (it does not need it to work, but without it a request that arrives before the driver exists is delivered to a vector nobody has set up, and a handler cannot tell its own completion from a stray request). The map below is a **proposal** (the register map of the bridge was not designed before: change it if the driver wants something else).

| What | Value |
|---|---|
| address | **17777474**, register 15 of the 16 of the window (the controller has 0 .. 4, 8, 9, and 5 .. 7 for the DMA (off here); 10 .. 15 read 0 and ignore writes, checked in `sdaxil.v`). The window stays 64 bytes at 17777400, nothing else in the I/O page moves (a window of 128 bytes would overlap the timer 17777500, the reader 17777550 and the console 17777560). The word at 17777476 reads 0 |
| bit 7 `INT` (0200) | an interrupt of the controller happened since the bit was cleared (command done, block done, error, card not busy); **set with IE = 0 too**, so a polling program can use it. Write 1 clears it (a pulse of the controller in the same clock wins) |
| bit 6 `IE` (0100) | interrupt enable, read / write, **0 after the reset and after the INIT** (RESET instruction) of the CPU |
| bit 5 `ERR` (0040) | **read only** (2026-12-27): the level of bit 15 of the controller's CMD word (command, transfer or DMA error latched; the controller then ignores new commands; the bit also shows the eMMC boot error, which does not block commands and is not used here). It is cleared only by a write of 1 to bit 15 of the CMD word, never by the CSR; a CSR write to bit 5 is ignored. One 16-bit read of the CSR tells "done" from "error"; the 32-bit CMD read is needed only on an error. It comes from the new output `o_err` of `sdio_top` (branch `feat/o-err` of the fork `yshestakov/sdspi`: `sdwb` and `sdaxil` assign it from `w_cmd_word[15]`, `sdio` and `sdio_top` pass it on) |
| other bits | read 0, not stored. A write needs the byte select of the low byte (a byte write to 17777475 does nothing) |
| `irq_o` | one clock pulse on the rising edge of (INT and IE): the event that sets INT with IE = 1, or the write that sets IE while INT is 1 (the usual DEC behaviour: IE with the request pending interrupts at once); **and one pulse in the clock after any CSR write that leaves the level high** (`csr_wq`): an event that came between the CSR read of the handler and its clearing write makes no edge, it was stranded before (the f11 stop, [board-qa7.md](board-qa7.md)). `wb_soc` latches it until the CPU takes the vector. `lvl_o` is the level itself (debug, `wb_soc` `XDBG`) |

- The CSR is served inside the bridge, in one cycle: it never reaches the controller and does not touch the latches of the 32-bit sequence (low half, high half). An interrupt handler may read the CSR, even CMD, between the two halves of a FIFO read of the main program only if it leaves the latch alone: **the CSR is safe, a read of any register of the controller is not** (it replaces the latch of the interrupted sequence).
- Write the CSR with `MOV` / `MOVB`, never `BIS` / `BIC`: the read-modify-write writes bit 7 back as 1 and clears an INT that came between the read and the write. Enable: `MOV #100,@#CSR`; handler: `MOV #300,@#CSR` clears INT and keeps IE; disable: `CLR @#CSR` (the request that `wb_soc` already latched is still delivered: the handler must tolerate one more call).
- `wb_soc` has the new output `x_init_o` (INIT of the CPU) for it; it also drops the latched request at the INIT. `CSR` is a parameter of `wb_sdio` (default 0: `irq_o` is the plain pulse and register 15 goes to the controller, as before): the Nano 9K sets it, the DE0 and the QA7 do not use `irq_o` and tie `init_i` low.
- **Tests:** `wb_sdio_tb` (`--target=sim`; INT without IE gives no pulse, a write to the high word or to the high byte changes nothing, IE with INT pending gives exactly one pulse, write 1 clears INT, an event that arrives between the read and the clearing write of the handler (CPINT after INT) gives a second pulse at the write (`strand`), a command with IE gives a pulse at its end, `init_i` clears both, the CSR ERR bit equals bit 15 of the CMD word after each of 43 commands (15 with ERR set, 28 clear; a CSR write cannot clear it), a CSR read or write between the halves of a 32-bit read or write does not disturb them): `PASS`. `sdirq.s` has the tests *GATE* (IE = 0: no interrupt at priority 0, `0000 0080`) and *INIT* (IE set, then `RESET`: the CSR reads 0000) besides MASK, WAIT and POLL; its handler writes `0300` to clear INT.
- **On the board** (2026-12-27, the targets `<cpu>_psram_sd_rom_22_5` rebuilt with the CSR, SRAM loads, one bitstream per CPU): `sdirq` prints `GATE 0000 0080`, `MASK 0000 0001`, `WAIT 0001 0001`, `POLL 0001`, `INIT 0000`, `OK` on **all seven CPUs**; the other four tapes (`sdtest`, `sdls`, `sdrawspeed`, `sdspeed`) pass on all seven as before (the CSR costs nothing: the same tapes, the same results). The builds: 0 failed, Fmax 23.6 (vm3) to 39.2 MHz (vm1) against 22.5. The **vm3 build did not route** with the default options (`PR0004`, 1 unrouted net, 7451 LUTs): the sweep gave place 0 / route 2 (`gw_batch.sh --sweep`, 23.58 MHz), that bitstream ran; `gw_fusesoc.sh` now uses place 0 / route 2 by default for this target. The first run after a load of vm1 printed nothing for `sdtest` once (the known first-run problem of the bridge after a load, not the CSR: the same tape passed on the next load).
- **The ERR bit on the board** (2026-12-27, `sdspi` at `4e5858d` with `o_err`, the targets `<cpu>_psram_sd_rom_22_5` rebuilt from `feat/csr-err`: 0 failed, Fmax 23.6 (vm3, place 0 / route 2) to 41.0 MHz (vm1) against 22.5; SRAM loads): the new `ERR` case of `sdirq` sends CMD13 with the RCA 0 (no card has it: no answer, the controller times out) and prints `ERR 00A0 814D 00A0 0080`: the CSR after the error is 0240 octal (INT + ERR, printed in hex `00A0`), CMD low word `814D` (bit 15 set), the CSR after a write of 0 still 0240 (ERR is read only), the CSR after a good command (its word carries the ERR bit) `0080` (ERR clear, INT from that command). **`OK` on all seven CPUs**, the other lines (GATE, MASK, WAIT, POLL, INIT) as before.

### Errors: from the controller to the RT-11 driver and the program (design, not implemented)

No handler exists yet; this is what the hardware gives and how a handler would pass it on (from the controller documentation and from the DEC handler `RK.MAC` of the RT-11 skill; not tried on a running RT-11).

**What the controller reports** (the CMD register, read after the interrupt; `o_int` also fires on every command error, so the handler always gets control):

| CMD bit | Meaning |
|---|---|
| 15 `ERR` | summary: command error, transfer error, DMA error. While it is set the controller **ignores new commands**: every command word carries the ERR bit, which clears it (the library does so), or the handler writes 1 to it first |
| 14 / 13 / 11 | command busy / DMA busy / memory transfer busy |
| 21 `Ec` | the command failed: the reply did not come or is bad |
| 17:16 | command error code: 00 timeout (no reply), 01 OK, 10 bad CRC, 11 framing error. The R3 reply of ACMD41 has no CRC and always latches code 10: expected, not an error |
| 22 `Et` and 23 | a data transfer failed (22); 23 = 0 timeout (nothing came, or no ACK token), 1 = bad CRC or a negative acknowledgment |
| 20 / 19 / 18 | card busy / card **not** present / card removed (sticky, cleared by writing 1 to it) |

A card that does not answer shows as code 00 with `ERR` set; a removed card as bit 18 (there is no card-detect pin on the 9K: `OPT_CARD_DETECT = 0`, so bits 18 and 19 never change there).

**The path to RT-11** (`BIS #HDERR$,@-(R5)` of `RK.MAC`, the manual of `.READ` / `.WAIT`):
1. The interrupt routine reads CMD. If ERR is clear, it takes the data and completes the request (`.DRFIN`).
2. If ERR is set it clears it (write 1) and retries a few times (the counter `RETRY` of RK): timeouts and CRC errors of the data are often transient, a removed card is not.
3. After the last retry it takes the queue element (`MOV xxCQE,R5`), sets the hard error bit in the channel status word (`BIS #HDERR$,@-(R5)`) and calls `.DRFIN`.
4. The program sees the error at its next `.WAIT`, or at `.READW` / `.WRITW` directly: carry set and **ERRBYT (byte 52) = 1, "hard error on the channel"**. That is all the program gets; the cause (timeout, CRC, removed) does not reach it. Two ways to carry more: (a) the handler logs it in the error logger (`$ELPTR`, as RK does, shown by `ERRLOG`); (b) a `.SPFUN` function that returns the last CMD status word to the program (a handler convention, not a standard one: it has to be designed).
5. "No card" is better caught at `.LOOKUP` or at the first access (the handler checks bit 19 or the answer to CMD0 / CMD8 and fails with the hard error), not in the middle of a transfer.

To improve: (1) the handler itself (`.DRDEF` / `.DRBEG` / `.DRAST` at BR5, vector 0200, CSR 17777474 for IE, the registers at 17777400), (2) a card-detect pin on a board that has one, (3) the `ERR` bit of the CSR is done (bit 5, see the table above; simulation and the `sdirq` tape on all seven CPUs).

### Writing a block: the CMD24 test `sdwr.s` (2026-12-27, all seven CPUs on the Nano 9K)

Until now the SD programs only read; the testbench ran CMD24, the board did not. `lib/soc/tst/sdwr.s` (`build_sdwr.sh LBA [COUNT [WEN [OUTDIR]]]`) writes. **It writes to the card**, only to the sectors that the person who builds the tape names (no default; the build refuses the sectors 0, the MBR, and 1, reserved for the boot record of [rt11_sd.md](rt11_sd.md); at most 8 sectors). The tapes go to a directory outside the repository (they hold the sector numbers of one card). `WEN = 0` (default) is a probe: it reads the range and prints `Z` (all zero) or `D` for each sector. `WEN = 1` refuses to start unless every sector is zero (`WFORCE=1` overrides), saves the range in RAM, writes a pattern that differs per sector (CMD24, the FIFO filled in the order of the read path: the low half of a double word first, `swab` of each word), reads it back (CMD17) and compares, repeats the comparison, checks that the sector before and the sector after the range did not change, writes once more with IE = 1 and waits in `WAIT` for the interrupt, then writes the saved content back and compares. `WTRACE=1` (with `WEN = 1`) builds a variant that writes the first sector once, polled, and prints CMD and CSR as they change.

**Run (vm1, `vm1_psram_sd_rom_22_5` with ERR, SRAM load, 64 GB SDXC card, the sectors 16384 .. 16387 (0x4000 .. 0x4003), which lie **inside partition 1** (FAT12, LBA 0x800 .. 0x7800), in its free area far behind the data of the one file; they were all zero before and were written back as zero; `sdls` after the tests still reads the file: `IMG_20~1 JPG 2579818 630 cl ok`. An earlier version of this line called them "the gap before an exFAT partition": wrong, the card has no exFAT partition):** probe `S0 Z .. S3 Z`; write: `WR 0000 0000` (every sector read back equal, twice), `ADJ 0000` (the neighbours did not change), `IRQ 0001 0118 0401 0040` (one interrupt, with the card busy bit already clear), `IRQV 0000`, `REST 0000`, `OK`. The same tape, same sectors, **`OK` on the other six CPUs as well** (t11, vm3, vm2, lsi, am4, f11) (`WR 0000 0000`, `ADJ 0000`, `IRQ 0001 0118 0401 0040`, `IRQV 0000`, `REST 0000`; the t11 printed nothing on its first load after the bitstream, the known flake, and the tape had not started; the second load ran; polls until the card release: vm1 0xFC, t11 0x6C, vm3 0x25E, vm2 0xF2, lsi 0x98, am4 0xB2, f11 0x92: card timing). All seven at 22.5 MHz (`<cpu>_psram_sd_rom_22_5`); the content of the sectors was zero before and after on every CPU.

**The card busy phase (the trace tape, one write of one sector, polled, INT cleared first; sample number, CMD low, CMD high, CSR, all hex):**

| Sample | CMD low | CMD high | CSR | |
|---|---|---|---|---|
| 0000 | 4D58 | 0400 | 0000 | command running |
| 001D | 0D18 | 0411 | 0000 | command done, memory busy, **card busy (bit 20, 0010 in the high half) set** |
| 04B1 | 0518 | 0411 | 0000 | memory idle, card still busy |
| 04C7 | 0118 | 0411 | 0000 | write flag cleared, card still busy |
| 04E4 | 0118 | 0401 | **0080** | **card released and INT set together** |

(1484 samples; the content was restored, `REST 0000`.) What follows for a driver, and it agrees with the simulation (`wb_sdio_tb` and the `sdwb.v` source: the "block sent" interrupt is suppressed while the card is busy, `card_was_busy && !w_card_busy` raises one):
- The card busy bit is set from the first sample after the command is accepted until the card is released; there is no gap.
- **The "controller idle" bits (command, DMA, memory busy; bits 14, 13, 11) clear before the card is released** (about 50 samples earlier here). A poll must also test bit 20.
- **INT comes once per write, when the card is released**, so an interrupt-driven driver can end the request on it; no second interrupt follows and no extra READY bit is needed (it would only save reading the high half of CMD).
- An earlier reading of the first run ("the interrupt comes before the busy phase") was wrong: the `W1` line is hex, and its INT bit was left over from an earlier command.

### The card after the re-format: exFAT first partition (`sdpart.s`, 2026-12-27, vm1, read only)

The card was re-formatted with an exFAT first partition (the earlier layout, three FAT partitions, is gone: `sdls`, `sdspeed` and the `IMG_20~1.JPG` of the sections above do not work on it any more). `lib/soc/tst/sdpart.s` (tape `sdpart_nano.lda`, `build_sd_nano.sh`) only reads: the MBR, sector 1 and the boot sector of partition 1. Result on vm1 (hex): `MBR sig AA55`; `P1 type 0C, start 0000 0800 (sector 2048), size 0747 A800 sectors (about 62.5 GB)`; partitions 2 .. 4 empty; **`S1 or 0000`: sector 1 is empty**, so the boot record of [rt11_sd.md](rt11_sd.md) fits; the boot sector says `EXFAT   `, signature AA55, FatOffset 0x800, FatLength 0xF00, ClusterHeapOffset 0x1800, ClusterCount 0x74790 (477,072), root directory at cluster 4, 512-byte sectors (shift 9), **128 KB clusters** (shift 8, 256 sectors), one FAT.

**The partition type was 0C, not 07** (`parted` has no exFAT type; it wrote the one of FAT32): `rt11sd_map.py` and `SD_SCAN` decide by the exFAT boot sector, not by the type byte. The owner changed it with `sfdisk --part-type` and `sdpart` confirmed **`P1 0007`**, sector 1 still empty, the exFAT boot sector unchanged. The owner put four volume files `disk1.dsk` .. `disk4.dsk`, 32 MiB each, in the root: that is exactly 65536 blocks, which the design clamps to 65535 with a warning (rt11_sd.md, section 3). Not yet scanned: the card is in the board, and the board has no exFAT reader; run `tools/rt11sd_map.py scan` or `make-ini` on the host (read only).

**Checked again (2026-12-27, `sdpart_nano.lda`, vm1, read only):** the same fields as above (P1 type 07 at sector 2048, sector 1 free, exFAT with 128 KB clusters). The tape does not read the root directory, so the volume files and `SDSCAN` are not yet checked on the real card.

### Boot ROM and `.lda` tapes on the Nano 9K (2026-12-27)

The first SD targets of the 9K carried the program as a RAM image (`<cpu>_psram_sd_<MHz>`, `sdnano.s`; removed): every change of a program is a new bitstream (4 to 8 minutes), and a warm reset does not copy the image again (see the start vector of `sdirq.s` above). The targets **`<cpu>_psram_sd_rom_22_5`** (all seven CPUs) use what the QA7 and the DE0 have: the boot ROM (`wb_bootrom`, the absolute loader at 0173000, [bootrom.md](bootrom.md)) and the paper tape reader on channel 1 with the read-ahead FIFO of 32 bytes (`NANO9K_BOOT_ROM = 1`, `NANO9K_READER_FIFO_AW = 5`). The PSRAM starts empty (`IMG_WORDS 0`), the CPU starts from the ROM, the loader reads an `.lda` tape that the bridge serves, and the tape starts the program; every reset loads the tape again. The SD slot (`wb_sdio`, with its interrupt) and `wb_timer` are in these targets as before.

```sh
.venv/bin/python tools/cpu11_mux.py run /dev/ttyUSB1 --baud 921600 --channels 4 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid --lda lib/soc/tst/sdtest_nano.lda
kill -USR1 $(cat /tmp/cpu11.pid)      # warm reset: the loader loads the tape again and starts it
# another program: stop the bridge and start it again with another --lda FILE, then the warm reset; no new bitstream
```

The tapes are made by `lib/soc/tst/build_sd_nano.sh` (same sources as the DE0 tapes with `PHYINIT = 027` for the slow SD start-up clock and `NANO = 1`; start 01000): `sdtest_nano.lda` (2051 bytes), `sdirq_nano.lda` (2359), `sdrawspeed_nano.lda` (2222), `sdls_nano.lda` (4206), `sdspeed_nano.lda` (3509, needs the file `IMG_20~1JPG` of the card). `sdboot_nano.lda` (2258) boots RT-11 from the card ([rt11_sd.md](rt11_sd.md) section 8; reads only; run in SIMH and on the f11 board: boots RT-11FB from the card).

**Results on the board (2026-12-27, 22.5 MHz, one run each):**

| Check | Result |
|---|---|
| builds, all seven `<cpu>_psram_sd_rom_22_5` | 0 failed; Fmax above 22.5 MHz (vm1 39.3, vm2 31.4, vm3 27.0, lsi 33.4, am4 35.7, f11 37.3, t11 31.1 MHz) |
| `sdtest_nano.lda` on all seven CPUs | `OK`: the card, block 0 with `55AA` at the end, **at the first try on every CPU** (the image targets sometimes printed nothing after a load) |
| **all five tapes on all seven CPUs** (35 runs, one bitstream per CPU, only the tape changed) | **35 of 35 pass**: `sdtest` OK (block 0, `55AA`); `sdirq` OK (`MASK 0000 0001`, `WAIT 0001 0001`, `POLL 0001`); `sdls` OK (`PART 0000 0800 ...`, `IMG_20~1 JPG 2579818 630 cl ok`, `FILES 0001`, the clock test passes all dividers, `USE 0003`); `sdrawspeed` and `sdspeed` print the five or six dividers and `END` |
| raw read speed, `sdrawspeed_nano.lda`, vm2 | divider 2: 11,831,237 clocks for 256 KB = 0.526 s = **499 KB/s**, the same as the image target (498 KB/s): the loader costs nothing at run time. Dividers 3, 4, 6, 8: `CLK` 0x00F667C5, 0x017A2809, 0x0281B909, 0x0389AF81 |
| **lsi at 49.5 MHz**, `lsi_psram_sd_rom_49_5` (build: 0 failed, Fmax 35.9 MHz in the report, it runs above it as the earlier lsi 49.5 builds) | all five tapes pass; raw read, dividers 2 / 3 / 4 / 6 / 8: **736** / 591 / 424 / 271 / 199 KB/s; file read: **577** / 465 / 336 / 216 / 159 KB/s (the same figures as with the RAM images, 22 % below raw) |
| **10 warm resets in a row per CPU**, `sdtest_nano.lda`, 25 s apart, one bitstream per CPU (2026-12-27) | **70 of 70**: after every reset the loader loaded the tape again and `sdtest` printed `OK`, on all seven CPUs including the t11 (the console showed exactly one `OK` per reset); power resets (`ESC FD`) were not tried |
| BSRAM of the vm2 build | **46 %** (73 % with the 1024 .. 2048 word image in the bitstream): the blocks of the image ROM are free |


**Read speed from the tapes, all seven CPUs, 22.5 MHz** (`sdrawspeed_nano.lda`: 256 KB of raw sectors; `sdspeed_nano.lda`: 256 KB of the file `IMG_20~1.JPG` through the FAT12 chain; KB/s of 1000 bytes, counted with `wb_timer`; one run each, the SD clock divider 2 is the fastest, 8 the slowest of the table):

| CPU | raw, divider 2 | raw, 4 | raw, 8 | file, divider 2 | file, 4 | file, 8 | file / raw at 2 |
|---|---|---|---|---|---|---|---|
| vm1 | 359 | 201 | 92 | 281 | 159 | 74 | 78 % |
| vm2 | 499 | 238 | 99 | 389 | 188 | 79 | 78 % |
| vm3 | 455 | 228 | 98 | 356 | 180 | 78 | 78 % |
| lsi | 385 | 208 | 94 | 300 | 165 | 75 | 78 % |
| am4 | 411 | 216 | 95 | 322 | 171 | 76 | 78 % |
| f11 | 371 | 204 | 93 | 290 | 162 | 74 | 78 % |
| t11 | 305 | 183 | 88 | 238 | 144 | 70 | 78 % |

The vm2 and lsi figures are the same as with the RAM images (498 / 385 raw, 389 / 300 file), so the loader costs nothing at run time. The CPUs differ (t11 305, vm2 499 KB/s raw at the divider 2), most likely because the CPU copies every sector out of the FIFO (two 16-bit reads and two stores per 32-bit word) and the speed of that loop depends on the CPU; this was not analysed. At the divider 8 the card is the limit and all are within 88 to 99 KB/s. The divider 1 gives the same time as 2 (the clock is derived from the system clock; see above).

**Where the time goes, and `BSWAP` (2026-12-28, f11, 22.5 MHz, tape `sdtiming_nano.lda`: 512 sectors, CMD17, polled, the wait for the card and the drain of the FIFO counted separately with `wb_timer`).**
The register file of `wb_sdio` has a parameter `BSWAP` (default 0; `nano9k_top.v` sets 1): registers **10 and 11 (base + 050 and + 054) are FIFOA and FIFOB with the four bytes of the 32 bit word reversed**
(read and write; byte selects too). The low half read is the first word of the block, the high half the second, in memory order, so the CPU needs no `SWAB` and no reversed store:
`MOV (R0),(R3)+ / MOV (R1),(R3)+` with R0 = 177450 and R1 = 177452. There is no state bit: the byte order is chosen by the address of each access, so the old tapes keep working (the registers 10 .. 14 read 0 without `BSWAP`).
`wb_sdio_tb` tests the reads, the writes, the byte selects and the CSR between the halves; three deliberate breaks of the logic are caught. Cost on the f11 target: +93 LUT (7308 against 7215), Fmax 34.7 MHz at the 22.5 MHz clock.

| divider | FIFO path | card + command | drain | total per sector | speed |
|---|---|---|---|---|---|
| 3 | `FIFOA`, `SWAB` loop | 0.943 ms | 0.805 ms | 1.748 ms | 293 KB/s |
| 2 | `FIFOA`, `SWAB` loop | 0.568 ms | 0.805 ms | 1.373 ms | 373 KB/s |
| 2 | `FIFOAS`, 2 words per pass | 0.569 ms | 0.418 ms | 0.987 ms | 519 KB/s |
| 3 | `FIFOAS`, 2 words per pass | 0.941 ms | 0.418 ms | 1.359 ms | 377 KB/s |

The same sector read both ways is identical on the board (`CHK 0000`). At divider 2 the drain of the FIFO was 59 % of the time. A third mode of the tape reads `FIFOAS` with `TST` and stores nothing: 6990 clocks of the 9476 of the drain (74 %) are the reads, the loop and the CPU's bus cycles (the bridge itself needs 7 clocks per 32 bit read in `wb_sdio_tb`, about 900 clocks of the 6990), 2486 clocks (26 %) are the stores into the PSRAM. The divider 4 and above are card-limited. See [dma-plan.md](dma-plan.md) for the next steps.
`SD.SYS` uses divider 2 and `FIFOAS` (`SDDV1`, `SDSWP` in `rt11/SD.MAC`): it needs a bitstream with `BSWAP = 1` (the SIMH model has register 10 too). The boot tape `sdboot.s` stays on `FIFOA` and works with either.
The `SD.SYS` speed on the board was not measured yet.

Not measured: the time from the reset to the first output (the 10,647 byte tape of the QA7 took 0.65 s with the read-ahead FIFO, [bootrom.md](bootrom.md); these tapes are 2 to 4 KB), repeated resets (10 loads in a row as `board_boot_test.py` does on the QA7).

**To improve next:**
1. Power resets (`kill -USR2`, `ESC FD`) and longer series of resets (the t11 restart problem of [bootloader.md](bootloader.md) did not show up in 10 warm resets).
2. Make the boot ROM the normal way for the other PSRAM targets of the 9K as well (the 31.5 .. 49.5 MHz targets, the benchmarks, the link tests): their images (`image_<cpu>`, PI) can be tapes too (`mem2lda.py`). The RAM image variants of the SD programs are removed already.
3. A script like `tools/board_boot_test.py` for the 9K that loads the bitstream, starts the bridge with a tape and checks the console (the run scripts used here are scratch files).
4. With a reader and the loader the 9K can hold bigger programs than the 1024 .. 2048 words of an image, and `sdget` (whole file to the host, `sd_fetch.py`) can use the link instead of the line clock (`ena_timer` is tied low on the 9K); the JPEG transfer with a checksum is still open.
5. CMD18 multi-block reads, FAT16 and FAT32 (the card has both volumes), the SD clock formula on a scope.
6. A test with the console interrupts enabled at the same time as the SD interrupt (the priority order of `wb_vic`, [above](#the-interrupt-of-the-controller-2026-12-27)).
7. About 54 % of the BSRAM blocks are free in the vm2 build now: room for the text console of [vt220-plan.md](vt220-plan.md).

### CMD18 streams in `SD.SYS` and the tape `sdstream` (2026-12-28)

A read of more than one sector (RT-11 file copies ask for 16 or more blocks at once) is one CMD18 in `SD.SYS` (`SDMGO`, `SDMEV`, `SDMCP`): the PHY register gets the clock shutdown bit (`SHDN`, 0100000) so that the clock stops between the blocks; CMD18 puts block 0 into FIFO A; **each arriving block gives one interrupt** (INT, case C of `sdwb.v`: a block has been received); the handler (at fork level) sends the command for the next block (`MEMB`, plus bit 12 = `010000` for FIFO B, no CMD bit) *before* it copies the arrived block out of `FIFOAS` (register 10) or `FIFOBS` (register 11, new in the model and in the register map of `wb_sdio`: FIFO B in the byte order of the PDP-11); the last block is followed by CMD12 (R1b), sent before the copy, and the interrupt of CMD12 ends the request. The handler state `SDMUL`: 1 streaming, 2 CMD12 sent after the last block, 3 CMD12 sent after an error. **An error in the stream** (ERR or the transfer error bit at a block event) sends CMD12, waits for it, and reads the sector again with CMD17 and the usual three retries; the rest of the request is read sector by sector (`SDNOMU`). A request of one sector or less is CMD17 as before. Needs `BSWAP` and `SDSWP = 1`.

**Tape `lib/soc/tst/sdstream.s`** (`sdstream_nano.lda`, reads only): the same event sequence polled through the CSR (INT, IE = 0), for streams of 16, 4 and 2 sectors, 512 sectors each; then the first 16 sectors by one CMD18 and by 16 CMD17 are compared. **Result on the f11 board, 22.5 MHz, divider 2, `BSWAP` bitstream:**

| sectors per CMD18 | clocks per sector | ms | KB/s | INT events per stream |
|---|---|---|---|---|
| 16 | 11927 | 0.530 | 966 | 17 (16 blocks + CMD12) |
| 4 | 13581 | 0.604 | 848 | 5 |
| 2 | 16668 | 0.741 | 691 | 3 |
| (1: CMD17 + `FIFOAS`, from the table above) | 22200 | 0.987 | 519 | |

`CHK 0000`: the 16 sectors of the stream equal the 16 single reads, so `FIFOBS`, the pointer handling and the alternation work on the real controller. One INT per block and one for CMD12, as the RTL says. The card side of a streamed block is about 0.5 ms (the command and the access time of 0.07 ms are paid once per stream), so the copy of 0.42 ms is hidden behind it. The handler adds an interrupt and a fork per block: its speed is **not measured on the board yet** (needs the volume with the new `SD.SYS` on the card).

**`SD.SYS` itself on the board** (2026-12-28, f11, BSWAP bitstream): boot, `SDSCAN`, `COPY` + `DIFFERENCES/BINARY` of three files (60, 132 and 6 blocks) without differences, and `COPY *.* NL:` of about 4100 blocks in 4.6 s (about 458 KB/s end to end, 6.5 s with the CMD17 handler); see docs/rt11_sd.md, section 8.4.

**SIMH** (the model has FIFO B, CMD18, CMD12 and the data-only commands; `SDIO_STATS=1` prints the counters at exit): `sd_test.sh sdt` and `fs`, `boot_test.sh` and `scan_cases.py` pass; `sdt` ran 7 CMD18 (63 blocks after the first) and `fs` 10 CMD18; the model drops a streamed block when the PHY register has no `SHDN` (the data are lost on the real controller). With injected faults (`failn` / `failskip` / `badcrc` hit the blocks of a stream too) the handler recovers by single sectors; the failing runs of `sd_test.sh -n 2 -s 20`, `-n 6 -s 25` and `-n 4 -s 60` (the write retry is 1) give the same SDT output with the single-sector handler and with the stream handler (the status lines are identical). The SDT cases `PR300` / `PR257` read 300 and 257 words (a partial last block) and check the rest of the buffer; a handler that copies a whole block there is caught (324 / 377 words overwritten).


## The SD clock, read from `sdckgen.v`, and the SD clock domain (2026-12-29)

**The formula.** The clock generator of the ZipCPU controller (`deps/sdspi/rtl/sdio/sdckgen.v`, `OPT_DDR = OPT_SERDES = 0`) counts a 2-bit phase with a prescaler: the prescaler reloads `divider - 3` and gives a strobe every `divider - 2` clocks
(every clock for the divider 3), four strobes make one period of the SD clock. So, with the PHY divider `n` (the low byte of register 4) and the system clock `f`:

| divider `n` | SD clock | at 50 MHz | at 100 MHz |
|-------------|----------|-----------|------------|
| 0, 1, 2 (the controller takes 2) | `f / 2` | 25 MHz | **50 MHz** |
| 3 | `f / 4` | 12.5 MHz | 25 MHz |
| 4 | `f / 8` | 6.25 MHz | 12.5 MHz |
| `n >= 3` | `f / (4 (n - 2))` | | |
| 0xFC (the power-up value) | `f / 1000` | 50 kHz | 100 kHz |

`wb_sdio_cap_tb` counts the clocks between the edges of `sd_clk_o` for several dividers and clocks and checks this table. Earlier texts of this repository used `f / (4 n)`, `f / 4` as the maximum and 12.5 MHz for the divider 2 at 50 MHz; those were guesses
that the throughput figures did not contradict at large dividers; **the figures of the QA7 below show the real clock**: at 100 MHz the copy of 4500 blocks takes 0.6 s (about 4 MB/s), more than a 1-bit bus carries at 25 MHz.

**What the spec allows.** An SD card in the default speed mode (every card after the identification; the host never sends CMD6) may be clocked at up to **25 MHz**; 50 MHz needs the high speed mode (CMD6 function 1). `SD.SYS` and the test tapes use the divider 2.
So the 50 MHz targets (the DE0, the QA7 vm3, lsi and am4 at 50 MHz) run the card at exactly 25 MHz, with no margin, and an SoC clock above 50 MHz runs it **above** the limit with the divider 2. Reads of the new 64 GB card still worked at 50 MHz; **writes failed** (the QA7 vm1, vm2 and f11
at 100 MHz: `?PIP-F-Output error`, and `?LD-W-Unable to update disk copy of LD handler` at the start of RT-11). The writes need the CRC status token and the busy line to be sampled right.

**The limit in `wb_sdio`.** Parameters `CLK_HZ` (the frequency of the controller clock; 0 = unknown, no limit) and `SD_MAX_HZ` (25 MHz): a write to the low byte of the PHY register below `DIV_MIN` is raised to it, for the bridge, the copy engine and `wb_sdsrv`.
`DIV_MIN = 2 + ceil(CLK_HZ / (4 SD_MAX_HZ))` when `CLK_HZ / 2 > SD_MAX_HZ`, else 0: 3 at 100 MHz (25 MHz), 4 at 125 MHz (15.6 MHz), 6 at 400 MHz. The first version of this limit (n = ceil(f / (4 SD_MAX))) was wrong by two and was caught by reading the generator.
`wb_sdio_cap_tb` (`--target=sim_cap`: 4 clocks, 28 register reads, the period of `sd_clk_o` counted, mutation: the limit off is caught).

**The SD clock domain (`ASYNC = 1`).** With the parameter `ASYNC` the controller (`sdio_top`, the SD pins, the FIFO RAM) runs in `sdclk_i`, a clock unrelated to the bus clock; `wb_sdio_cdc` (`lib/wb_sdio/rtl/wb_sdio_cdc.v`) crosses at the port of `sdio_top`,
after the multiplexer of the three users (the CPU bridge, the copy engine, the second master `wb_sdsrv`), so none of them changes:
- one access at a time: the system side takes a request (address, data, select, `we`) into registers and flips a request toggle, the controller side sees the toggle through two flip-flops, makes its own `cyc` / `stb`, holds the read data in a register and flips an acknowledge toggle;
  the system side stalls (`a_stall`) from the accepted cycle to the acknowledge, which is what a pipelined master expects (`m_*` of `wb_sdsrv`, the engine); the cost is a few clocks of the slower clock each way (the testbench allows 80 bus clocks for a CPU access that waits for an engine access instead of 16);
- the pulse `o_int` crosses as a toggle with one more stage than the level `o_err`, so a read of the CSR that follows the interrupt sees ERR;
- the reset of the controller clock is `wb_rst_i`, asserted at once and released synchronously; `wb_rst_i` has to last at least 4 clocks of the slower clock;
- `ASYNC = 0` is the old design (the testbenches give the same figures: 11117, 189064 and 4677 accesses and frames).

`CLK_HZ` is then the frequency of `sdclk_i` (the limit is about the SD clock): with 50 MHz the divider 2 gives 25 MHz whatever the CPU clock is. **Tested in simulation** with the clock of the controller slower (26 ns period) and faster (14 ns) than the 50 MHz bus clock and not a multiple of it:
`wb_sdio_tb` (12143 and 9343 accesses, 0 errors), `wb_sdcopy_tb` (208871 and 141583, 0 errors) and `wb_sdsrv_tb` (4642 and 2996 frames, 0 errors): `--target=sim_async_s|f`, `sim_copy_async_s|f` of `wb_sdio` and `sim_async_s|f` of `wb_sdsrv`.
Two limits of the first runs were testbench artefacts and are now relaxed: the card model clears its power-up busy flag after a fixed *time* (240 us), so a faster controller needs more ACMD41 tries (400 now); and the 16 clock bound for a CPU access during a copy.
**On the QA7** the clock of the controller is the second output of the MMCM `uipll` (`qa7_ui_pll`, `SD_DIV = 16`: 50 MHz, any SoC clock), macro `QA7_SDASYNC`, constraints `syn/qa7_sd_async.xdc` (`set_max_delay -datapath_only` 8 ns both ways: the two clocks come from one MMCM, so without it
Vivado would time the crossing against the 800 MHz VCO edges).

**What the SD clock domain is worth (the limit at 25 MHz against `ASYNC = 1` with a 50 MHz controller clock, divider 2 = 25 MHz, for each SoC clock):**

| SoC clock | SD clock with the divider limit | with `ASYNC = 1` (50 MHz clock) |
|-----------|---------------------------------|---------------------------------|
| 50 MHz | 25 MHz (divider 2, no limit needed) | 25 MHz |
| 100 MHz | 25 MHz (divider 3) | 25 MHz |
| 85 MHz | 21.3 MHz (divider 3: f / 4) | 25 MHz |
| 90 MHz | 22.5 MHz (divider 3) | 25 MHz |
| 115 MHz | 14.4 MHz (divider 4: f / 8) | 25 MHz |
| 125 MHz | 15.6 MHz (divider 4) | 25 MHz |

So at the two clocks that the DDR3 targets use today (50 and 100 MHz) the domain gains nothing over the limit; it pays at the clocks that are the goal of the work on the DDR3 clock (the best clock of each CPU, [board-qa7.md](board-qa7.md)): the SD clock stays at 25 MHz whatever the CPU clock is,
and a CPU clock change does not move the card timing. The price is a few clocks of latency for each access of the controller.
The simulations are the evidence for the crossing (the controller clock slower, faster and at half the bus clock, not a multiple of it). **On the board the two clocks come from one MMCM (1:1, in phase) in the first test** (`vm3_ddr3_sd_rom_cp_as`, 6 of 6): it shows that the protocol works on the hardware, not that the crossing is robust against any phase.

**The clock of the card identification.** The specification asks for 400 kHz at most until the card is initialised. The SD clock is f / (4 (n - 2)) for a divider n >= 3, so no single divider gives exactly 400 kHz at every clock. `SD.SYS` started with `DIV0 = 27` (octal, 23: f / 84, 595 kHz at 50 MHz and 1.19 MHz at 100 MHz, over the limit at both); it now starts with **`DIV0 = 101` (octal, 65: f / 252)**: 397 kHz at 100 MHz, the fastest clock that `wb_sdio` runs at (the sync targets of the vm1, vm2 and f11), 198 kHz at 50 MHz (the ASYNC domain) and 89 kHz at 22.5 MHz (Nano 9K). The slow end only makes the start-up longer: the command timeout of the handler counts CPU loops, not card clocks, and was checked to be long enough. The test tapes use 0374 (f / 1000: 100 kHz at 100 MHz, 50 kHz at 50 MHz), so the boot tape and the boot ROM path (`wb_bootrom` holds only the paper tape loader and does not touch the card) were already under the limit; only the handler was over it. Run on the board (2026-12-31, f11 at 100 MHz without ASYNC, `f11_ddr3_sd_rom_cp`, the card at 25 MHz after the start-up): 6 of 6 resets with the whole suite, 15349 free blocks. ASYNC target (the SD controller in its own 50 MHz clock, start-up at 198 kHz): `vm3_ddr3_sd_rom_cp_cc85x` at 85 MHz with the new `SD.SYS`, 6 of 6 resets with the whole suite, 15349 free blocks, 4 `DIFFERENCES/BINARY` without differences each, longest DDR3 access 56 clocks = 659 ns, 0 slow. **Not run:** the Nano 9K (89 kHz); the SIMH model ignores the divider, so the clock itself is the arithmetic above, not a measurement.
