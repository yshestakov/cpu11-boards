# RT-11 handler `SD.SYS` for the SD card volumes (work package 3 of docs/rt11_sd.md)

`SD.MAC` is the MACRO-11 source (RT-11 V5.3; tested under the FB monitor on the model and the boards, under the **XM monitor on the model** (below), SJ run on the model and the f11 board). Build and install inside RT-11:

```
.MACRO SD
.LINK/EXECUTE:SD.SYS SD
.INSTALL SD
.LOAD SD            (required: the unit table lives in the loaded copy)
```

| What | State |
|------|-------|
| Reads and writes, 8 units, programmed I/O through the FIFO, one command per 512 bytes, interrupt-driven (vector 200, BR5), the copy at fork level | done, run on the SIMH model of `wb_sdio` |
| Special functions `373` (size), `200` SETTBL, `201` GETTBL, `202` SETHI, `203` RAWRD, `204` LASTST | done, run on the model (373 is what `INITIALIZE` / `DIRECTORY` use) |
| Errors: hard error and `EOF$`, retries (3 for a read, 1 for a write, per sector), read-only and unmapped units | done, run on the model with injected failures |
| Card initialisation at the first request (polled, at fork level) | done on the model; **the same sequence as `sdtest.s`, but the handler itself has not been run on the board** |
| `.DRBOT` (the primary boot of the SD volume) and the boot unit of SD0: from the record in sector 1 | done, run on the model: RT-11FB and RT-11SJ V05.03 boot from the card image with `lib/soc/tst/sdboot.s` (`tools/simh/boot_test.sh`); run on the board too (f11, 2026-12-27: boots RT-11FB, DIRECTORY, SHOW DEVICES, COPY / DIFFERENCES / DELETE work; docs/rt11_sd.md section 8.4) |
| `.DRSET` options (CSR, vector) | not done |
| The XM monitor (`MMG$T = 1`): the user buffer through `$GTBYT` / `$PTWRD`, a sector buffer `HBUF` in the handler | done, run on the SIMH model (11/73, 2 MB): `SDT`, a virtual job with the buffer in a window of extended memory, `INITIALIZE` / `COPY` / `DIFFERENCES`, RT-11XM boots from the card (`tools/simh/xm_test.sh`); **not run on a board**; not with `SDCPY` |
| `SDSCAN.SAV` (`SD_SCAN` of docs/rt11_sd.md: an RT-11 name has no underscore; `SDSCAN.MAC`, loads the table from `RT11SDIO.INI`) | done, run on the model: 18 cases against `tools/rt11sd_map.py` (`tools/simh/scan_cases.py`); not run on the board or on a real card |

**The XM monitor.** The handler file of an XM system is `SDX.SYS`, assembled with a prefix file (`MACRO/OBJECT:SDX XMTIM+SD`, `LINK/EXECUTE:SDX.SYS SDX`) that sets `BF = 1`, `MMG$T = 1` and `TIM$IT = 1`. The options must be those of the monitor (`INSTALL` says `?KMON-F-Conflicting SYSGEN options` otherwise): the distribution `RT11XM.SYS` was generated with `TIM$IT = 1`, which the distribution `XM.MAC` leaves out (a DEC handler, `NL.MAC`, built with it is not byte-identical to `NLX.SYS`, with `TIM$IT` it is). Under XM the handler cannot address the user buffer by `Q$BUFF` (a handler built without the port installed, loaded and ran, but its data went to the wrong memory: `SDT` reported wrong sizes and no errors, and the card verification found millions of bytes that differ from what `SDT` wrote); with `MMG$T` the assembly has the routines `UGETW` / `UPUTW` (the monitor routines `$GTBYT` and `$PTWRD` with the queue element in R4, all registers but R0 kept), moves every sector between the FIFO and the 256-word buffer `HBUF` of the handler, and copies it to or from the user buffer once per sector (`XIN`, `XOUT`; a write retry uses `HBUF` again, so the user buffer is read once). The special functions use the same routines. The option `SDCPY` is refused with `MMG$T` (`.ERROR`): the copy engine would write the sector to physical memory; `$MPPTR` gives the 22-bit physical address of the user buffer and would allow it. The FB build is byte for byte the same as before.

Rules that cost time: a handler is loaded anywhere, so every address of a label is PC-relative (`MOV PC,R2` / `ADD #LABEL-.,R2`; `MOV #LABEL,R2` writes at the link address
into the system); a source line longer than about 130 columns (tabs as 8) breaks MACRO's parse silently; MACRO keeps six characters of a symbol; the unit is in bits 0..2 of `Q$UNIT`.

Boot: `COPY/BOOT:SD SD0:RT11FB.SYS SD0:` writes the bootstrap (the volume needs `SD.SYS` and the monitor); `rt11sd_map.py write` puts the boot record into sector 1; the tape `lib/soc/tst/sdboot_nano.lda` boots. The handler fills SD0: from the record at its first read or write; `SETTBL` (`SDSCAN`) then keeps that entry.

Tests: `rt11/test/SDT.MAC`, `rt11/test/SDSET.MAC`, run by `tools/simh/sd_test.sh` (see `tools/simh/README.md`); `SDSCAN`: `sd_test.sh scan` (one card) and `tools/simh/scan_cases.py` (18 cards). Run `INSTALL SD`, `LOAD SD`, then `RUN SDSCAN`. It maps all or nothing: the INI is parsed completely first; a file that cannot be mapped (fragmented, missing) is printed and stays unmapped.

Notes:

- `.FORK` is called from the initiation entry (the copy into the FIFO and the command run at fork level). Measured on the model: 600 one-block reads take 4 clock ticks, so
  the fork queue is not tick-bound. Whether this is legal under SJ was not checked.
- Vector 200 is also the default of the LP11 (`LP`): do not install `LP` with `SD`.
- On the board (2026-12-28, f11, vm2, vm1, lsi, am4 and vm3, `BSWAP` bitstream; the t11 does not boot RT-11, docs/rt11_sd.md): `SDDV1 = 2` with reads (CMD17 and CMD18) and writes (CMD24: 859 blocks in six files, each compared with its original), so the handler is proven there; SJ also boots and runs from the card on the f11 (`COPY/BOOT`); not proven: the FIFO pointer reset `ERRB!200` as a separate test (`sdwr.s` writes plain 200; the handler uses it in every transfer and works). Reads of more than one sector are one CMD18 (`SDMGO`, `SDMEV`; the two FIFOs, `FIFOBS` = register 11, the PHY bit `SHDN`); it ran on the board in the tape `sdstream` (966 KB/s) and in the handler (`COPY *.* NL:` 4.6 s on the f11, docs/rt11_sd.md). `SDSWP = 1` (default) reads and writes the FIFO through register 10 of `wb_sdio` (`BSWAP = 1`, no `SWAB`): it needs the bitstream of 2026-12-28 or later; assemble with `SDSWP = 0` for an older one.
- **Option `SDCPY = 1`** (assembly symbol at the top of `SD.MAC`, default 0): the blocks of a CMD18 stream (full 512-byte blocks to an even buffer address) are moved to memory by the
  copy engine of `wb_sdio` (`COPY = 1`, [docs/wb-sdcopy.md](../docs/wb-sdcopy.md)) instead of the CPU loop. A step of the stream waits for two events, the next block (INT) and the copy
  (CPINT), counted by the interrupt routine and taken by the fork routine; the next block command (or CMD12) goes out before the copy starts and nothing is written to CMD or read from a
  FIFO until CPINT. A copy that ends with ERR is rolled back (buffer, count, sector) and the sectors are read again one by one, as after a stream error. The option needs a bitstream with
  `COPY = 1` (the targets `<cpu>_psram_sd_rom_cp_22_5`): without it registers 12 .. 14 do not exist. **Tested on the SIMH model only** (`SDCPY=1 tools/simh/sd_test.sh sdt|fs`, the
  copy-failure hooks `CPFAILN` / `CPFAILSKIP`). **Board (2026-12-29, f11, `f11_psram_sd_rom_cp_22_5`, 22.5 MHz):** RT-11FB boots from the card with this `SD.SYS` (the `SYS.DSK` of the owner with only `SD.SYS` replaced), `COPY *.* NL:` takes 4.1 s (twice; 4.6 s with the CPU copy loop, 6.5 s single sectors), `COPY SY:RT11FB.SYS X.TMP` and `DIFFERENCES/BINARY` find no differences, free blocks unchanged. There is no counter on the board: that the engine did the copies follows from the time, not from a register read (`EXAMINE` is not available: `?UCL-F-File not found SY:UCL.DAT`). **Other CPUs (2026-12-29, SRAM, the `cp` bitstreams, the same `SYS.DSK` v4):** vm1, vm2, vm3, lsi and am4 boot RT-11FB from the card, `SHOW DEVICES` lists `SD Resident 177400 200`, `COPY *.* NL:` takes 4.1 s (vm1, lsi) or 3.7 s (vm2, vm3, am4), `COPY SY:RT11FB.SYS X.TMP` + `DIFFERENCES/BINARY` find no differences, `X.TMP` is deleted again and the free blocks are 15349 on all five (as on the f11). One run per CPU; the CPU-copy time of each CPU was not measured, so the gain over the CPU loop is known for the f11 only. The t11 was not run (it does not boot RT-11).
- `tools/simh/sd_test.sh` ends with `verify: FAILED` for the injected failures that are expected to lose data: `-n 2 -s 5` 12 blocks, `-n 3 -s 40` 9 blocks, `-n 4` and above none (only reads fail).
