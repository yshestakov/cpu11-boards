---
name: sdio-tests
description: >
  Use this skill to test the SD card controller (wb_sdio) and the RT-11 handler SD.SYS of this repository: the Verilog testbenches, the SIMH model tests
  (tools/simh/sd_test.sh, boot_test.sh, xm_test.sh), the bare-metal register tapes (lib/soc/tst/sd*.s), and the RT-11FB / RT-11XM suite on a board
  (tools/board_rt11_test.py). Trigger phrases: "test the SD card", "SDIO test", "SD.SYS test", "run the RT-11 suite", "SDSCAN", "XMT", "DIFFERENCES", "sdt", "sd_test.sh", "board_rt11_test",
  "COPY *.* NL:", "does the handler work", "regression of the SD handler".
---

# Testing the SD card path: controller, handler, boards

Loading bitstreams, the bridge and the card server are in the skill `fpga-tools` (its checklist applies: ask before loading or writing a card, stop bridges by pid file).
The rules are in `AGENTS.md`; the reference is `docs/sdcard.md`, `docs/rt11_sd.md`, `docs/wb-sdcopy.md`, `tools/simh/README.md`. Four layers, from the cheapest; run the lower ones after any change, the board ones when the user asks.

## 1. On the host, no tools needed but Python and Icarus

| What | Command | Notes |
|------|---------|-------|
| the controller and its bridge | `fusesoc --config fusesoc.conf run --build-root <scratch> --target=sim yshestakov:wb:wb_sdio` (also `sim_copy`, `sim_cap`, `sim_async_s`, `sim_async_f`, `sim_copy_async_*`) | prints `... bridge accesses, 0 errors` and `PASS`; the copy engine mutants: `lib/wb_sdio/tb/run_copy_tb.sh`, `wb_sdcopy_mut.py` |
| the card server | `--target=sim` of `yshestakov:wb:wb_sdsrv` | |
| the host tools | `.venv/bin/python -m unittest tools/test_sdsrv.py tools/test_sdsrv_volume.py tools/test_board_rt11_test.py tools/test_rt11sd_map.py` | `test_rt11sd_map.py` and `test_sdsrv_volume.py` need `mkfs.exfat` / `fsck.exfat` (exfatprogs: `MKFS_EXFAT`, `FSCK_EXFAT`) |

A test that cannot fail proves nothing: break the code on purpose (one condition) and see the test fail; the fake-console tests of `board_rt11_test.py` were checked that way.

## 2. RT-11 in SIMH on a model of `wb_sdio` (no board)

Environment: `RT11_BASE` (an RT-11 V5.3 RL02 image after the first-boot dialogue; a **squeezed** one for `fs`, the distribution directory is full), `SIMH` (a `pdp11` of the fork `yshestakov/simh`, **branch `feat/pdp11-sdio-multi`** or later: the older branch has no CMD18 and makes the current `SD.MAC` hang), `RT11_SCRIPTS` (the `simh-pdp11` skill scripts), `WORK` (a scratch directory), `MKFS_EXFAT`.

| Test | Command | Passes when |
|------|---------|-------------|
| the handler, whole sector I/O | `tools/simh/sd_test.sh sdt` | `SDT END` and `verify: OK` (the card is compared on the host by `verify_sdt.py`) |
| INITIALIZE / COPY / DIFFERENCES | `tools/simh/sd_test.sh fs` | two `No differences found` |
| boot from the card (FB, SJ, no clock) | `tools/simh/boot_test.sh` | the lines `fbnoclk: ok`, `sj: ok`, `fbscan: ok` |
| SDSCAN against `rt11sd_map.py` | `tools/simh/scan_cases.py` | 18 cases |
| XM | `tools/simh/xm_test.sh all` | `sdt`, `xmt`, `fs`, `boot` all `ok` (the handler is built with the prefix `BF = 1`, `MMG$T = 1`, `TIM$IT = 1`) |

The model has **no copy engine** in the build we use: `SDCPY=1` only assembles and links; the engine is tested on the boards. The model does not model the clock or 4-bit mode: a model run proves logic, not speed or margins.

## 3. Bare-metal register tapes on a board

`lib/soc/tst/sd*.s` are built by `build_sd_nano.sh` (`pdp11-aout-as` of `binutils-pdp11-cross`, **not installed on this host**: unpack it from the 1801bm1 APT repo into the scratch directory) into `*.lda` and served to the boot ROM by `cpu11_mux.py --lda FILE` (a warm reset loads the tape again). The ready tapes are in `lib/soc/tst/*.lda`.

| Tape | What it proves |
|------|----------------|
| `sdtest` | init of the card and CMD17 of block 0: `OK`, or `FAIL <stage> <status>` |
| `sdrawspeed`, `sdspeed` | raw and FAT read speed with the `wb_timer` counters |
| `sdirq`, `sdint1` | the interrupt and the CSR (exactly one per event) |
| `sdstream` | CMD18 streams against single reads (`CHK 0000`) |
| `sdcopy`, `sdcpuload` | the copy engine registers, the CPU time left during a stream |
| `sdboot_nano.lda` | the boot tape: reads sector 1 (the boot record) and boots the volume it names |
| **`sdwr`** | **WRITES sectors**; the builder names them, it refuses sectors 0 and 1: only on a card the user gave for it |

## 4. RT-11 on a board: `tools/board_rt11_test.py`

Boot RT-11FB or XM from the card (boot tape, `fpga-tools`), then:

```sh
.venv/bin/python tools/board_rt11_test.py --link-dir $D --scratch SD2: [--xm] [--resets 6]
```

It checks the monitor and memory, `SDSCAN`, wipes the **scratch unit** (`INITIALIZE`; `--scratch` must be SD1: .. SD7:, never SD0:, and SD2: with `--xm` because `XMT` writes its blocks 100 .. 102), copies four files to it and compares them (`DIFFERENCES/BINARY`), times `COPY *.* NL:`, runs `XMT` (XM), then repeats after each warm reset. Exit 0 all ok, 1 a check failed, 2 usage. Tested on the DE0 (FB): 6 of 6 resets ok. `--xm` is tested against the fake console only; the same steps were run by hand on the QA7 and the DE0 (XM).

What a pass looks like (`COPY *.* NL:` of about 145 files of the distribution disk):

| Board, CPU, card clock | Time |
|------------------------|------|
| QA7 f11 / vm3, 25 MHz | 1.15 to 1.18 s |
| DE0 f11, 25 MHz (`f11_sdram_sd_rom_cp_25`, sample shift 3) | 1.31 s |
| DE0 vm3 / f11, 12.5 MHz | 2.12 / 2.34 s |

| Symptom | Meaning |
|---------|---------|
| `?PIP-F-Output error`, `?PIP-F-Directory I/O error` on a write | the card clock is too fast for the writes: the DE0 needs `SAMPLE_SHIFT` at 25 MHz |
| the banner, then silence | the handler or the copy engine hangs (a wrong physical address under XM once overwrote memory) |
| ODT `000006` right after `BOOT ...` | the boot block of the volume is damaged |
| `.CRRG failed` in `XMT`, `SHOW CONFIG` says 64 KB | the target has a 64 KB window: XM needs the 2 MB targets |
| `?KMON-F-Conflicting SYSGEN options` at `INSTALL SD` | the handler was built without `TIM$IT = 1` |
| a `?MACRO-E-Errors detected: 1` with no visible cause | a source line longer than about 125 columns |
| the card server or `sdsrv` answers every command with the same stale status | reload the bitstream (a bridge was left running during the load) |

## Hazards

- **`rt11/test/SDT.MAC` and `SDSET.MAC` have the card layout of the SIMH test compiled in (LBAs): never run them on a real card, they write sectors.**
- The suite writes only the scratch unit; a board card's volumes are `SYS.DSK` (FB, never touched), `DISK1.DSK` (the XM test system), `DISK2.DSK` (scratch).
- The SD card flips a bit in some reads and does not report it: trust a compare, not a single read.
