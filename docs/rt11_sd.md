# RT-11 volumes on the SD card of the Tang Nano 9K (design)

Status: **design, nothing implemented** (2026-12-27). Written with the owner's decisions of the same day; reviewed by the advisor model (section 12).
What exists today: the controller bridge `lib/wb_sdio` with its CSR (INT / IE at 17777474), the interrupt (vector 0200, BR5) and five test tapes
(`lib/soc/tst/sd*.s`), see [sdcard.md](sdcard.md). What this document adds: an RT-11 device handler `SD.SYS` and a program `SD_SCAN.SAV`
that maps RT-11 volumes, stored as **contiguous files on the first FAT32 partition** of the card, to the units `SD0:` .. `SD7:`.

## 1. Decisions of the owner

| # | Decision |
|---|----------|
| 1 | Add the controller error bit **ERR** to the CSR of `wb_sdio` |
| 2 | Data moves by **programmed I/O** (the FIFO window), no DMA: `wb_soc` has no DMA controller |
| 3 | A volume is a **file on the first FAT32 partition**. A text file `RT11SDIO.INI` maps the unit names `SDn` to the volume files. `SD_SCAN.SAV` opens FAT32, reads the INI file, follows the cluster chain of each file; **fragmented file: report and do not map; contiguous file: keep the start LBA and the size**. The mapping lives in the memory of the handler |

## 2. Overview

```mermaid
flowchart LR
  subgraph HOST[Host PC, card prepared once]
    H1[mkfs.vfat -F 32, partition 1]
    H2[RT11A.DSK, WORK.DSK ... copied first, contiguous]
    H3[RT11SDIO.INI]
  end
  subgraph CARD[SD card]
    C1[MBR] --> C2[FAT32 partition 1]
    C2 --> C3[FAT, root directory]
    C2 --> C4[RT11SDIO.INI]
    C2 --> C5[volume files: contiguous clusters]
  end
  subgraph RT[RT-11 on the PDP-11, Nano 9K]
    P[program: .READW .WRITW .SPFUN]
    M[monitor: queue element]
    D[SD.SYS handler: unit table LBA, size, flags]
    S[SD_SCAN.SAV: FAT32 reader and INI parser]
    X[wb_sdio 17777400, CSR 17777474, vector 0200 BR5]
  end
  HOST --> CARD
  P --> M --> D --> X --> CARD
  S -- ".SPFUN: raw sector read, load table" --> D
```

Block `N` of unit `SDn:` is the sector `START(n) + N` of the card (a RT-11 block is 512 bytes, as an SD sector; the card is SDHC/SDXC,
so the sector number is the block address). The handler does not know FAT32; `SD_SCAN` does not touch the volume contents.

## 3. Prerequisites and limits (read this before preparing a card)

- **FAT32, not exFAT.** A 64 GB SDXC card is delivered formatted exFAT: reformat it (`mkfs.vfat -F 32`; many tools refuse FAT32 above 32 GB, `mkfs.vfat` does not).
- Sector size 512; partition 1 of an MBR (type 0B or 0C); a "superfloppy" (BPB in sector 0) is accepted too. GPT and exFAT: refused with a message.
- Root directory only, **8.3 names** (long-name entries are skipped), no sub-directories in the first version.
- A RT-11 volume has at most **65535 blocks** (block numbers are 16-bit). A file of 65536 blocks or more (an exact 32 MiB image is 65536) is **mapped with its first 65535 blocks and a warning** that names the size; the tail stays unreachable from RT-11. An empty file is not mapped.
- Up to 8 units (`SD0` .. `SD7`).
- **Contiguous creation.** Copy the volume files first onto a freshly formatted partition, one after the other, with `dd` or `cp`, never grow or rewrite them
  afterwards (a rewrite by a host may move clusters). `SD_SCAN` and the host tool `tools/rt11sd_map.py` (section 9) check it; the check is the only guard.
- The host must not have the card mounted while RT-11 runs. RT-11 never changes the FAT or the directory; it writes only inside the volume files, so the file system stays valid.
- The mapping is **volatile**: after a reset of the handler (reboot) `SD_SCAN` runs again (`STARTUP.COM`). If the card is changed or a file is moved on a host, run `SD_SCAN` again.

## 4. `RT11SDIO.INI`

```
; comment line
SD0=RT11A.DSK
SD1=WORK.DSK
SD2=ARCHIVE.DSK,RO
```

One line per unit; names are case-insensitive; `,RO` makes the unit read-only (the handler refuses writes: `HDERR$`). Empty lines and `;` lines are ignored. A unit that is not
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
- **Write path (CMD24).** The handler copies the 256 words **into the FIFO first**, at initiation (fork level), then issues CMD24; the interrupt means "done". *Open check:* whether INT comes after the card's busy phase (CMD bit 20, card busy) or the next command must wait for it; read `sdwb`/`sdcmd` and test on the board. **Writes through `wb_sdio` have never run on the board**: no tape of `lib/soc/tst/` issues CMD24, so work package 1 is a write test (section 10) before any handler.
- **One command per 512-byte block** (CMD17 / CMD24); `wcnt` > 256 words loops. Multi-block commands (CMD18 / CMD25) are an optimisation for later; the transfer is the same programmed I/O.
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

## 6. The CSR bit ERR (change in `wb_sdio`, decision 1)

| Bit | Name | Access | Meaning |
|-----|------|--------|---------|
| 7 | INT | read, write 1 clears | interrupt request (unchanged) |
| 6 | IE | read / write | interrupt enable (unchanged) |
| 5 | **ERR** | **read only** | **level of bit 15 of the CMD word**; writes are ignored |

- Why it helps: the ISR learns "done" or "error" from one 16-bit read; the 32-bit CMD read (two bus cycles and the high-word latch) is needed only on errors.
- Why a mirror and not a sticky bit of our own: the controller's own ERR is exactly the condition that blocks new commands; it is cleared by the CMD write, so the two cannot disagree.
- **Implementation.** The bridge cannot see the CMD word, it only forwards reads. `sdwb.v` holds the summary as `w_cmd_word[ERR_BIT]` (line ~3524); expose it as a new output `o_err` of `sdwb` and `sdio_top`. **The exact condition is the one that blocks commands, `dma_error | r_cmd_err | r_transfer_err` (`sdwb.v` ~413): export that, or first prove that `w_cmd_word[15]` equals it** (not yet checked). That is a change of **`deps/sdspi`, the owner's fork (`yshestakov/sdspi`, branch `fusesoc`)**, two to four lines plus the port in the `sdio` core wrapper, then `lib/wb_sdio` reads it into the CSR word. `wb_sdio_tb` gets a check: a command in a state that fails (CMD17 before the card is initialised: timeout) sets ERR, the CSR read shows 0240 octal (INT + ERR, IE off; sdirq prints it in hex as `00A0`) and ERR drops after the clear.
- The test tape `sdirq` gets the error case; the board run follows the rule of docs/sdcard.md (SRAM loads only).

## 7. `SD_SCAN.SAV`

A plain MACRO-11 program (RT-11 SJ/FB), about 500 lines. It reads sectors through `.SPFUN RAWRD` of `SD:` (the handler is loaded first), so the 32-bit LBA exists only inside the handler and the program.

```mermaid
flowchart TD
  A[start: .FETCH or check SD loaded, .LOOKUP SD channel] --> B[sector 0: MBR 55AA?]
  B -- FAT32 boot sector --> D
  B --> C[partition 1: type 0B or 0C, start LBA at offset 1C6]
  C --> D[BPB: 512 B per sector, sectors per cluster, reserved, FAT count, FAT size, root cluster, FAT32 string]
  D -- not FAT32 --> X1[print: not FAT32 - exFAT - and stop]
  D --> E[data start = part + reserved + nfats * fatsize]
  E --> F[find RT11SDIO.INI in the root cluster chain]
  F -- missing --> X2[print and stop]
  F --> G[read the file, parse lines, check names]
  G -- syntax error --> X3[print line number, stop, table unchanged]
  G --> H[for each unit: find its file in the root directory]
  H --> I[walk the cluster chain in the FAT: next = cluster + 1 and end of chain at the right count]
  I -- not contiguous --> J[print: SDn file is fragmented, not mapped]
  I -- contiguous --> K[START = data start + cluster - 2 times sectors per cluster, SIZE = bytes / 512 clamped to 65535 with a warning]
  K -- zero blocks --> J2[print and skip]
  K --> L[table entry]
  J --> M
  J2 --> M
  L --> M[next unit]
  M --> N{all done?}
  N -- no --> H
  N -- yes --> O[.SPFUN SETTBL, print the table: unit, file, start LBA, blocks]
```

Details that matter:

- FAT32 entries are 28 bits (`AND 0FFFFFFF`); end of chain is `>= 0FFFFFF8`. Directory entry (32 bytes): name 0..10, attribute 11 (skip `0F` long-name and `08` volume label, `E5` deleted, `00` end), first cluster high word at 20, low at 26, size at 28.
- Contiguous means: the chain has `ceil(size / cluster bytes)` clusters and each one is the previous `+ 1`. The number of FAT sectors read is small (a 32 MB file on 32 KB clusters is 1024 entries = 8 FAT sectors).
- 32-bit arithmetic on the PDP-11 is `ADD` / `ADC` pairs; sectors per cluster is a power of two, so the multiplication is a shift.
- The program prints one line per unit, e.g. `SD0: RT11A.DSK  LBA 00004000  32768 blocks`, or the reason it is not mapped. Exit status: an error message (`.PRINT`, ASCIZ) and a hard exit if anything went wrong; `STARTUP.COM` can show it.
- A check, not a requirement: `SD_SCAN` reads block 1 (the home block) of each mapped file and looks for the system identification `DECRT11A` (believed at byte offset 0760: verify in the Volume and File Formats Manual). If absent it **warns but maps the unit** (a new image needs `INIT` first).
- Memory: two 512-byte buffers (data, FAT) and the table: a few KB.

```
INSTALL SD
LOAD SD
RUN SD_SCAN
```

## 8. Where RT-11 itself comes from (open, not designed in detail)

The handler and `SD_SCAN` need a running RT-11, and the board has no disk yet. Three ways, in increasing effort:

1. **SIMH first**: develop the handler against a model of the SDIO registers (a small simulator extension or a stub with the same FIFO protocol) and a FAT32 image; the logic of `SD_SCAN` is tested with a sector source on a RT-11 file.
2. **Monitor loaded as LDA/SAV over the paper tape reader** (the path of the `sd*` tapes): RT-11 needs a system device; an `SD0:` system volume can be the boot device of the monitor.
3. **Boot ROM reads the system volume.** The system volume cannot be found by `SD_SCAN` (it runs after the boot). Proposal: a host tool writes the start LBA and size of `SD0` (a 4-word record) into **sector 1 of the card**, which lies in the gap before partition 1 and outside FAT32; a boot ROM routine reads sector 1 and then block 0 of the volume. If `SY:` is an `SD` unit, **`SETTBL` must not change that entry** (`SD_SCAN` compares the scanned file with the boot record and skips or warns on a mismatch). The `.DRBOT` boot block needs the start LBA too: it gets it from the boot ROM in a register (to be defined) or patched in by the host tool. The handler linked into the system volume (`SY:`) gets the same table patched into its image by the host tool (`tools/rt11sd_map.py --patch SD.SYS`). Nothing of this is built.

## 9. Host tool and tests

- `tools/rt11sd_map.py`: the same algorithm in Python (reads a card image or device, prints the mapping, checks the contiguity; `--make-ini`). It is the golden reference for `SD_SCAN`: both are run on the same FAT32 images (made with `mkfs.vfat` on a loop file; a fragmented case is made by writing the files in an order that leaves holes).
- `wb_sdio_tb`: the ERR bit (section 6). `sdirq`: the error path of the ISR on the board.
- Handler: SIMH run (read and write of 64 blocks, a wrong block, `RO`, an unmapped unit, an injected ERR with retry and with failure), then the board.
- Cases for `SD_SCAN`: no MBR, exFAT, 4 KB and 32 KB clusters, fragmented file, file too large, missing INI, syntax error, long names present in the directory, deleted entries, a directory that spans several clusters.

## 10. Work packages

| # | Package | Needs |
|---|---------|-------|
| 0 | **Write test**: a tape that writes sectors with CMD24 and reads them back, and checks the busy phase and INT timing | **a scratch area of the card only: the user's card holds their data, write only to a sector range they name** |
| 1 | ERR in the CSR: `deps/sdspi` port, `wb_sdio`, `wb_sdio_tb`, `sdirq` | decision on the fork change; board load (SRAM) |
| 2 | `tools/rt11sd_map.py` and FAT32 test images | none |
| 3 | `SD.SYS` in SIMH with a register model | the RT-11 handler macros (skill `rt11-prog`), `macro11` |
| 4 | `SD_SCAN.SAV` | package 2 for the reference |
| 5 | RT-11 on the board (section 8) | owner's choice of the boot path |

## 11. References (DEC and repository)

- *RT-11 Programmer's Reference Manual*, AA-H378C-TC (V5.1, July 1984): §2.20 `.DRAST`, §2.21 `.DRBEG`, §2.22 `.DRBOT`, §2.23 `.DRDEF` (the `size` argument: for a variable-size device the smallest volume), §2.24 `.DREND`, §2.25 `.DRFIN`, §2.35 `.FORK`, §2.88 `.SPFUN`, §2.82 `.SERR` and §2.42 `.HERR/.SERR`; channel and error byte rules in the concepts chapter (ERRBYT at 52).
- *RT-11 Software Support Manual* (the chapter on writing device handlers: queue element layout `Q$BLKN Q$FUNC Q$UNIT Q$BUFF Q$WCNT`, `.DRSET` options, installation code, `.DRPTR`/`.DREST` of V5.3; **the order number was not checked here**).
- *RT-11 Volume and File Formats Manual*, AA-PD6PA-TC (Aug 1991): directory and volume layout of RT-11, the format of the volume files stored on the card (`RT11A.DSK` is an ordinary RT-11 volume image).
- *RT-11 System Utilities Manual*, AA-M239B-TC: `LD` (logical disks: the model for a container-mapped unit), `INSTALL`/`LOAD`/`SET`, `DUP`/`INIT` for a new volume.
- Examples in the skill `rt11-prog`: `RK.MAC` (retry loop, `.FORK`, `HDERR$`, `.DRSET`), `NL.MAC` (minimal), `sysmac_v53.mac` (`HDERR$ = 1`, `EOF$ = 020000`, `SPFUN$ = 02000`, `VARSZ$ = 0400`, `FILST$ = 0100000`).
- Microsoft *FAT32 File System Specification* (BPB offsets, cluster arithmetic, directory entry), SD Physical Layer Simplified Specification (CMD17/24, SDHC block addressing).
- Repository: [sdcard.md](sdcard.md) (controller, CSR, interrupt, the error path as an idea), `lib/wb_sdio/rtl/wb_sdio.v`, `lib/soc/tst/sdtest.s` (card initialisation and block read in MACRO-11), [bootrom.md](bootrom.md).

## 12. Advisor review

Review by the advisor model of the first draft, 2026-12-27. Status of each point:

| # | Finding | State |
|---|---------|-------|
| 1 | Mermaid: `;`, quotes and `<` in labels break the parser (rendered later, see the state) | fixed; **all four diagrams render** with `mermaidx` 2026-12-27 (the `mmdc` 0.7.0 package could not load its Mermaid.js in QuickJS: `SyntaxError: invalid property name`, so GitHub's own renderer was not run; sequence and error flowchart were checked as images) |
| 2 | An exact 32 MiB file is 65536 blocks | fixed: clamp to 65535 with a warning (section 3) |
| 3 | Stale INT from the polled init interrupts at once when IE is set | fixed in section 5.2 (`MOV #0300` before the command) |
| 4 | Write path missing; CMD24 never run on the board | described; **open**: INT versus the card busy phase; write test is work package 0 |
| 5 | ERR export condition; octal and hex mixed | fixed in section 6; **open**: prove `w_cmd_word[15]` equals the blocking condition |
| 6 | `.SPFUN` dispatch order, custom codes, no raw write | fixed in section 5.2; **open**: how DUP/DIR get the size of a variable-size unit |
| 7 | `SY:` as an SD unit: `SETTBL` must not change it; boot block LBA | text added; **open**: the boot ROM handover |
| 8 | Home block check `DECRT11A` | added to section 7; offset 0760 unverified |
| 9 | Docs index, commit hygiene | index entry added; nothing committed |
