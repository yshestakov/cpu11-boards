# SD card with the ZipCPU SDIO controller

The microSD slot of the DE0, the Tang Nano 9K and the QA7 is driven by the ZipCPU `sdspi` SDIO controller behind the Wishbone bridge `lib/wb_sdio`, which gives the PDP-11 a register window, an interrupt, a control and status word, a copy engine and an own clock domain.
The register test tapes (`lib/soc/tst/sd*.s`) and the RT-11 handler `SD.SYS` ([rt11_sd.md](rt11_sd.md)) run on it; this page is the controller, its clock, the tests and the measured results.

## 1. Where it runs

| Board | Slot | Card | Targets | Results |
|-------|------|------|---------|---------|
| DE0 (Cyclone III) | 1-bit SD mode (`SD_DAT0` only, no card detect), 3.3 V, `de0_sd_pins.tcl` | 16 MB SDSC (byte addressed) first, then a 64 GB SDXC | `<cpu>_sdram_sd` (register tapes), `<cpu>_sdram_sd_rom_cp` (RT-11) | [board-de0.md](board-de0.md) |
| Tang Nano 9K (GW1NR-9C) | 1-bit, CLK 36, CMD 37, DAT3 38, DAT0 39, external pull-ups on CMD, DAT3, DAT0 | 64 GB SDXC | `<cpu>_psram_sd_rom_22_5` of all seven CPUs, `lsi_psram_sd_rom_49_5` | [board-nano9k.md](board-nano9k.md) |
| QA7 (Artix-7) | 4-bit SD (`NUMIO = 4`) | 2 GB SDSC | `<cpu>_ddr3_sd*`, `<cpu>_ddr3_sd_rom_cp` | [board-qa7.md](board-qa7.md) |

```mermaid
flowchart LR
  CPU["CPU adapter"] --> ARB["wb_arb<br/>(DMA = 1)"]
  ARB --> IC["wb_intercon"]
  IC --> BR["wb_sdio bridge<br/>registers, BSWAP, CSR,<br/>copy engine, cdc"]
  BR -- "copy engine: second master" --> ARB
  HOST["wb_sdsrv<br/>(host, channel 2)"] --> BR
  BR --> CT["sdio_top<br/>(ZipCPU sdspi)<br/>FIFOA / FIFOB"]
  CT --> CARD["microSD"]
  BR -- "irq_o: vector 0200, BR5" --> VIC["wb_vic"]
```

## 2. The controller and the bridge

`ZipCPU/sdspi` (the SD / SDIO / eMMC controller is `rtl/sdio/`; the repository name only says SPI; licence **GPL-3.0**, kept as a separate library `deps/sdspi`, core `yshestakov:ip:sdio`):

| File | Role |
|------|------|
| `sdio/sdio.v`, `sdwb.v` | the host controller and its Wishbone slave: 32-bit data, 16 registers, FIFO RAM of `2**LGFIFO` bytes (`LGFIFO = 10`) |
| `sdio/sdfrontend.v` | the pin side; with `OPT_SERDES = OPT_DDR = 0` the SD clock is the system clock / 2 at most |
| `sdio/sdio_top.v` | the wrapper to instantiate; `o_int`, `o_err` |
| `bench/verilog/mdl_sdio.v` | the card model of the test benches |

Settings: `NUMIO` 1 (4 on the QA7), `OPT_EMMC = OPT_SERDES = OPT_DDR = OPT_DMA = OPT_1P8V = OPT_CARD_DETECT = 0`. `lib/wb_sdio` is the bridge between the 16-bit `wb_soc` bus and the 32-bit controller: every 32-bit register takes two words (low half at +0, high half at +2; a write of the high half starts the 32-bit write, a read of the low half starts the read and latches the high half).
The window is 64 bytes at **17777400** on the `x_*` port of `wb_soc`:

| Registers | Content |
|-----------|---------|
| 0 .. 4, 8, 9 (+000 .. +022, +040, +044) | the controller: command, argument, PHY (clock divider in the low byte, bus width, shutdown bit `SHDN`), FIFO A and B |
| 10, 11 (+050, +054) | `FIFOAS` / `FIFOBS` (`BSWAP = 1`): FIFO A / B with the four bytes of the word reversed, so a read in memory order needs no `SWAB` |
| 12 .. 14 (+060 .. +070) | the copy engine (`COPY = 1`, [wb-sdcopy.md](wb-sdcopy.md)) |
| 15 (+074) | the CSR (`CSR = 1`): INT, IE, ERR, CPINT |

**The CSR** (17777474, served inside the bridge in one cycle: it never touches the latch of the 32-bit sequences, so an interrupt handler may read it between the halves of a FIFO read; a read of any other register would replace the latch):

| Bit | Name | Meaning |
|-----|------|---------|
| 7 | `INT` | an interrupt of the controller happened (command done, block done, error, card not busy); set with IE = 0 too, so a polling program can use it; write 1 clears |
| 6 | `IE` | interrupt enable; 0 after the reset and after the INIT (`RESET` instruction) of the CPU |
| 5 | `ERR` | read only: bit 15 of the controller's CMD word (command or transfer error; the controller then ignores new commands until a write of 1 to bit 15 of CMD) |
| 4 | `CPINT` | the copy engine finished (DONE or ERR); IE enables it |

**The interrupt.** `irq_o` is one clock pulse on the rising edge of `(INT | CPINT) & IE`, and one more pulse in the clock after any CSR write that leaves the level high (`csr_wq`): an event that arrives between the CSR read of the handler and its clearing write makes no edge and used to be stranded
(this stranded event was the cause of the QA7 f11 `SD.SYS` hang, fixed on 2026-12-30, test `strand` in `wb_sdio_tb`). `wb_soc` (`XIRQ = 1`) latches the pulse until the CPU takes **vector 0200, BR5** (`wb_vic` index order decides between simultaneous sources); the four CPUs with one request line see the levels 7 and 5 as the same line.
Write the CSR with `MOV` / `MOVB`, never `BIS` / `BIC` (the read-modify-write writes INT back as 1): enable `MOV #100,@#CSR`, in the handler `MOV #300,@#CSR` (clears INT, keeps IE), disable `CLR @#CSR` (a request that `wb_soc` already latched is still delivered once).

**Tests of the bridge:** `wb_sdio_tb` (`--target=sim`: the register path, the CSR, `ERR` after 43 commands, `strand`, byte selects, `BSWAP`, multi-block, 4-bit; three breaks of the logic caught), `wb_sdio_cap_tb` (`--target=sim_cap`: the SD clock counted, the limit), `wb_sdcopy_tb`, the async variants (section 3), `wb_sdsrv_tb`.

## 3. The SD clock

**The formula** (`sdckgen.v`, `OPT_DDR = OPT_SERDES = 0`, verified by `wb_sdio_cap_tb`, which counts the edges of `sd_clk_o`): with the PHY divider `n` (low byte of register 4) and the system clock `f`:

| Divider `n` | SD clock | at 50 MHz | at 100 MHz |
|-------------|----------|-----------|------------|
| 0, 1, 2 (the controller takes 2) | `f / 2` | 25 MHz | **50 MHz** |
| 3 | `f / 4` | 12.5 MHz | 25 MHz |
| `n >= 3` | `f / (4 (n - 2))` | | |
| 0xFC (power-up value) | `f / 1000` | 50 kHz | 100 kHz |

**The sample shift** (PHY register bits 20:16; without SERDES bits 4:3 count, 0 .. 3 clocks of the controller clock) is the sample point of what the card sends back, including the CRC status of a write. The controller resets it to 3, but a program that writes the PHY register with 0 there (`SD.SYS`, `sdsrv.py`) sets it to 0, which is enough on the QA7 and the Nano 9K and is **too early on the DE0 at 25 MHz** (every block whose CRC ends with a 0 bit fails). `wb_sdio` `SAMPLE_SHIFT` forces the field on every PHY write ([board-de0.md](board-de0.md), "The card at 25 MHz").

**Limits.** A card in the default speed mode (the host never sends CMD6) may be clocked at 25 MHz at most. `wb_sdio` has `CLK_HZ` (frequency of the controller clock; 0 = unknown, no limit) and `SD_MAX_HZ`: a write to the low byte of the PHY register below `DIV_MIN = 2 + ceil(CLK_HZ / (4 SD_MAX_HZ))` (when `CLK_HZ / 2 > SD_MAX_HZ`) is raised to it, for the bridge, the copy engine and `wb_sdsrv`.
`SD.SYS` and the tapes use the divider 2. At a 100 MHz system clock the divider 2 would give 50 MHz (reads still worked on the 64 GB card, **writes failed**: `?PIP-F-Output error`), so the limit gives 25 MHz there.
**On the DE0 (50 MHz clock, divider 2 = 25 MHz = `f / 2`) the writes of the 64 GB card fail too**; `DE0_SD_MAX_HZ` (default 12.5 MHz, divider 3) is what runs; the cause is not known ([board-de0.md](board-de0.md)).

**The clock domain `ASYNC = 1`.** The controller (`sdio_top`, the pins, the FIFO RAM) runs in `sdclk_i`, a clock unrelated to the bus clock; `wb_sdio_cdc` crosses at the port of `sdio_top`, after the multiplexer of the three users (CPU bridge, copy engine, `wb_sdsrv`): one access at a time, a request toggle through two flip-flops, the read data held, an acknowledge toggle; the pulse `o_int` crosses with one more stage than the level `o_err`;
the reset is released synchronously. `CLK_HZ` is then the frequency of `sdclk_i`. Simulated with the controller clock slower, faster and not a multiple of the bus clock (`sim_async_s|f`, `sim_copy_async_s|f` of `wb_sdio`, `sim_async_s|f` of `wb_sdsrv`: 0 errors). On the QA7 the controller clock is the second output of the MMCM (`QA7_SDASYNC`, 50 MHz), on the DE0 the second PLL (`DE0_SDASYNC`, 50 MHz).
What it is worth: the SD clock stays at 25 MHz whatever the CPU clock is; with the limit alone it is 25 MHz at 50 and 100 MHz, 21.3 MHz at 85, 22.5 at 90, 14.4 at 115 and 15.6 MHz at 125 MHz.

**The card identification** needs 400 kHz at most. `SD.SYS` starts with `DIV0 = 101` octal (65: `f / 252`): 397 kHz at 100 MHz (the fastest clock of `wb_sdio` in a synchronous target), 198 kHz at 50 MHz (ASYNC), 89 kHz at 22.5 MHz (Nano 9K, not run on the board); before it was 27 octal (595 kHz at 50 MHz, 1.19 MHz at 100 MHz, over the limit).
The tapes start with 0374 (`f / 1000`), `wb_bootrom` only holds the paper tape loader and does not touch the card. Board runs (2026-12-31): the f11 at 100 MHz and the vm3 at 85 MHz (ASYNC) pass 6 of 6 resets; the SIMH model ignores the divider, so the rates are arithmetic.

## 4. The test programs

All tapes are `lib/soc/tst/*.s` built by `build_sd.sh` / `build_sd_nano.sh` (`pdp11-aout-as`; the Nano tapes use `PHYINIT = 027` for the slow start and `NANO = 1`) and loaded through the boot ROM and the paper tape reader (`cpu11_mux.py --lda FILE`; a warm reset loads the tape again, another program needs a new `--lda`, no new bitstream). All read only except `sdwr`.

| Tape | What it does |
|------|--------------|
| `sdtest` | CMD0, CMD8, ACMD41 (HCS when CMD8 was answered), CMD2/3/7, CMD17 of block 0; prints CID, RCA, OCR, the block and `OK` / `FAIL <stage> <status>` |
| `sdls`, `sdfat` | the clock test (block 0 read at the dividers 2 .. 16, `USE`), the MBR, the FAT12 volume: root directory, the cluster chains |
| `sdget`, `tools/sd_fetch.py` | reads a file through the chain and sends it to the host (needs the line clock; DE0) |
| `sdspeed`, `sdrawspeed`, `sdtiming` | speed of raw sectors and of a file through the FAT, with the `wb_timer` counters; `sdtiming` splits the card wait and the drain of the FIFO |
| `sdirq`, `sdint1` | the interrupt: masked, wait, poll, INIT clears, exactly one interrupt per event, spurious requests, the `ERR` case (CMD13 to the RCA 0) |
| `sdstream` | CMD18 streams of 16, 4, 2 sectors through the CSR, compared with single reads |
| `sdwr` | CMD24: **writes** the sectors that the builder names (no default; refuses sectors 0 and 1; at most 8; needs them all zero or `WFORCE`; saves, writes a pattern, reads it back, checks the neighbours, writes once with IE = 1, restores) |
| `sdpart` | MBR, sector 1 and the boot sector of partition 1 (exFAT) |
| `sdcopy`, `sdcpuload` | the copy engine registers; the CPU time left during a stream |
| `sdboot` | the boot tape of RT-11 ([rt11_sd.md](rt11_sd.md)) |

Traps of `pdp11-aout-as`: a number without a leading zero is decimal (`13(r4)` is 13); a conditional branch reaches 127 words and a branch that is too far is **not reported**, the offset wraps (`lib/soc/tst/brcheck.py` lists the risky ones); `/` starts a comment and there is no division in an expression; a 32-bit constant does not fit a 16-bit immediate.
`sdlib.s` sent ACMD41 without HCS (right for cards of 2 GB or less), which leaves a high capacity card busy for ever; it now sets HCS when the card answered CMD8.

## 5. Results

**Initialisation and reading.** The 16 MB card of the DE0 is SDSC (OCR `80FF8000`, byte addressed, `CMD8` illegal command; an MBR with one FAT12 partition at LBA 57); the 64 GB cards are SDXC (OCR `C0FF8000`, block addressed; the Nano 9K card and the DE0 card of 2026-12-31). `sdtest` ran at the first attempt on all seven CPUs of the DE0 and of the Nano 9K, with identical block 0.
Files of a FAT12 volume were read through the cluster chains (sizes checked against the chains; a 1.7 MB file was transferred to the host twice, identical, the sum of the bytes equal), which is how the card path was proved before the RT-11 handler existed.

**Raw and file read speed** (KB/s of 1000 bytes, `wb_timer`, 256 KB, one run each, 22.5 MHz, Nano 9K; the divider 1 equals 2; the CPU copies every sector out of the FIFO, so the speed depends on the CPU; at the divider 8 the card is the limit, 88 to 99 KB/s):

| CPU | raw, divider 2 | raw, 4 | raw, 8 | file, divider 2 | file, 4 | file, 8 |
|-----|----------------|--------|--------|-----------------|---------|---------|
| vm1 | 359 | 201 | 92 | 281 | 159 | 74 |
| vm2 | 499 | 238 | 99 | 389 | 188 | 79 |
| vm3 | 455 | 228 | 98 | 356 | 180 | 78 |
| lsi | 385 | 208 | 94 | 300 | 165 | 75 |
| am4 | 411 | 216 | 95 | 322 | 171 | 76 |
| f11 | 371 | 204 | 93 | 290 | 162 | 74 |
| t11 | 305 | 183 | 88 | 238 | 144 | 70 |

The file read is 22 % slower than the raw one (a FAT lookup per cluster, no CMD18). The lsi at 49.5 MHz: raw 736 / 591 / 424 / 271 / 199 and file 577 / 465 / 336 / 216 / 159 KB/s at the dividers 2 / 3 / 4 / 6 / 8. On the DE0 (50 MHz, 1-bit, vm2) the read of a file through the FAT was 820 KB/s at the divider 2 and 636 at 3. The speed grows with the system clock: the SD clock is derived from it.

**Where the time of a sector goes** (f11, 22.5 MHz, `sdtiming`, CMD17, polled; `BSWAP` costs +93 LUT):

| Divider | FIFO path | Card + command | Drain | Per sector | Speed |
|---------|-----------|----------------|-------|------------|-------|
| 3 | `FIFOA`, `SWAB` loop | 0.943 ms | 0.805 ms | 1.748 ms | 293 KB/s |
| 2 | `FIFOA`, `SWAB` loop | 0.568 ms | 0.805 ms | 1.373 ms | 373 KB/s |
| 2 | `FIFOAS`, 2 words per pass | 0.569 ms | 0.418 ms | 0.987 ms | 519 KB/s |

**CMD18 streams** (`sdstream`, f11, 22.5 MHz, divider 2, `BSWAP`; the clock stops between the blocks with `SHDN`, each arriving block gives one interrupt, the handler sends the command for the next block into the other FIFO before it copies the first; `CHK 0000`: equal to 16 single reads):

| Sectors per CMD18 | Clocks per sector | KB/s | INT per stream |
|-------------------|-------------------|------|----------------|
| 16 | 11927 | 966 | 17 (16 blocks + CMD12) |
| 4 | 13581 | 848 | 5 |
| 2 | 16668 | 691 | 3 |
| 1 (CMD17 + `FIFOAS`) | 22200 | 519 | |

`SD.SYS` itself: `COPY *.* NL:` of about 4100 blocks 4.6 s with CMD18 against 6.5 s with CMD17 (f11); with the copy engine and the 100 MHz QA7 0.6 to 1.3 s ([board-qa7.md](board-qa7.md)). The CPU time left during a 16-sector stream (`sdcpuload`, f11): 7.6 % with the CPU copy, 69.9 % with the engine.

**4-bit mode** (QA7): ACMD6 and the width field of the PHY register (bits 11:10 = 01); the same data, 3.8 times faster, the access time per block unchanged; multi-block reads 1.5 to 5.7 times faster ([board-qa7.md](board-qa7.md)).

**Interrupt and CSR** (Nano 9K, all seven CPUs, one bitstream each, 2026-12-27): `sdirq` prints `GATE 0000 0080`, `MASK 0000 0001`, `WAIT 0001 0001`, `POLL 0001`, `INIT 0000`, `OK`; the `ERR` case `ERR 00A0 814D 00A0 0080` (CSR 0240 after the error, ERR survives a CSR write, clear after a good command); `sdint1`: the request is an edge (one interrupt per event with an ISR that never clears INT, a spurious request at priority 7).
All five read tapes on all seven CPUs: 35 of 35 pass; 10 warm resets in a row per CPU: 70 of 70.

**Writes** (`sdwr`, all seven CPUs on the Nano 9K, sectors 16384 .. 16387 free inside partition 1 and restored): CMD24 and read-back equal, the neighbours unchanged, the interrupt once per write at the release of the card. The busy phase (one write, polled): the "controller idle" bits (14, 13, 11) clear about 50 samples **before** the card is released, so a poll must also test bit 20 (card busy); INT comes once, when the card is released, so an interrupt driven driver ends the request on it.

**The cards.** After the re-format the 64 GB Nano 9K card has an exFAT first partition (type `0C` written by `parted`, changed to `07` with `sfdisk --part-type`; `rt11sd_map.py` and `SDSCAN` decide by the exFAT boot sector, not by the type byte); the RT-11 volumes are files on it ([rt11_sd.md](rt11_sd.md)).

## 6. Errors: from the controller to RT-11

The CMD register (read after the interrupt; `o_int` also fires on every command error) reports:

| CMD bit | Meaning |
|---------|---------|
| 15 `ERR` | summary; while set the controller **ignores new commands** (a command word with the ERR bit, or a write of 1 to it, clears it) |
| 14 / 13 / 11 | command busy / DMA busy / memory transfer busy |
| 21 `Ec`, 17:16 | the command failed; code 00 timeout, 01 OK, 10 bad CRC, 11 framing (the R3 reply of ACMD41 has no CRC and always latches 10: not an error) |
| 22 `Et`, 23 | a data transfer failed; 23 = 0 timeout / no ACK token, 1 = bad CRC or negative acknowledgment |
| 20 / 19 / 18 | card busy / card **not** present / card removed (sticky; no card-detect pin on the 9K: bits 18 and 19 never change there) |

The path to RT-11 follows the DEC handler `RK.MAC`: the interrupt routine reads CMD; ERR clear: take the data and `.DRFIN`; ERR set: clear it and retry; after the last retry set `HDERR$` in the channel status word (`BIS #HDERR$,@Q$CSW(R5)`) and `.DRFIN`; the program sees carry set and `ERRBYT` (byte 52) = 1 at its next `.WAIT` / `.READW`.
`SD.SYS` does this (`RDRETR` 3, `WRRETR` 1 in `rt11/SD.MAC`); it does not log to the error logger and does not check for a removed card.

## 7. Summary

| Question | Answer |
|----------|--------|
| Which controller, which bridge | ZipCPU `sdspi` (GPL-3.0, `deps/sdspi`) behind `lib/wb_sdio` at 17777400: registers, `BSWAP`, CSR (INT, IE, ERR, CPINT), vector 0200 BR5, copy engine, `ASYNC` clock domain |
| Where it runs | the DE0 (1-bit), the Tang Nano 9K (1-bit) and the QA7 (4-bit), on all seven CPUs; RT-11 on six of them ([rt11_sd.md](rt11_sd.md)) |
| The SD clock | `f / 2` for dividers 0 .. 2, `f / (4 (n - 2))` from 3; at most 25 MHz (`SD_MAX_HZ`); writes failed at 50 MHz and on the DE0 at 25 MHz; identification at 397 kHz at most |
| Speed | 0.3 to 0.5 MB/s raw with the CPU copy at 22.5 MHz, 966 KB/s with CMD18 streams on the f11; the copy engine leaves the CPU 70 % of its time |
| Open | the 25 MHz writes of the DE0, the error logger of `SD.SYS`, a card-detect check, SD high speed mode (CMD6), the Nano 9K identification at 89 kHz |
