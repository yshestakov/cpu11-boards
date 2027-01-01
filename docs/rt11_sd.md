# RT-11 volumes on the SD card (design and record; runs on the Tang Nano 9K, the QA7 and the DE0)

RT-11 volumes are stored as contiguous files on the first exFAT partition of the SD card and reached through the device handler `SD.SYS` and the program `SDSCAN`; RT-11FB boots from the card on six of the seven CPUs.
This page is the design with the owner's decisions of 2026-12-27, the record of the runs and the work packages; the controller is in [sdcard.md](sdcard.md).

## 1. Decisions of the owner

| # | Decision |
|---|----------|
| 1 | Add the controller error bit **ERR** to the CSR of `wb_sdio` (**done**, merged: `sdspi` PR #1, this repository #46) |
| 2 | Data moves by **programmed I/O** (the FIFO window), no DMA: `wb_soc` had no DMA controller. **Superseded 2026-12-28** as an option: `wb_soc` has a second master (`DMA = 1`) and `wb_sdio` a copy engine (`COPY = 1`), used by `SD.SYS` built with `SDCPY = 1` ([wb-sdcopy.md](wb-sdcopy.md)); programmed I/O is the default build |
| 3 | A volume is a **file on the first partition, formatted exFAT** (2026-12-27: the owner's decision, the file system the SDXC card ships with; the first draft assumed FAT32). A text file `RT11SDIO.INI` maps the unit names `SDn` to the volume files. `SD_SCAN.SAV` opens exFAT, reads the INI file, checks the allocation of each file; **fragmented file: report and do not map; contiguous file: keep the start LBA and the size**. The mapping lives in the memory of the handler |

## 2. Overview

```mermaid
flowchart LR
  subgraph HOST[Host PC, card prepared once]
    H1[mkfs.exfat, partition 1]
    H2[RT11A.DSK, WORK.DSK ... copied first, contiguous]
    H3[RT11SDIO.INI]
  end
  subgraph CARD[SD card]
    C1[MBR] --> C2[exFAT partition 1]
    C2 --> C3[FAT, root directory, allocation bitmap]
    C2 --> C4[RT11SDIO.INI]
    C2 --> C5[volume files: contiguous clusters]
  end
  subgraph RT[RT-11 on the PDP-11, Nano 9K]
    P[program: .READW .WRITW .SPFUN]
    M[monitor: queue element]
    D[SD.SYS handler: unit table LBA, size, flags]
    S[SD_SCAN.SAV: exFAT reader and INI parser]
    X[wb_sdio 17777400, CSR 17777474, vector 0200 BR5]
  end
  HOST --> CARD
  P --> M --> D --> X --> CARD
  S -- ".SPFUN: raw sector read, load table" --> D
```

Block `N` of unit `SDn:` is the sector `START(n) + N` of the card (a RT-11 block is 512 bytes, as an SD sector; the card is SDHC/SDXC,
so the sector number is the block address). The handler does not know the file system; `SD_SCAN` does not touch the volume contents.

## 3. Prerequisites and limits (read this before preparing a card)

- **exFAT** (what a 64 GB SDXC card is formatted with at the factory; the SD Association format: MBR, partition 1 of type 07, cluster 128 KB at this size). FAT32 and GPT are **refused with a message** (FAT32 can be added later: its contiguity test is the cluster-chain walk, which the exFAT code needs anyway when a file has no "no FAT chain" flag).
- **The partition type byte is not trusted:** the exFAT boot sector (`EXFAT   ` at byte 3, signature `55AA`) decides. The test card, re-formatted for this project (2026-12-27), has type **0C** on an exFAT volume; `rt11sd_map.py` accepts any non-empty partition 1 with an exFAT boot sector and prints a warning for a type other than 07, and `SD_SCAN` must do the same. A **GPT** disk (protective MBR entry of type EE, or `EFI PART` in sector 1, which is the GPT header there and so cannot hold the boot record) is refused with a message by the tool, and `SD_SCAN` must do the same.
- The test card of [sdcard.md](sdcard.md) carries FAT16/FAT32 partitions; it has to be re-partitioned and formatted exFAT (its present content is erased: **ask the owner first**). The existing tape `sdls` reads FAT only, not exFAT.
- Sector size 512 (`BytesPerSectorShift` = 9; a card with another shift is refused).
- Root directory only, no sub-directories in the first version. File names are UTF-16 in the directory; **the INI names are ASCII**, compared case-insensitively against the ASCII range of the name (no up-case table is read), at most 30 characters. There is no 8.3 limit.
- **Valid data length.** An exFAT file has `ValidDataLength` and `DataLength`; a host returns zeros beyond the valid length, whatever is in the clusters. A volume image written whole (`dd`, `cp`) has them equal. A sparse file made with `truncate` has a valid length of 0: `SD_SCAN` **warns** when they differ, because RT-11 would write into a region the host sees as zeros.
- A RT-11 volume has at most **65535 blocks** (block numbers are 16-bit). A file of 65536 blocks or more (an exact 32 MiB image is 65536) is **mapped with its first 65535 blocks and a warning** that names the size; the tail stays unreachable from RT-11. An empty file is not mapped.
- Up to 8 units (`SD0` .. `SD7`).
- **Contiguous creation.** Copy the volume files first onto a freshly formatted partition, one after the other, with `dd` or `cp`, never grow or rewrite them
  afterwards (a rewrite by a host may move clusters). exFAT helps: a file stored contiguously carries the flag `NoFatChain` in its directory entry, and the allocator of the usual hosts sets it (*to be confirmed with the Linux exfat driver and `tools/rt11sd_map.py`, not tried here*). `SD_SCAN` and the host tool `tools/rt11sd_map.py` (section 9) check it; the check is the only guard.
- The host must not have the card mounted while RT-11 runs. RT-11 never changes the FAT, the allocation bitmap or the directory; it writes only inside the volume files, so the file system stays valid.
- The mapping is **volatile**: after a reset of the handler (reboot) `SD_SCAN` runs again (`STARTUP.COM`). If the card is changed or a file is moved on a host, run `SD_SCAN` again.

## 4. `RT11SDIO.INI`

```
; comment line
SD0=RT11A.DSK
SD1=WORK.DSK
SD2=ARCHIVE.DSK,RO
```

One line per unit; names are case-insensitive, ASCII; `,RO` makes the unit read-only (the handler refuses writes: `HDERR$`). Empty lines and `;` lines are ignored. A unit that is not
in the file stays unmapped (size 0: every request ends with an error). A syntax error is reported with the line number and nothing is changed
(the table is loaded in one piece, all or nothing).

## 5. The handler `SD.SYS`

Built like the DEC handlers (`.DRDEF`, `.DRBEG`, `.DRAST`, `.FORK`, `.DRFIN`, `.DREND`; the example `RK.MAC`, the minimal `NL.MAC`).
`.DRDEF SD,code,FILST$!SPFUN$!VARSZ$,size,17777400,200`: file-structured, special functions, **variable-size** device (the unit sizes come from the table);
CSR 17777400, vector 0200 (priority BR5 is fixed in `wb_soc`, `.DRAST SD,5`).
**Precedent to read before writing it: `LD.SYS` (logical disk) and `VM.SYS`**: they map a unit to a contiguous container (a file or a memory region) with a table in the handler,
filled by a utility. Our unit is the same thing with a start LBA instead of a start block (not verified here: the sources of the RT-11 kit are not in this repository).

### 5.1 State in the handler

```
UNTBL:  8 entries x 4 words:  START.LO  START.HI  SIZE(blocks, 0 = unmapped)  FLAGS(RO)
RAWHI:  high word of the LBA for the raw function
CARD:   0 = not initialised, 1 = ready
RETRY, LASTST (last CMD word), STATE
```

### 5.2 A request

```mermaid
sequenceDiagram
  participant P as program
  participant M as monitor
  participant D as SD.SYS
  participant C as wb_sdio and card
  P->>M: .READW chan, buf, wcnt, blk
  M->>D: queue element SDCQE (unit, blk, wcnt, buf, func)
  D->>D: unit mapped and blk below SIZE, else EOF$ or HDERR$ and .DRFIN
  D->>D: LBA = START + blk (ADD, ADC)
  D->>C: first request: init the card (polled), clear INT with MOV, then ARG = LBA, CMD17 or CMD24, IE = 1
  C-->>D: interrupt, vector 0200 (INT in CSR)
  D->>D: ISR reads the CSR once, tests ERR, clears INT with MOV, then .FORK
  D->>C: fork level: 256 words FIFOA to buf (programmed I/O)
  D->>D: more blocks of wcnt? next sector, else .DRFIN
  D-->>M: queue element returned
  M-->>P: C bit clear, or C set with ERRBYT
```

Rules:

- **Stale INT.** The polled card init runs with IE = 0, so INT stays set (sdirq GATE: `0080` hex after a command with IE = 0), and setting IE with INT pending interrupts at once. Before the first interrupt-driven command (and before each one, it is cheap) write `MOV #0300,@#CSR` (clears INT, IE stays 0), issue the command, then set IE.
- **Write path (CMD24).** The handler copies the 256 words **into the FIFO first**, at initiation (fork level), then issues CMD24; the interrupt means "done". *Checked (simulation and the board, vm1):* the card busy bit (CMD bit 20) is set from the first sample after the command is accepted until the card is released, and **INT comes once, when the card is released** (`sdwb.v`: the interrupt of the block sent is suppressed while the card is busy). So the interrupt means "done and the next command may be issued"; no READY bit is needed. The idle bits of CMD (command, DMA, memory busy) clear about 50 samples **before** the release: a handler that polls instead of waiting for INT must test bit 20 as well. CMD24 with a read-back ran on the board with `lib/soc/tst/sdwr.s` (work package 0, section 10; trace in [sdcard.md](sdcard.md)).
- **One command per 512-byte block** (CMD17 / CMD24); `wcnt` > 256 words loops. **Reads of more than one sector are one CMD18** (2026-12-28, `SDMGO` / `SDMEV`: two FIFOs, one interrupt per block, CMD12 at the end, CMD17 retries after an error; docs/sdcard.md, "CMD18 streams"); writes (CMD25) are still one CMD24 per block. The transfer is programmed I/O.
- A partial last block: a read copies only the words asked; a write zero-fills the rest of the sector (the RT-11 convention for block devices).
- The word count is positive for a read, negative for a write, zero for a seek (RK example); a seek completes at once.
- The FIFO copy runs at **fork level** (`.FORK`), not in the BR5 interrupt: the 256-word copy is the long part. The CSR is written with `MOV`, never `BIS`/`BIC` (bit 7 is write-1-to-clear, [sdcard.md](sdcard.md)).
- **Card initialisation** (CMD0, 8, 55/41 loop, 2, 3, 7, bus width) runs once, polled, on the first request (the code exists in `lib/soc/tst/sdtest.s`); it blocks the system for the length of the loop (up to a second): acceptable once, and the alternative, a state machine in the ISR, can follow.
- `SPFUN$` functions: **dispatched before the mapped/size check** (`SD_SCAN` runs while every unit is still unmapped, size 0). Codes **0200..0207** (octal; the standard high codes about 0370..0377 stay free for the monitor, `.SPFUN` 0373 is probably the size query of a variable-size handler: *open check* in `LD.SYS` / the Software Support Manual): `SETTBL` (load `UNTBL` from the buffer; no hardware access), `GETTBL` (read it back), `SETHI` (set `RAWHI`), `RAWRD` (read sector `RAWHI:blk` into the buffer, bypassing the table), `LASTST` (return the last CMD status word). **There is no raw write function**, so nothing running under RT-11 can touch the FAT or the directory by this path. Only SJ and FB are supported; the XM monitor needs the `$MPPTR`/`$RELOC` handling of user addresses, not designed.
- The handler must be **resident** (`LOAD SD`): it uses an interrupt, and the table lives in the loaded copy (an unloaded handler is a fresh copy at the next `.FETCH`).
- `.DSTATUS` returns the unit size from `UNTBL` (variable-size device; how the monitor asks a variable-size handler is to be checked in the Software Support Manual and in `LD.SYS`).

### 5.3 Errors (the answer to "how do they reach RT-11")

```mermaid
flowchart TD
  I[interrupt: INT set] --> R[read CSR: one 16-bit read]
  R --> E{ERR?}
  E -- no --> OK[copy FIFO, next block or .DRFIN]
  E -- yes --> L[read CMD word: ecodes, kind]
  L --> W[clear ERR: write 1 to CMD bit 15]
  W --> T{retries left?}
  T -- yes --> N[repeat the command]
  T -- no --> F[BIS HDERR$ into the CSW, .DRFIN]
  F --> U[program: C set, ERRBYT = 1, hard error]
  F --> V[LASTST function returns the CMD word]
```

- While ERR is set the controller **ignores new commands**: every path must clear it (the CMD word carries ERR; write 1 to bit 15).
- The ACMD41 reply has no CRC and always latches the CRC code: do not treat it as an error in the init code.
- Retry count: 3 for a read, 1 for a write (a write retry repeats the whole block; the data are still in the user buffer).
- The cause (timeout, CRC, card removed) reaches the program only through `LASTST` and the system error logger; the standard error is "hard error on channel".
- A request on an unmapped unit, past the end of the unit, or a write to a `RO` unit does not touch the card.
- **As built** (`rt11/SD.MAC`): the retry counts are *retries* (a read is tried up to four times, a write twice), counted per sector; a request past the end of the unit that starts inside it is a hard error, one that starts at or after the end is `EOF$`; the size query is `.SPFUN 373` (word at `buf`), which `INITIALIZE` and `DIRECTORY` use; the card is initialised at fork level, so the other jobs and the fork queue wait for it once (the clock interrupt still runs). Writes of a partial last block zero-fill the sector.

### 5.4 The XM monitor (2027-01-01: the SIMH model and the QA7 board)

Under the XM monitor the handler cannot address the user buffer: `Q$BUFF` is not an address of the handler's own space, so the first test (the FB build, assembled for XM, installed and loaded without errors) returned wrong sizes and no errors from `SDT`, and the host check of the card found millions of bytes that differ from what `SDT` wrote. The port (`MMG$T` conditionals in `rt11/SD.MAC`):

- **Assembly.** The handler file is `SDX.SYS`, assembled with a prefix file `BF = 1`, `MMG$T = 1`, `TIM$IT = 1`: the SYSGEN options must be those of `RT11XM.SYS`, which `INSTALL` compares (`?KMON-F-Conflicting SYSGEN options`). The distribution `XM.MAC` lacks `TIM$IT`; a DEC handler (`NL.MAC`) built with the three options is byte-identical to the distribution `NLX.SYS`.
- **Data.** Every sector goes between the FIFO and a 256-word buffer `HBUF` of the handler (the existing loops, unchanged); `XOUT` copies a read sector to the user buffer and `XIN` fills `HBUF` from the user buffer before a write, once per sector (a retry of the write uses `HBUF` again), through `UGETW` and `UPUTW`: the monitor routines `$GTBYT` (two calls per word) and `$PTWRD`, with the queue element in R4, which advance `Q$BUFF` themselves. The special functions (`SETTBL`, `GETTBL`, the size, `LASTST`, `RAWRD`) use the same routines; the CMD18 stream copies a block into `HBUF` and out again at each block event.
- **`SDCPY` under XM** (2027-01-01, board only: the SIMH model has no copy engine). The engine writes to physical memory, so for a whole block at an even buffer address the handler gives it the physical address of the user buffer: `Q$PAR` (the page address register of the window, 64-byte units) times 100 plus the offset in the 8 KB window (`Q$BUFF` is 20000 .. 37777), computed in `SDXPH`, and moves the user pointer by one block (`SDXAD`: `Q$BUFF` + 1000, a carry into bit 14 goes into `Q$PAR`, as `$PTWRD` does; `SDXBK` backs it up when a copy failed and the sector is read again). A partial block or an odd address is copied by the CPU through `HBUF` and `XOUT` as without the engine. **`$MPPTR` is not used**: the first build took the physical address from it and the engine wrote each block at four times its offset in the window (`CPADR` 160000, 164000, 170000 for the pointers 20000, 21000, 22000 of one request); that overwrote memory, and after a hang the boot block of the volume (block 0) held junk, so the next boot ended in ODT. The trace that showed it: a debug build of the handler printing `CPADR`, `Q$BUFF` and `Q$PAR` on the console.
- **FB and SJ are unchanged**: the FB build is byte for byte the same as before the port.

Tests (`tools/simh/xm_test.sh`, an 11/73 with 2 MB, the model of the branch `feat/pdp11-sdio-multi`; the old handler fails the first of them, the card verification reports millions of wrong bytes): `SDT` (buffers in the static region of the job) gives the same status lines as under FB and the card is verified on the host; `XMT` (`rt11/test/XMT.MAC`, a virtual job: `.CRRG`, `.CRAW`, a window at APR 5, three blocks written with one `.WRITW`, read back with one `.READW` as a CMD18 stream, read one block at a time at an offset, the size into the window) passes and the card holds the pattern; `INITIALIZE`, `COPY` to and from `SD0:` and `DIFFERENCES` find no differences; **RT-11XM boots from the card** (the boot tape, `COPY/BOOT:SD SD0:RT11XM.SYS SD0:`, `SDX.SYS` on the volume), `SDSCAN` maps the volumes and a `COPY` / `DIFFERENCES` of `SDX.SYS` on `SY:` is clean.
**On the QA7 board** (f11 core, target `f11_ddr3_sd_rom_cp_2m`, 100 MHz, 2 MB window of the DDR3, `SDCPY = 1`, the layout of the owner's card: `SD0` = `SYS.DSK` (FB, not touched), `SD1` = `DISK1.DSK` (the XM system, booted through the boot record), `SD2` = `DISK2.DSK` (scratch); the volume is written through the CPU-less bridge, [sdsrv.md](sdsrv.md) section "Volume files"):

| Step | Result |
|------|--------|
| the 64 KB target `f11_ddr3_sd_rom_cp` | RT-11XM boots and reads (`DIR SD1:`), but `SHOW CONFIG` says 64 KB and `XMT` stops at `.CRRG failed`: XM finds no extended memory |
| `f11_ddr3_sd_rom_cp_2m` (`QA7_MEM_AW = 20`) | `MEMTOP 10000000` (2 MB): the scan of `BSTRAP` runs in 2 KB steps with the window at APR 6 until the first trap 4 (nothing answers above the window; no aliasing) or the I/O page; `XMT` gives `WR3`, `RD3`, `RD1x3`, `SIZE` = `000000` (the ported handler, without the engine) |
| with `SDCPY = 1`, first build | the system prints the banner and stops; the boot block of `DISK1.DSK` is damaged (the boot ends in ODT, `000006`) |
| with `SDCPY = 1`, physical address computed in `SDXPH` | boots; `XMT` `000000` four times; `COPY` of four files to `SD2:` and `DIFFERENCES/BINARY`: no differences; `COPY *.* NL:` 146 files in 1.18 s; 6 of 6 resets clean |

The registers of the engine cannot be read from a user job under XM (the I/O page is not mapped: `?MON-F-MMU fault`), so the test cannot print `CPSTA`; that the engine runs is shown by the handler trace above (each block of the boot reads gives a `GO`) and by the fault of the first build.
**The vm3 on the same card** (target `vm3_ddr3_sd_rom_cp_cc85x_2m`, 85 MHz, 2 MB window, the handler with `SDCPY = 1`): `SHOW MEMORY` `MEMTOP 10000000` (917504 words of extended memory), `SHOW CONFIG` "PDP 11/34 Processor, 2048KB, MMU, EIS"; `SDSCAN` maps the volumes; `XMT` `000000` four times; `COPY` of four files to `SD2:` and `DIFFERENCES/BINARY` clean; `COPY *.* NL:` 146 files in 1.15 s; 6 of 6 resets clean. The build misses setup by 0.054 ns (see [board-qa7.md](board-qa7.md)).
**The DE0** (`f11_sdram_sd_rom_cp` and `vm3_sdram_sd_rom_cp`, 50 MHz, the card at 12.5 MHz, the handler with `SDCPY = 1`): the same card layout (`SD0` = `SYS.DSK`, `SD1` = `DISK1.DSK` the XM system, `SD2` scratch), written through `wb_sdsrv` on channel 2 (`vm2_sdram_sd_srv`); `MEMTOP` 2 MB, `XMT` `000000` four times, copies and `DIFFERENCES/BINARY` clean, `COPY *.* NL:` 2.34 s (f11) and 2.12 s (vm3), 6 of 6 resets each ([board-de0.md](board-de0.md)).
**Not done:** the speed (a word costs two monitor calls for a write and one for a read: slower than the FB handler), SJ under XM does not exist, XM on the other CPUs (not tried).

## 6. The CSR bit ERR (change in `wb_sdio`, decision 1)

| Bit | Name | Access | Meaning |
|-----|------|--------|---------|
| 7 | INT | read, write 1 clears | interrupt request (unchanged) |
| 6 | IE | read / write | interrupt enable (unchanged) |
| 5 | **ERR** | **read only** | **level of bit 15 of the CMD word**; writes are ignored |

- Why it helps: the ISR learns "done" or "error" from one 16-bit read; the 32-bit CMD read (two bus cycles and the high-word latch) is needed only on errors.
- Why a mirror and not a sticky bit of our own: the controller's own ERR is exactly the condition that blocks new commands; it is cleared by the CMD write, so the two cannot disagree.
- **Implementation.** The bridge cannot see the CMD word, it only forwards reads. `sdwb.v` holds the summary as `w_cmd_word[ERR_BIT]` (line ~3524); expose it as a new output `o_err` of `sdwb` and `sdio_top`. **Done (2026-12-27): bit 15 of the CMD word is exported.** It is `r_cmd_err | r_transfer_err | dma_error | w_boot_err`; the command gate (`sdwb.v` ~413) is the same without `w_boot_err` (the eMMC boot error, unused here), so the two differ only in that case. That is a change of **`deps/sdspi`, the owner's fork (`yshestakov/sdspi`, branch `fusesoc`)**, two to four lines plus the port in the `sdio` core wrapper, then `lib/wb_sdio` reads it into the CSR word. `wb_sdio_tb` checks the CSR bit against bit 15 of the CMD word after each of 43 commands (15 with ERR set, 28 clear: the R1 form of ACMD41 latches an error) and that a CSR write cannot clear it. **Done on the board (2026-12-27):** the `sdirq` tape sends CMD13 with the RCA 0 (no answer, timeout) and prints `ERR 00A0 814D 00A0 0080` (CSR 0240 octal after the error, CMD bit 15 set, ERR survives a CSR write, clear after a good command): `OK` on all seven CPUs (SRAM loads). `sdspi` PR #1 (`4e5858d`), this repository #46.

## 7. `SD_SCAN.SAV`

A plain MACRO-11 program (RT-11 SJ/FB), about 500 lines. It reads sectors through `.SPFUN RAWRD` of `SD:` (the handler is loaded first), so the 32-bit LBA exists only inside the handler and the program.

```mermaid
flowchart TD
  A[start: .FETCH or check SD loaded, .LOOKUP SD channel] --> B[sector 0: MBR 55AA?]
  B --> C[partition 1: start LBA at offset 1C6, type 07 usual but not required]
  C --> D[boot sector of the partition: EXFAT string at 3, shifts at 108 and 109, FAT and heap offsets, root cluster]
  D -- not exFAT or sector size not 512 --> X1[print: not exFAT, stop]
  D --> E[heap start = part + ClusterHeapOffset]
  E --> F[walk the root directory by the FAT chain, find the entry set of RT11SDIO.INI, read it with the same NoFatChain rule as the volume files]
  F -- missing --> X2[print and stop]
  F --> G[read the file, parse lines, check names]
  G -- syntax error --> X3[print line number, stop, table unchanged]
  G --> H[for each unit: find its entry set in the root directory]
  H --> I{NoFatChain flag in the stream entry?}
  I -- yes --> K
  I -- no --> I2[walk the FAT chain: next = cluster + 1 up to the last cluster]
  I2 -- not contiguous --> J[print: SDn file is fragmented, not mapped]
  I2 -- contiguous --> K[START = heap start + first cluster - 2 shifted by SectorsPerClusterShift, SIZE = DataLength / 512 clamped to 65535 with a warning]
  K -- zero blocks or DataLength over 4 GB --> J2[print and skip]
  K --> L[table entry]
  J --> M
  J2 --> M
  L --> M[next unit]
  M --> N{all done?}
  N -- no --> H
  N -- yes --> O[.SPFUN SETTBL, print the table: unit, file, start LBA, blocks]
```

Details that matter:

- **Boot sector** (offsets in bytes, from the exFAT specification; **checked 2026-12-27 against the output of `mkfs.exfat` of exfatprogs 1.2.2 and accepted by its `fsck.exfat`**: `tools/test_rt11sd_map.py`): `FileSystemName` `EXFAT   ` at 3, `PartitionOffset` 64 (u64), `FatOffset` 80 and `FatLength` 84, `ClusterHeapOffset` 88, `ClusterCount` 92, `FirstClusterOfRootDirectory` 96 (u32 each, in sectors from the start of the partition), `BytesPerSectorShift` 108, `SectorsPerClusterShift` 109, `NumberOfFats` 110. Cluster `c` starts at sector `part + ClusterHeapOffset + ((c - 2) << SectorsPerClusterShift)`.
- **Directory entries** are 32 bytes. A file is an **entry set**: `85` File (byte 1 = secondary count), `C0` Stream Extension, then one or more `C1` File Name entries (15 UTF-16 characters each at bytes 2..31). Stream entry: flags at 1 (bit 0 allocation possible, **bit 1 `NoFatChain`**), `NameLength` at 3, `ValidDataLength` at 8 (u64), `FirstCluster` at 20 (u32), `DataLength` at 24 (u64). Types `81` bitmap, `82` up-case table, `83` label are skipped; an entry with bit 7 clear is deleted; type `00` ends the directory. The root directory has no stream entry: it is always a FAT chain. **`RT11SDIO.INI` and the volume files have a stream entry and may carry `NoFatChain`: for such a file the FAT entries are undefined, so every read of a file (the INI too) must honour the flag** (consecutive clusters from `FirstCluster`), and follow the FAT only when it is clear.
- **Contiguous** means: `NoFatChain` is set (the clusters are consecutive and the FAT is not used for the file), or, without the flag, the FAT chain (32-bit entries, end of chain `>= FFFFFFF8`) has `ceil(DataLength / cluster bytes)` clusters and each one is the previous `+ 1`. Reading the FAT is rare then; a 32 MB file on 128 KB clusters is 256 clusters, 2 FAT sectors.
- Only the low 32 bits of `DataLength` are used; a file over 4 GB is skipped (it is not a RT-11 volume).
- 32-bit arithmetic on the PDP-11 is `ADD` / `ADC` pairs; sectors per cluster is a power of two, so the multiplication is a shift.
- The program prints one line per unit, e.g. `SD0: RT11A.DSK  LBA 00004000  32768 blocks`, or the reason it is not mapped. Exit status: an error message (`.PRINT`, ASCIZ) and a hard exit if anything went wrong; `STARTUP.COM` can show it.
- A check, not a requirement: `SD_SCAN` reads block 1 (the home block) of each mapped file and looks for the system identification `DECRT11A` (believed at byte offset 0760: verify in the Volume and File Formats Manual). If absent it **warns but maps the unit** (a new image needs `INIT` first).
- Memory: two 512-byte buffers (data, FAT or directory) and the table: a few KB.

```
INSTALL SD
LOAD SD
RUN SD_SCAN
```

## 8. Booting RT-11 from the card (the sector-1 boot record, owner's choice 2026-12-27)

The handler and `SD_SCAN` need a running RT-11, and the board has no disk. The system volume (`SD0:`, an RT-11 image file on the exFAT partition) cannot be found by `SD_SCAN`
(it runs after the boot), so the host writes a **boot record into sector 1 of the card**: the gap between the MBR (sector 0) and the partition, outside the file system.

### 8.1 The record

One sector, little-endian words (the 32-bit LBA is the low word, then the high word, as the PDP-11 keeps a double word):

| Byte offset | Size | Content |
|-------------|------|---------|
| 0 | 8 | magic `RT11SDBT` (ASCII) |
| 8 | 2 | version, 1 |
| 10 | 2 | flags: bit 0 = read-only unit |
| 12 | 4 | START: LBA of block 0 of the system volume file |
| 16 | 2 | SIZE: blocks (1 .. 65535) |
| 18 | 2 | 0 |
| 20 | 2 | checksum: the 16-bit sum of the words at 0..18 plus this word is 0 |
| 22 .. 511 | | 0 |

### 8.2 Boot sequence

```mermaid
sequenceDiagram
  participant H as host tool
  participant R as boot ROM
  participant K as card
  participant B as boot block of the volume
  participant D as SD.SYS in the monitor
  H->>K: sector 1 = record (START, SIZE), volume file already contiguous
  R->>K: init the card, read sector 1
  R->>R: magic and checksum right, SIZE not 0
  R->>K: read block 0 of the volume (LBA = START) to address 0
  R->>B: jump to 0 with R1:R2 = START, R3 = SIZE, R0 = 0
  B->>K: read the monitor and the handler by polled reads (LBA = START + block)
  B->>D: start RT-11
  D->>K: first request: init, read sector 1, fill the entry of the boot unit
  Note over D: SD_SCAN later finds SD0 again: on a mismatch the boot record wins and a warning is printed
```

- The **boot block** is the ordinary RT-11 primary boot (block 0 of the volume), made by the standard procedure (`COPY/BOOT` or `BOOT` of the handler) from the `.DRBOT` code of `SD.SYS`. It reads with polled commands; the boot ROM has initialised the card already. **As built** (2026-12-27, `rt11/SD.MAC`, `lib/soc/tst/sdboot.s`): the primary boot follows the layout of RK (`.DRBOT SD,BOOT1,READ`: entry at +40, `READ` at +210, `BOOT` at +574, `BIOERR` of `.DREND` at +664). Entry at address 0: **R0 = unit (0), R1:R2 = START** (low word first); SIZE is not passed (the handler reads sector 1 itself) and the card **must be block addressed** (CCS, SDHC / SDXC): the tape refuses a smaller card, so the boot block does no byte addressing. `BOOT` keeps START in the block (`BSTRT`), reads blocks 2 .. 5 (the secondary boot, from the monitor file by `COPY/BOOT`) to 1000 and sets `B$READ`, `B$DEVN`, `B$DEVU`. `READ` (block in R0, word count in R1, buffer in R2) reads one CMD17 per 256 words, polled, drains the FIFO, preserves R1 .. R5 and ends in `BIOERR` on an error. The volume has to hold `SD.SYS` and the monitor; `COPY/BOOT:SD SD0:RT11FB.SYS SD0:` (DUP `/U`) writes blocks 0 and 2 .. 5.
- The handler fills the **boot unit entry itself** from sector 1 (**done**): at the first read or write (not at a special function, so that `SETTBL` of `SDSCAN` may come first), at fork level, after the card init, polled CMD17 of sector 1; a valid record (magic, version 1, checksum, SIZE not 0) fills entry 0 when SD0: is not mapped yet. Nothing is patched into `SD.SYS`. **`SETTBL` keeps entry 0** when it came from the record (`SDBTF`): the system volume cannot be remapped by the INI file of a booted system (a mapping of SD0 that differs from the boot volume is ignored, and `SDSCAN` prints its mapping all the same). An invalid or missing record leaves the table alone.
- *Open check, size:* `wb_bootrom` is 256 words (512 bytes) with the loader in 204 bytes at `0173000..0173313` and the start pair at `0173400`; about 300 free bytes are left. Card init, two `CMD17`, the checksum loop and the polled register sequence may not fit: `ROM_AW = 9` (1 KB) would run to `0174777` and must not overlap another device (to be checked in `wb_soc`), or the SD routine goes into the loaded tape stage. Count the bytes of `sdtest.s` first.
- The boot ROM routine is small: card init (the code of `sdtest.s`), one `CMD17`, a checksum loop, a second `CMD17`, jump. It replaces nothing: the paper tape path stays for the tests (`wb_bootrom`, [bootrom.md](bootrom.md)); a switch or a second entry point selects the SD boot.

### 8.3 The host tool `tools/rt11sd_map.py boot-record`

Pure Python 3, standard library only (the same file as the reference scanner of section 9), so it runs where the card reader is: Linux, macOS, Windows, WSL2.

```
rt11sd_map.py show   <device-or-image>
rt11sd_map.py write  <device-or-image> --volume RT11A.DSK [--read-only]   # finds the file in the exFAT root, checks contiguity, writes sector 1
rt11sd_map.py clear  <device-or-image>
rt11sd_map.py scan   <device-or-image> [--ini FILE]      # the mapping of section 9
rt11sd_map.py make-ini <device-or-image>                 # an RT11SDIO.INI for the *.DSK files of the root
```

- It finds START and SIZE itself with the algorithm of `SD_SCAN`, so the record cannot disagree with the scan.
- **Safety rules** (the target is a raw device with the user's data): it writes **only sector 1**; it first prints the device name, size and the partition table and **asks for confirmation** (`--yes` for scripts); it refuses when sector 0 has no MBR signature, when partition 1 starts below sector 2 (sector 1 would belong to the partition), when sector 1 is not zero and not an earlier record (`--force` overrides), when the volume file is not contiguous; `--dry-run` reads only; a regular file (an image, the mode of the tests) needs no confirmation.
- Devices: Linux `/dev/sdX` (unmount first, needs root or the `disk` group); macOS `/dev/rdiskN` (`diskutil unmountDisk`, needs `sudo`); Windows `\\.\PhysicalDriveN` from an administrator prompt (the volume must be locked or dismounted); WSL2 sees a card reader only after `usbipd` attach or `wsl --mount \\.\PHYSICALDRIVEN --bare`. **None of this was tried here.**
- Cards made by the SD Association format (partition at sector 32768) and by common tools (2048, 8192) leave sector 1 free. **The card in the slot now** (checked 2026-12-27) has an MBR with three partitions, the first FAT12 at sector 2048 (type 0E, 14 MB), the others FAT16 and FAT32: sector 1 is free, but the card has **no exFAT first partition**, so it must be re-partitioned (the data on it is lost) before `SD_SCAN` can be tried on it; the tool is tested on images until then. A card without an MBR (an exFAT boot sector at sector 0, sector 1 is part of it) is **refused**: sector 1 is not available there.
- Not covered: a record per several boot volumes (one system volume only), a boot menu.

### 8.4 Order of work and what was run

| # | Step | Result |
|---|------|--------|
| 1 | `SD.SYS` against a model of the SDIO registers in SIMH (a stub with the same FIFO protocol), an exFAT image | done 2026-12-27 |
| 2 | system volume: the SIMH RT-11 V5.3 disk copied into the volume file, the boot block built by `COPY/BOOT` with the `.DRBOT` of `SD.SYS` | done 2026-12-27 |
| 3 | boot tape `sdboot_nano.lda` (init, record, block 0 to address 0, jump) in SIMH (`tools/simh/boot_test.sh`, a board-like 11/23) | RT-11FB and RT-11SJ boot from the card image; `SHOW DEVICES` lists `SD Resident 177400 200`; a `COPY` writes and `DIFFERENCES` finds none; the test fails when the `SETTBL` rule is switched off (mutation) |
| 4 | the boards (SRAM load of the bitstream, the tape through the reader, `cpu11_mux.py --lda`; the volume `SYS.DSK` and the sector-1 record are written by the owner with `rt11sd_map.py write`, which writes sector 1 only after a confirmation) | below |

**Board runs.** Prompt, `SHOW CONFIGURATION`, `RUN SY:SDSCAN`, `COPY *.* NL:`, `COPY` + `DIFFERENCES/BINARY` of four files to `.TMP` files and back, `DELETE`, `DIRECTORY/FREE`; the same suite for every CPU and board:

| When | Board, CPU | Result |
|------|------------|--------|
| 2026-12-27 | Tang Nano 9K, f11, 22.5 MHz, 64 GB SDXC (exFAT) | the tape prints `NO BOOT RECORD` before the record and `BOOT 0004 2300 5001` after (START LBA 0x42300, 20481 blocks), then `RT-11FB V05.03`; copies and `DIFFERENCES` clean: `SD.SYS` reads and writes, the primary boot and the record work |
| 2026-12-28 | Nano 9K, f11, CMD18 handler | `COPY *.* NL:` (about 4100 blocks) 4.6 s against 6.5 s with CMD17; 859 blocks written at divider 2 (six files) and compared; a 727-block `COPY/CONCATENATE` 4.7 s; a 216-block read and write 1.3 s (the write, one CMD24 per block with the programming time of the card, dominates) |
| 2026-12-28 | Nano 9K, vm2, vm1, lsi, am4, vm3 | all pass; `COPY *.* NL:` of about 4500 blocks 3.6 s (vm2), 5.3 (vm1), 4.8 (lsi), 4.3 (am4), 4.3 s (vm3) |
| 2026-12-28 | Nano 9K, **t11** | **does not boot**: `sdboot` prints the record (the read works at divider 2) and the console stays silent; not investigated (open: whether RT-11 FB needs something the t11 target lacks, e.g. a timer, or the `.DRBOT` / monitor start) |
| 2026-12-28 | Nano 9K, f11, SJ | `COPY/BOOT:SD SY:RT11SJ.SYS SY:` (blocks 0 and 2 .. 5), a new boot by the tape: `RT-11SJ V05.03`, copies clean; `COPY/BOOT:SD SY:RT11FB.SYS SY:` puts FB back. `KMON BOOT SY:RT11SJ.SYS` alone does not work (the boot blocks are those of FB) |
| 2026-12-28 | Nano 9K, f11, `SDSCAN` on the real card | reads the owner's `RT11SDIO.INI` and the exFAT root directory, maps five contiguous volume files (`SD0:` the system volume, `SD1:` .. `SD4:` empty images of 32 MB, clamped to 65535 blocks with the warning) |
| 2026-12-28 | Nano 9K, f11, `FIFOAS` | the handler runs the SD clock at divider 2 and moves a sector with two words per read (assembly flag `SDSWP`): 373 to 519 KB/s raw, needs a `BSWAP` bitstream; the new `SD.SYS` does not run on the old bitstream, the old one runs on the new |
| 2026-12-29 .. 12-31 | QA7 (DDR3) and DE0 (SDRAM) | boots and passes on every CPU but the t11, with the copy engine, at 50 to 125 MHz, 6 of 6 resets: [board-qa7.md](board-qa7.md), [board-de0.md](board-de0.md) |

**Not checked:** the host's view of the card after the writes (no `fsck` of the volume file contents); the t11; **the line clock:** `wb_soc` gives the f11 only the edge `evnt_i` and has no register at 17777546, FB runs the suite, but nothing proves that time-dependent monitor functions (`.TWAIT`, `.MRKT`, the date tick) tick: a `.TWAIT` test is open.
`DUMP` of the monitor sends its output to the line printer unless `/TERMINAL` is given (with `LP` installed and nothing behind it the command waits for ever: the "hang" of the first `DUMP` on the board). The bridge of `cpu11_mux.py` has to be started after the previous one has exited.

5. **Boot ROM entry** (a switch or a second entry point of `wb_bootrom`, section 8.2): not needed for the tape; the code size of the ROM was not examined.

## 9. Host tool and tests

- `tools/rt11sd_map.py` (**done 2026-12-27**, `tools/test_rt11sd_map.py`, 22 tests; standard library only): the same algorithm in Python (reads a card image or device, prints the mapping, checks the contiguity; `make-ini`, and the boot record commands of section 8.3). The tests build exFAT partitions with `mkfs.exfat`, put files in with a builder that does what a host does (entry sets with checksum and name hash, allocation bitmap, FAT chain or `NoFatChain`, scattered clusters, entry sets that cross a cluster boundary, a root directory of several clusters) and run `fsck.exfat` on every image, so the builder is checked by a third party; the reader is checked against the data (the sector it names holds the file's first bytes). Three mutations of the reader were run and each is caught: ignoring `NoFatChain` (11 of 22 tests fail), not checking that a FAT chain is consecutive (3 fail), not clamping to 65535 blocks (1 fails). Not covered: the Linux exfat driver's own allocator (no mount without root here): whether it sets `NoFatChain` for files written by `cp` / `dd` is still unconfirmed, the tool handles both cases. It is the golden reference for `SD_SCAN`: both are run on the same FAT32 images (made with `mkfs.exfat` on a loop file; a fragmented case is made by writing the files in an order that leaves holes, and by deleting one to leave a gap).
- `wb_sdio_tb`: the ERR bit (section 6). `sdirq`: the error path of the ISR on the board.
- Handler: **SIMH run done** (`tools/simh/sd_test.sh`, results in `tools/simh/README.md`: read and write of 64 blocks, EOF, a transfer past the end, `RO`, an unmapped unit, injected errors with retry and with failure, `INITIALIZE` / `COPY` / `DIFFERENCES` on `SD0:`), then the board (not done).
- Cases for `SD_SCAN`: no MBR, FAT32 (refused), 4 KB and 128 KB clusters, `NoFatChain` set and not set, fragmented file, valid length below data length, file too large, missing INI, syntax error, long names (several `C1` entries), deleted entries, a root directory that spans several clusters.

## 10. Work packages

| # | Package | Needs |
|---|---------|-------|
| 0 | **Write test** (`lib/soc/tst/sdwr.s`, `build_sdwr.sh`; done on all seven CPUs): a tape that writes sectors with CMD24 and reads them back, and checks the busy phase and INT timing | **a scratch area of the card only: the user's card holds their data, write only to a sector range they name** |
| 1 | ERR in the CSR: `sdspi` `o_err` (merged, PR #1, `4e5858d`), `wb_sdio`, `wb_sdio_tb` and the `sdirq` case (merged, #46): **done, simulation and all seven CPUs on the board** | nothing |
| 2 | `tools/rt11sd_map.py` and exFAT test images: **done** (22 tests, `fsck.exfat` clean) | none |
| 3 | `SD.SYS` in SIMH with a register model: **done on the model** (`rt11/SD.MAC`, `rt11/README.md`; model in the fork branch `feat/pdp11-sdio-model`, `tools/simh/README.md`) **and on the boards** (section 8.4: Tang Nano 9K, QA7, DE0, with `.DRBOT`; no `.DRSET` / XM) | the RT-11 handler macros (skill `rt11-prog`), a SIMH with the model |
| 4 | `SD_SCAN.SAV` (`rt11/SDSCAN.MAC`, program `SDSCAN`: **done on the model**, 18 cases equal to `rt11sd_map.py`, `tools/simh/scan_cases.py` (including a contiguous file with a FAT chain and no `NoFatChain`, a size that is not a multiple of 512, and `ValidDataLength` below `DataLength`); **run on the boards with real 64 GB cards**: every RT-11 suite starts with `RUN SY:SDSCAN`) | package 2 for the reference |
| 5 | Boot record tool (`rt11sd_map.py write`, **done**), `.DRBOT` of `SD.SYS` and the handler's boot unit (**done in SIMH**), boot tape `sdboot.s` (**done in SIMH**), the board runs (**done**, item 4 of section 8.4: Nano 9K, QA7, DE0), boot ROM entry (not started) (section 8) | package 2; **the card's sector 1 is written: ask the owner before the first write** |

## 11. References (DEC and repository)

- *RT-11 Programmer's Reference Manual*, AA-H378C-TC (V5.1, July 1984): §2.20 `.DRAST`, §2.21 `.DRBEG`, §2.22 `.DRBOT`, §2.23 `.DRDEF` (the `size` argument: for a variable-size device the smallest volume), §2.24 `.DREND`, §2.25 `.DRFIN`, §2.35 `.FORK`, §2.88 `.SPFUN`, §2.82 `.SERR` and §2.42 `.HERR/.SERR`; channel and error byte rules in the concepts chapter (ERRBYT at 52).
- *RT-11 Software Support Manual* (the chapter on writing device handlers: queue element layout `Q$BLKN Q$FUNC Q$UNIT Q$BUFF Q$WCNT`, `.DRSET` options, installation code, `.DRPTR`/`.DREST` of V5.3; **the order number was not checked here**).
- *RT-11 Volume and File Formats Manual*, AA-PD6PA-TC (Aug 1991): directory and volume layout of RT-11, the format of the volume files stored on the card (`RT11A.DSK` is an ordinary RT-11 volume image).
- *RT-11 System Utilities Manual*, AA-M239B-TC: `LD` (logical disks: the model for a container-mapped unit), `INSTALL`/`LOAD`/`SET`, `DUP`/`INIT` for a new volume.
- Examples in the skill `rt11-prog`: `RK.MAC` (retry loop, `.FORK`, `HDERR$`, `.DRSET`), `NL.MAC` (minimal), `sysmac_v53.mac` (`HDERR$ = 1`, `EOF$ = 020000`, `SPFUN$ = 02000`, `VARSZ$ = 0400`, `FILST$ = 0100000`).
- Microsoft *exFAT file system specification* (main boot sector, directory entry sets `85`/`C0`/`C1`, `NoFatChain`, `ValidDataLength`; **not in the repository; the offsets above were verified by `SDSCAN` and `rt11sd_map.py` on the real exFAT cards of the boards (the Nano 9K, the QA7, the DE0), not by the specification**), SD Physical Layer Simplified Specification (CMD17/24, SDHC block addressing).
- Repository: [sdcard.md](sdcard.md) (controller, CSR, interrupt, the error path as an idea), `lib/wb_sdio/rtl/wb_sdio.v`, `lib/soc/tst/sdtest.s` (card initialisation and block read in MACRO-11), [bootrom.md](bootrom.md).

## 12. Advisor review

Review by the advisor model of the first draft, 2026-12-27. Status of each point:

| # | Finding | State |
|---|---------|-------|
| 1 | Mermaid: `;`, quotes and `<` in labels break the parser (rendered later, see the state) | fixed; **all four diagrams render** with `mermaidx` 2026-12-27 (the `mmdc` 0.7.0 package could not load its Mermaid.js in QuickJS: `SyntaxError: invalid property name`, so GitHub's own renderer was not run; sequence and error flowchart were checked as images) |
| 2 | An exact 32 MiB file is 65536 blocks | fixed: clamp to 65535 with a warning (section 3) |
| 3 | Stale INT from the polled init interrupts at once when IE is set | fixed in section 5.2 (`MOV #0300` before the command) |
| 4 | Write path missing; CMD24 never run on the board | described; INT comes once, at the release of the card (checked in simulation and on the board, vm1); CMD24 and read-back ran on all seven CPUs (`sdwr.s`, sectors 16384 .. 16387: free zero sectors inside partition 1 of the current FAT12 card, restored; the card has to be re-partitioned with an exFAT first partition before `SD_SCAN` is tested on it, see section 8.3) |
| 5 | ERR export condition; octal and hex mixed | fixed in section 6: bit 15 is exported (a superset of the gate by `w_boot_err` only, unused here); the simulation uses the ACMD41 latch, the board tape a CMD13 to the RCA 0 (timeout) |
| 6 | `.SPFUN` dispatch order, custom codes, no raw write | fixed in section 5.2; **open**: how DUP/DIR get the size of a variable-size unit |
| 7 | `SY:` as an SD unit: `SETTBL` must not change it; boot block LBA | text added; **open**: the boot ROM handover |
| 8 | Home block check `DECRT11A` | added to section 7; offset 0760 unverified |
| 10 | The owner chose **exFAT** instead of FAT32 (2026-12-27): sections 1, 3, 7, 9, 11 rewritten (`NoFatChain`, entry sets, `ValidDataLength`) | done after the review: **the exFAT version is not reviewed by the advisor yet**; offsets are from memory |
| 11 | Boot path: the owner chose the **sector-1 boot record** (2026-12-27): section 8 rewritten (record format, boot sequence, host tool, safety rules); the boot unit entry is filled by the handler from sector 1, nothing is patched | **not reviewed by the advisor**; register handover and `.DRBOT` room open |
| 9 | Docs index, commit hygiene | index entry added; merged |

## 13. Summary

| Question | Answer |
|----------|--------|
| What exists | the handler `SD.SYS` (`rt11/SD.MAC`; FB and SJ, and XM on the SIMH model; reads as CMD18, optional copy engine `SDCPY`, also under XM), the program `SDSCAN` (`rt11/SDSCAN.MAC`), the exFAT reader and the sector-1 boot record of `tools/rt11sd_map.py`, the boot tape `lib/soc/tst/sdboot.s`, the SIMH model of `wb_sdio` |
| Where it runs | RT-11FB boots from the card on the vm1, vm2, vm3, lsi, f11 and am4 of the Tang Nano 9K (PSRAM), the QA7 (DDR3, up to 125 MHz) and the DE0 (SDRAM, up to 110 MHz); RT-11XM on the f11 and the vm3 of the QA7 (2 MB window); the t11 does not boot |
| How a volume is found | `RT11SDIO.INI` maps `SDn` to files of the first exFAT partition; `SDSCAN` checks that each file is contiguous and keeps its start LBA and size; sector 1 holds the boot record |
| Open | the t11, the `.TWAIT` test, the error logger and a removed-card check, XM on the other CPUs, the boot ROM entry |
