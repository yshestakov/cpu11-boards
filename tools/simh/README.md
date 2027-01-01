# SIMH model of `wb_sdio` (tests of the RT-11 handler `SD.SYS` without the board)

SIMH has no device with the register interface of `wb_sdio`, so the model is a new device `SDIO` of the PDP-11 simulator. It lives in the fork
`github.com/yshestakov/simh`, branch `feat/pdp11-sdio-model` (not upstream: `PDP11/pdp11_sdio.c`, a few lines in `pdp11_defs.h`, `pdp11_sys.c` and
the makefile). The distribution package `simh` (V4.0-0) does not have it.

```
git clone git@github.com:yshestakov/simh.git && cd simh && git checkout feat/pdp11-sdio-model
printf 'n\n' | make pdp11 NONETWORK=1 NOVIDEO=1        # "n" to the prompt about optional packages; the binary is BIN/pdp11
```

## What the model does (and what it does not)

- The registers of `wb_sdio` at 17777400 (`CMD`, `ARG`, `FIFOA`, `PHY`, the CSR at +074) with the 16-bit protocol of the board: the low half is latched, the write of the
  high half performs the write; the read of the low half does the read (the FIFO pops). Vector 0200, BR5. The device is disabled by default: `set rk disabled`
  first (RK is at 17777400 too), then `set sdio enabled`, `attach sdio card.img` (the card is a raw image file).
- Commands 0, 8, 55 / ACMD41 (OCR C0FF8000 after three tries), 2 (CID), 3 (RCA 1), 7, 13, 17 (the sector from the image to a 512-byte FIFO), 24 (the sector to the image,
  then the card busy phase). The status words are the ones the board shows (reply type and index, the busy bits, bit 26 echo, card busy bit 20, no-card bit 19, the
  answer / timeout code in bits 17:16, ERR). `sdirq_nano.lda` prints the same lines as on the real board.
- **Interrupt**: like the RTL, the request is the rising edge of `INT & IE`, and it is latched until the vector is taken: clearing `INT` afterwards does not withdraw it,
  an ISR that forgets to clear `INT` gets one interrupt, and clearing `INT` at priority 7 still gives one "spurious" entry later. `INT` comes once per command, for a write at
  the release of the card. `lib/soc/tst/sdint1.s` checks both on the model and on the board (vm1: `ONCE 0001 SPUR 0001 PRE 0000` on both).
- The RESET instruction clears only `INT` and `IE`, as `init_i` does; the controller is reset at power-up only.
- Test hooks (registers, `deposit sdio <name> <n>`, decimal): `FAILN` (the next n data commands, 17 and 24, end with the timeout error), `FAILSKIP` (let n of them pass first),
  `BADCRC` (the next n reads set the transfer error), `NCMD NRD NWR LASTCMD` (counters). `NRD18 NSTOP NMBLK` count the CMD18 / CMD12 commands and the blocks of the streams after the first one; with the environment variable `SDIO_STATS=1` the model prints all counters when it exits (detach).
- **Not modelled**: the clock (`PHY` is stored and ignored), 4-bit mode, CMD18 / CMD25 (multi-block), card removal, the boot-ROM registers. Timing is events, not cycles: a model
  run proves the logic of a driver, not its speed or its margins on the wire.

## Files

| File | Purpose |
|------|---------|
| `bare.ini` | bare-metal run of the `.lda` tapes of `lib/soc/tst`: `pdp11 bare.ini TAPE.lda CARD.img` (PDP-11/73, 256 KB, the tape is loaded and started at 1000) |
| `rt11.ini` | RT-11 V5.3 FB on an RL02 image with the model: run from a directory that has `rt11-work.dsk` and `card.img` |
| `make_card.py` | a card image: MBR, exFAT partition 1 (type 07, sector 2048), contiguous volume files, `RT11SDIO.INI` (uses `mkfs.exfat`, `MKFS_EXFAT`) |
| `sd_test.sh` | builds `rt11/SD.MAC` in RT-11 under the model and runs `rt11/test/SDT.MAC` (`sdt`) or an `INITIALIZE` / `COPY` / `DIFFERENCES` session on `SD0:` (`fs`); `-n` / `-s` / `-x` inject failures |
| (model) | the model needs the register 10 of `wb_sdio` with `BSWAP = 1` (FIFOA with the four bytes reversed; whole words only, the byte selects are not modelled): `case 10` in `sdio_read32` and `sdio_write32` of `PDP11/pdp11_sdio.c`. Committed in the fork (`feat/pdp11-sdio-model`, 012b0d37, 2026-12-28, not pushed by me): `sd_test.sh` and `boot_test.sh` fail with a binary built without it, unless `SD.MAC` is assembled with `SDSWP = 0` |
| (model, CMD18) | FIFO B (registers 3 and 11, `FIFOBS` = byte order of the PDP-11), CMD18 (the first block into FIFO A, a stream is open until CMD12), the data-only command (bits 7:6 = 00, MEM; bit 12 selects FIFO B) for the next blocks, CMD12; a block of a stream arrives with the clock shutdown bit of the PHY register (`0100000`) clear: the transfer error is set (the real controller loses the data). Branch `feat/pdp11-sdio-multi` of the fork (on top of `feat/pdp11-sdio-model`), **not pushed by me**; `sd_test.sh`, `boot_test.sh` and `scan_cases.py` need this binary for the CMD18 handler (`SDSWP = 1`) |
| (model, copy engine) | the copy engine of `wb_sdio` (`COPY = 1`, docs/wb-sdcopy.md): registers 12 .. 14 (`CPADR`, `CPCNT`, `CPCTL` / `CPSTA`) and CSR bit 4 `CPINT`; the copy is an event of a second unit, one double word per `CPDELAY` events; test tape `lib/soc/tst/sdcopy_nano.lda` (`bare.ini`): `A 0000 .. F 0000 PN n OK`; branch `feat/pdp11-sdio-copy` of the fork; hooks `CPFAILN` / `CPFAILSKIP` (the next n copies stop with ERR in the middle), `SDIO_STATS` prints the copy counters; `SDCPY=1 sd_test.sh sdt|fs`, `SDCPY=1 boot_test.sh` and `SDCPY=1 scan_cases.py` assemble `SD.SYS` with the option `SDCPY = 1` |
| `boot_test.sh` | RT-11 V5.3 **boots from the card model** with the tape `lib/soc/tst/sdboot_nano.lda` on a board-like machine (11/23, no disk, only the SDIO model): makes the system volume (`make_card.py --content SYS.DSK=<RT-11 disk image>`, `COPY/BOOT`), writes the boot record into the sector 1 of the image, boots FB, FB without the line clock, SJ, and FB with `RUN SDSCAN` (the boot unit stays); needs `RT11_BASE` as `sd_test.sh` |
| `xm_test.sh` | `SD.SYS` under the **XM monitor** (`RT11XM.SYS` of the distribution disk, an 11/73 with 2 MB): `sdt` (`SDT`, buffers in the static region, the card is checked on the host), `xmt` (`rt11/test/XMT.MAC`: a virtual job whose buffer is a window of extended memory, `.CRRG` / `.CRAW`), `fs` (`INITIALIZE`, `COPY`, `DIFFERENCES`), `boot` (the layout of the owner's card: `SD0` = `SYS.DSK` (FB), `SD1` = `DISK1.DSK` (the XM system, named by the boot record), `SD2` = scratch; RT-11XM boots from the card with the boot tape, `SDSCAN`, `XMT`, `COPY`, `DIFFERENCES`); needs `RT11_BASE`, `MKFS_EXFAT` like `boot_test.sh` and a model with FIFO B and CMD18 (branch `feat/pdp11-sdio-multi`); `SDCPY=1` assembles and links the handler with the copy engine, but the model has none, so the tests fail at run time: the board runs it (docs/rt11_sd.md 5.4) |
| `scan_cases.py` | `SDSCAN.SAV` (`rt11/SDSCAN.MAC`) against `tools/rt11sd_map.py` on 18 cards (cluster sizes, a FAT chain without `NoFatChain`, a size that is not a multiple of 512, `ValidDataLength` below `DataLength`, comments and `,RO`, fragmented, missing file, clamp at 65535, 60 files, no INI, syntax, duplicate, long name, GPT, type 0C, not exFAT): the mappings must be equal (the warnings about the clamp, the partition type, the partial block and the valid length are compared as tokens, their wording differs); a refusal must agree on the INI line and must not load the table. `sd_test.sh scan` runs one card |
| `verify_sdt.py` | checks the card image after `SDT`: the data of the blocks written, and that no other block changed |

`sd_test.sh` needs an RT-11 V5.3 FB RL02 image that has been through its first-boot dialogue (`RT11_BASE`) and the scripts `rt11fs.py` and `rt11_do.py` of the skill `simh-pdp11`
(`RT11_SCRIPTS`); neither is in this repository (the RT-11 image is DEC's).

## Results (2026-12-27, model of commit `3af6a650`)

- Bare metal on the model: `sdtest`, `sdirq`, `sdpart`, `sdwr` (the card image is unchanged after its restore), `sdint1`.
- `SD.SYS`: `SDT` passes (SETTBL, sizes, 64 blocks written and read back in four requests, a partial block with the zero fill, EOF, a transfer past the end, two units, an
  unmapped unit, a read-only unit, LASTST); the card image is verified on the host; `fs`: `INITIALIZE SD0:` (DUP asks the size with `.SPFUN 373`: 2034 free blocks of 2048),
  `COPY` in and out, `DIFFERENCES` finds nothing, `DELETE`; the volume is readable on the host by `rt11fs.py ls / get`.
- Injected errors: `-n 3` the read of the first block succeeds on the fourth try, `-n 4` ends with a hard error; `-n 1 -s 5` a write in the middle of a transfer succeeds on the
  retry, `-n 2 -s 5` and `-n 3 -s 40` end with a hard error and the blocks before the failing one stay written; `-x 'deposit sdio badcrc 3'` / `4` the same for the transfer error.
