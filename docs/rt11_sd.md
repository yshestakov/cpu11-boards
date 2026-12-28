# RT-11 volumes on the SD card of the Tang Nano 9K (design)

Status: **design; only the ERR bit of the CSR (decision 1) is implemented** (2026-12-27). Written with the owner's decisions of the same day; reviewed by the advisor model (section 12).
What exists today: the controller bridge `lib/wb_sdio` with its CSR (INT / IE at 17777474), the interrupt (vector 0200, BR5) and five test tapes
(`lib/soc/tst/sd*.s`), see [sdcard.md](sdcard.md). What this document adds: an RT-11 device handler `SD.SYS` and a program `SD_SCAN.SAV`
that maps RT-11 volumes, stored as **contiguous files on the first exFAT partition** of the card, to the units `SD0:` .. `SD7:`.

## 1. Decisions of the owner

| # | Decision |
|---|----------|
| 1 | Add the controller error bit **ERR** to the CSR of `wb_sdio` (**done**, merged: `sdspi` PR #1, this repository #46) |
| 2 | Data moves by **programmed I/O** (the FIFO window), no DMA: `wb_soc` has no DMA controller |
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

### 8.4 Order of work

1. **SIMH first** (done for the handler, 2026-12-27): develop the handler against a model of the SDIO registers (a stub with the same FIFO protocol) and an exFAT image; `SD_SCAN` is tested with a sector source on an RT-11 file.
2. **System volume from SIMH** (**done**, 2026-12-27): an RT-11 V5.3 image (the SIMH system disk) copied into the volume file; the boot block built with the `.DRBOT` of `SD.SYS` by `COPY/BOOT`.
3. **Boot tape in SIMH** (**done**, 2026-12-27, `tools/simh/boot_test.sh`): the machine is board-like (11/23, no disk but the SDIO model), the tape `sdboot_nano.lda` (init, record, block 0 to address 0, jump) boots **RT-11FB V05.03** and **RT-11SJ V05.03** from the card image: banner, `STARTF.COM`, `SHOW DEVICES` lists `SD Resident 177400 200`, `DIRECTORY SY:` reads the card, a `COPY` in the booted system writes it and `DIFFERENCES` finds none; the FB monitor also boots with the line clock disabled; `RUN SDSCAN` in the booted system keeps the boot unit. The test fails when the `SETTBL` rule is switched off (checked by a mutation). SJ is the first run of `SD.SYS` under SJ. The same on the board: item 4.
4. **The board** (**done on the f11**, 2026-12-27; SRAM load of the bitstream, the card's data safe): the tape `sdboot_nano.lda` through the reader (`cpu11_mux.py --lda`), no change of the boot ROM; the sector-1 record and a volume file on the card are needed: the host tool writes sector 1 only, after the confirmation. The f11 target `f11_psram_sd_rom_22_5` fits (built and run with the SD tapes).

   **Result on the Tang Nano 9K, f11, 22.5 MHz, 64 GB SDXC card (exFAT):** the owner copied `SYS.DSK` (10,486,272 bytes, 20481 blocks: the RT-11 V5.3 volume of `boot_test.sh` with `SD.SYS`, `SDSCAN.SAV` and the FB bootstrap; `RK`, `DM`, `RF` deleted) into the root of the card and checked it with `rt11sd_map.py scan`; the owner wrote the record with `rt11sd_map.py write --volume SYS.DSK /dev/sdb` (sector 1 only, read back ok). The tape printed `NO BOOT RECORD` before the record (a read only run) and after it:

   ```
   SD boot
   CID FE34 3253 4400 0000 2000 0002 5201 A5E7
   RCA 0001  OCR C0FF 8000
   BOOT 0004  2300  5001
   RT-11FB  V05.03
   .TYPE V5USER.TXT        (STARTF.COM)
   .
   ```

   START is LBA 0x42300, SIZE 20481 blocks (0x5001). Commands typed at the prompt through the console channel `ch0` of `cpu11_mux.py`: `DIRECTORY/BRIEF SY:*.COM` (10 files, as in SIMH), `SHOW DEVICES` (`SD Resident 177400 200`; `RK`, `DM`, `RF` not listed; `LP` installed, which the SIMH machine did not have), `COPY SY:V5USER.TXT SY:X.TMP` and `COPY SY:SD.SYS SY:X2.TMP` each followed by `DIFFERENCES` (no differences), then `UNPROTECT` and `DELETE` (free blocks 15351 again). So **`SD.SYS` reads and writes on the board** (polled command path of the handler, interrupts, the 22.5 MHz clock) and the boot tape, the primary boot and the boot record work there.

   **`SD.SYS` with CMD18 on the board** (2026-12-28, f11, 22.5 MHz, `f11_psram_sd_rom_22_5` with `BSWAP`, SRAM load; the volume with the CMD18 handler copied by the owner, sector 1 not rewritten: START stayed 00042300): boot from the card, `DIRECTORY` (203 files, 15350 free blocks: `SD.SYS` is one block larger than before), `SHOW DEVICES` (`SD Resident 177400`), `RUN SY:SDSCAN` (5 units), `COPY` + `DIFFERENCES/BINARY` of `SYSMAC.SML` (60 blocks), `HELP.SAV` (132) and `SD.SYS` (6): no differences. `COPY SY:*.* NL:` (147 files, about 4100 blocks; PIP skips the `.SYS` files) took 4.6 s, about 458 KB/s end to end; the same command took 6.5 s with the CMD17 handler (about 325 KB/s). The comparison reads through the same CMD18 path, so it is not an independent proof of the data: that is the SIMH card-image check and the `CHK 0000` of the tape `sdstream` (docs/sdcard.md). The `.TMP` copies were deleted.

   **Large writes at divider 2 on the board** (2026-12-28, f11, same volume): `COPY` of `KMOVLY.MAC` (216 blocks), `SYSGEN.COM` (230), `RMONFB.MAC` (149), `HELP.SAV` (132), `TRANSF.TSK` (76) and `MDUP.MM` (56) to `.TMP` files, 859 blocks written with CMD24 at divider 2, each followed by `DIFFERENCES/BINARY` against the original, which was never written: no differences. `COPY/CONCATENATE` of four of them into `BIG.TMP` (727 blocks, read and write) took 4.7 s, and `COPY BIG.TMP BIG2.TMP` plus `DIFFERENCES/BINARY` was clean (3.0 s for the copy). A 216-block `COPY` (read and write) takes 1.3 s: the write, one CMD24 per block with the card's programming time, dominates. All `.TMP` files were deleted, free blocks back to 15350. This is a check through the controller, not a host check of the card contents (`fsck` of the volume was not run).

   **The same on the vm2** (2026-12-28, `vm2_psram_sd_rom_22_5` with `BSWAP`, SRAM load): boot from the card, `SHOW DEVICES` (`SD Resident 177400`; `VM` is not installed here, it was on the f11: not investigated), `SDSCAN` (5 units), `COPY` + `DIFFERENCES/BINARY` of `SYSMAC.SML`, `HELP.SAV`, `KMOVLY.MAC`, `SYSGEN.COM`: no differences; `COPY *.* NL:` (about 4500 blocks including the four `.TMP` copies) 3.6 s, about 640 KB/s end to end (f11: 4.6 s for about 4100 blocks). `.TMP` files deleted.

   **The other CPUs** (2026-12-28, `<cpu>_psram_sd_rom_22_5` with `BSWAP`, SRAM loads, FB, the same commands as on the vm2): **vm1, lsi, am4 and vm3 pass**: boot from the card, `SD` resident, `SDSCAN` 5 units, `COPY` + `DIFFERENCES/BINARY` of `SYSMAC.SML`, `HELP.SAV`, `KMOVLY.MAC` (written at divider 2) and `SYSGEN.COM` without differences, `COPY *.* NL:` of about 4500 blocks in 5.3 s (vm1), 4.8 s (lsi), 4.3 s (am4), 4.3 s (vm3) (vm2 3.6 s; the f11 4.6 s for fewer blocks), `.TMP` files deleted, 15350 free blocks. **The t11 does not boot**: `sdboot` prints `BOOT 0004 2300 5001` (the boot record and block 0 are read at divider 2: the tape `sdtiming` on the t11 gives `CHK 0000` at divider 2) and then the console stays silent (no monitor prompt, no echo). Not investigated (no `wb_dbg` in these targets); open: whether RT-11 FB needs something the t11 target does not have (the t11 has no timer, see AGENTS.md), or the `.DRBOT` / monitor start. The first bridge after a load sometimes shows nothing at all (known), so each CPU was run until a prompt came.

   **SJ on the board** (2026-12-28, f11, with the owner's go-ahead to rewrite the boot blocks of the volume): `KMON BOOT SY:RT11SJ.SYS` does not work (`?BOOT-U- Monitor file not found`, then ODT: the bootstrap of the volume is that of `RT11FB.SYS`). `COPY/BOOT:SD SY:RT11SJ.SYS SY:` (blocks 0 and 2 .. 5 of `SYS.DSK`) and a new boot by the tape: `SHOW CONFIGURATION` says `RT-11SJ V05.03`, `Booted from SD0:RT11SJ`, `SD` resident, `SDSCAN` loads its 5 units, `COPY` + `DIFFERENCES/BINARY` of `SYSMAC.SML` (60 blocks) and `KMOVLY.MAC` (216): no differences, `COPY *.MAC NL:` runs, `.TMP` files deleted. Then `COPY/BOOT:SD SY:RT11FB.SYS SY:` from the SJ and a new boot: `RT-11FB V05.03`, `Booted from SD0:RT11FB`: the volume is as before. The line clock was not tested (SJ without it ran the commands above).

   **SDSCAN on the real card** (2026-12-28, f11): `RUN SY:SDSCAN` read the owner's `RT11SDIO.INI` and the exFAT root directory of the card: `SD0: SYS.DSK LBA 00042300 20481 blocks` and `SD1` .. `SD4` = `DISK1.DSK` .. `DISK4.DSK` (32 MB each, LBA 00002300, 00012300, 00022300, 00032300, clamped to 65535 blocks with the warning, "block 1 has no DECRT11A" for the empty images). `SDSCAN` accepted all five files as contiguous (whether the Linux driver set `NoFatChain` for them, or wrote a contiguous FAT chain, was not looked at). `DIRECTORY SD1:` gives `?DIR-F-Invalid directory` (empty image, expected) and `DUMP/TERMINAL/NOASCII/START:0/END:0 SD1:` (and `SD4:`) shows block 0 as zeros. The same session also ran on the bitstream with `BSWAP` with the old `SD.SYS` (`DIRECTORY`, `SDSCAN`): the old handler works on the new bitstream.

   **Not checked:** the t11 (does not boot, see above), the host's view of the card after the writes (no `fsck` of `SYS.DSK`'s contents). **The line clock:** `wb_soc` gives the f11 only the edge `evnt_i` (`i50Hz & ena_timer`, latched by `f11_wb`) and has no register at 17777546; FB booted and ran the commands above, but nothing here proves that time-dependent monitor functions (`.TWAIT`, `.MRKT`, the date tick) tick: a `.TWAIT` test is open. The bridge of `cpu11_mux.py` has to be started after the previous one has exited (the port stays busy: the new bridge dies at once).

   **Speed (2026-12-28):** the handler now runs the SD clock at divider 2 and reads / writes the FIFO through `FIFOAS` (register 10 of `wb_sdio` with `BSWAP = 1`, byte order of the PDP-11, no `SWAB`; assembly flag `SDSWP` in `SD.MAC`, 0 gives the old `FIFOA` code); a whole sector is moved by a fast loop of two words per read. This needs the bitstream with `BSWAP` (`f11_psram_sd_rom_22_5` was rebuilt and tested with the timing tape: 373 -> 519 KB/s raw, docs/sdcard.md). The SIMH model has register 10 (`tools/simh/boot_test.sh`, `sd_test.sh`, `scan_cases.py` pass with `SDSWP = 1`; `sdt` also with 0). The volume file with this `SD.SYS` has to be copied to the card again (the old `SD.SYS` runs on the new bitstream, the new `SD.SYS` does not run on the old one); the boot tape reads with `FIFOA` and does not care. `DUMP` of the monitor sends its output to the line printer unless `/TERMINAL` is given (with `LP` installed and nothing behind it the command waits for ever: that was the "hang" of the first `DUMP` on the board).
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
| 3 | `SD.SYS` in SIMH with a register model: **done on the model** (`rt11/SD.MAC`, `rt11/README.md`; model in the fork branch `feat/pdp11-sdio-model`, `tools/simh/README.md`); not yet run on the board, no `.DRSET` / `.DRBOT` / XM | the RT-11 handler macros (skill `rt11-prog`), a SIMH with the model |
| 4 | `SD_SCAN.SAV` (`rt11/SDSCAN.MAC`, program `SDSCAN`: **done on the model**, 18 cases equal to `rt11sd_map.py`, `tools/simh/scan_cases.py` (including a contiguous file with a FAT chain and no `NoFatChain`, a size that is not a multiple of 512, and `ValidDataLength` below `DataLength`); **not run on the board or on a real card**) | package 2 for the reference |
| 5 | Boot record tool (`rt11sd_map.py write`, **done**), `.DRBOT` of `SD.SYS` and the handler's boot unit (**done in SIMH**), boot tape `sdboot.s` (**done in SIMH**), the board run (**done on the f11**, item 4 of section 8.4), boot ROM entry (not started) (section 8) | package 2; **the card's sector 1 is written: ask the owner before the first write** |

## 11. References (DEC and repository)

- *RT-11 Programmer's Reference Manual*, AA-H378C-TC (V5.1, July 1984): §2.20 `.DRAST`, §2.21 `.DRBEG`, §2.22 `.DRBOT`, §2.23 `.DRDEF` (the `size` argument: for a variable-size device the smallest volume), §2.24 `.DREND`, §2.25 `.DRFIN`, §2.35 `.FORK`, §2.88 `.SPFUN`, §2.82 `.SERR` and §2.42 `.HERR/.SERR`; channel and error byte rules in the concepts chapter (ERRBYT at 52).
- *RT-11 Software Support Manual* (the chapter on writing device handlers: queue element layout `Q$BLKN Q$FUNC Q$UNIT Q$BUFF Q$WCNT`, `.DRSET` options, installation code, `.DRPTR`/`.DREST` of V5.3; **the order number was not checked here**).
- *RT-11 Volume and File Formats Manual*, AA-PD6PA-TC (Aug 1991): directory and volume layout of RT-11, the format of the volume files stored on the card (`RT11A.DSK` is an ordinary RT-11 volume image).
- *RT-11 System Utilities Manual*, AA-M239B-TC: `LD` (logical disks: the model for a container-mapped unit), `INSTALL`/`LOAD`/`SET`, `DUP`/`INIT` for a new volume.
- Examples in the skill `rt11-prog`: `RK.MAC` (retry loop, `.FORK`, `HDERR$`, `.DRSET`), `NL.MAC` (minimal), `sysmac_v53.mac` (`HDERR$ = 1`, `EOF$ = 020000`, `SPFUN$ = 02000`, `VARSZ$ = 0400`, `FILST$ = 0100000`).
- Microsoft *exFAT file system specification* (main boot sector, directory entry sets `85`/`C0`/`C1`, `NoFatChain`, `ValidDataLength`; **not in the repository, offsets above are from memory: verify**), SD Physical Layer Simplified Specification (CMD17/24, SDHC block addressing).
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
| 9 | Docs index, commit hygiene | index entry added; the design is committed on `feat/rt11sd` (pushed, PR pending) |
