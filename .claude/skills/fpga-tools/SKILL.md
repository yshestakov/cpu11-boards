---
name: fpga-tools
description: >
  Use this skill when you load a bitstream into one of the boards of this repository (QA7 Artix-7, DE0 Cyclone III, Tang Nano 9K / 20K), start or stop the
  serial-link bridge (tools/cpu11_mux.py), reset a CPU, read or write the SD card of a board through the CPU-less card server (tools/sdsrv.py,
  tools/sdsrv_volume.py), switch the boot volume of the card, or run the board tests. Trigger phrases: "program the QA7", "load the bitstream", "program_qa7.sh",
  "program_de0.sh", "gw.sh load", "start the bridge", "cpu11_mux", "card server", "sdsrv", "DISK1.DSK", "boot record", "switch back to FB".
---

# Boards of cpu11-boards: loading, the link, the card

The rules are in `AGENTS.md` and win over this page. The detail is in `docs/board-qa7.md`, `docs/board-de0.md`, `docs/board-nano9k.md`, `docs/board-nano20k.md`,
`docs/sdsrv.md`, `docs/rt11_sd.md`. Everything below was run on the boards (2027-01-01) unless it says *not tried*.

## Before anything else (a checklist)

1. **Loading a bitstream replaces what the board runs, and writing the card changes the owner's data: only on the explicit request of the user** for that step (a permission for one task, such as a clock ladder, is not a permission for the next); when in doubt, ask first.
2. **Stop every bridge by its pid file before loading** (`kill $(cat DIR/pid)`), never by a pattern of its command line (`pkill -f`, `pgrep -f`: the pattern matches your own shell). A bridge left running while the card server is loaded hung it (the QA7, OCR `00ff8000`, every command answers the same stale status); a reload cured it. `program_qa7.sh` and `program_de0.sh` refuse while a process holds the serial port.
3. **Card writes: a backup file that does not exist yet and `--yes-write`**, verified by read-back; `SYS.DSK` (the user's RT-11FB volume) is never touched; the old sector 1 is saved before the boot record changes. Scratch volumes are `DISK2.DSK` (and `DISK1.DSK` while it holds the XM test system).
4. One Vivado or Quartus build at a time. The user creates branches; never commit on `main`.
5. zsh does not word-split a variable: pass options one by one, not as `$OPTS`.

## Loading (SRAM only; nothing is written to a flash)

| Board | Command | Serial port of the link, baud | Notes |
|-------|---------|-------------------------------|-------|
| QA7 (Vivado 2023.2) | `tools/program_qa7.sh FILE.bit` (the bit is `<build>/.../<target>-vivado/*.runs/impl_1/qa7_top.bit`) | `/dev/serial/by-id/usb-Silicon_Labs_CP2102*`, **the baud rate of the target** (`QA7_LINK_BAUD` in `boards/qa7/qa7.core`: 925000, some clocks 919000 .. 923000) | `VIVADO_EXTRA_LIBS` for the library workaround of a newer host; `HW_SERVER` for a remote `hw_server` |
| DE0 (Quartus 13.0sp1 in the container `q13.sh`) | `tools/program_de0.sh FILE.sof` | `/dev/serial/by-id/usb-Prolific*`, 458000 (50 MHz targets), 459770 (80 MHz `_f80_as`), 460800 (block-RAM `_mux_<MHz>`) | the cable is found by listing, never write `[1-2]`; the container sees only the current directory |
| Tang Nano 20K (Gowin) | `gw.sh load FILE.fs` (skill `gowin-env`; `gw.sh detect` is always fine) | the **BL616 UART, `/dev/ttyUSB2`**, 921600; **never open `/dev/ttyUSB1`** (the JTAG channel: the UART path wedged after it was opened and only a replug cured it) | a burst of more than about 64 bytes loses bytes: `tools/board_link_test.py --chunk 32`; do not sweep baud rates |
| Tang Nano 9K (Gowin) | `gw.sh load FILE.fs` | **`/dev/ttyUSB1`**, 921600; **`/dev/ttyUSB0` is the JTAG channel: never open it** | the first bridge after a load may not synchronise: stop it and start it again (`boards/nano9k/board_test.sh` tries three times) |
| QC4 (Quartus 25.1 Lite, EP4CE15F23C8) | `quartus_cpf -c --option=bitstream_compression=off FILE.sof FILE.rbf && openFPGALoader -c usb-blaster FILE.rbf` | `/dev/ttyUSB0` (CP2102), 921600 | `quartus_pgm` fails with clone USB Blasters (error 35/81); use `openFPGALoader` (skill `quartus25-env`); `jtagconfig` to detect: `020F20DD EP4CE15`; flash: `openFPGALoader --write-flash FILE.rbf` |

`gw.sh flash` writes the external flash: only when the user asks for exactly that. The Gowin programmer (`programmer_cli`) does not run on this host: `openFPGALoader` only. `tools/program_nano.sh` does not exist (*not done*); `boards/nano9k/board_test.sh` and `boards/nano20k/board_test.sh` load and test.
Builds: `boards/nano9k/gw_fusesoc.sh` / `boards/nano20k/gw_fusesoc.sh` (targets by `gen_targets.py`), QA7 `fusesoc --config fusesoc.conf run --build-root <dir outside the repo> --target=<target> yshestakov:boards:qa7`, DE0 the same with `--setup` and `make EDALIZE_LAUNCHER="q13.sh cmd" all` in the generated directory (`docs/board-de0.md`).

## The bridge and the CPU

```sh
D=<scratch>/link; mkdir -p $D
.venv/bin/python tools/cpu11_mux.py run <port> --baud <baud> --channels 4 --link-dir $D --pidfile $D/pid [--lda lib/soc/tst/sdboot_nano.lda] &
# $D/ch0 console, ch1 the paper tape reader, ch2 the card server or the echo, ch3 the panel
kill -USR1 $(cat $D/pid)     # warm reset; the tape runs again. -USR2: power reset. Stop: kill $(cat $D/pid)
```

`--channels 4` is the minimum for a bitstream with the panel (never lower it). The boot tape for the SD card is `lib/soc/tst/sdboot_nano.lda`; the boot record in sector 1 of the card names the volume it boots. Console text: open `$D/ch0` (raw, no echo) and send one byte at a time with a few ms between them.
Tests: `.venv/bin/python tools/board_link_test.py` (the link and a PDP-11 program), `tools/board_dbg_test.py --soak`, and on RT-11 `RUN SDSCAN`, `COPY *.* NL:`, `COPY` + `DIFFERENCES/BINARY` to a scratch volume.

## The card without a CPU (`wb_sdsrv` on channel 2)

Load the card-server target: QA7 `vm2_ddr3_sd4_srv` (4-bit), DE0 `vm2_sdram_sd_srv` (1-bit); **the CPU must be idle**. Use `tools/sdsrv.py` (`id`, `info`, `read`, `dump`, `write --yes-write`) and `tools/sdsrv_volume.py`:

| | QA7 | DE0 |
|--|-----|-----|
| options of both tools | `--dev $D/ch2 --divider 3 --words 63` | `--dev $D/ch2 --one-bit --divider 3 --words 63` |
| read of a block stream | 60 KB/s (30 with the vote) | 38 KB/s (19 with the vote), the link is the limit |

`--words 63` needs the 512-byte FIFO of these targets (`MUX_FIFO_AW = 9`); with another bitstream use the default 15. The DE0 card clock is 12.5 MHz by default; 25 MHz works only with the sample shift (`SAMPLE_SHIFT`, target `f11_sdram_sd_rom_cp_25`, `docs/board-de0.md`). Speeds: `docs/sdsrv.md`.

Put an RT-11 volume on a card that stays in the board (`sdsrv_volume.py`, every write needs a new `--backup FILE` and `--yes-write`):
`scan` (the mapping of `RT11SDIO.INI`) -> `alloc NAME.DSK BLOCKS` for a file of size 0 (made by `dd if=/dev/null`; `fsck.exfat -n` of the metadata before and after is clean) -> `put NAME.DSK IMAGE [--changed-from OLD]` -> `boot NAME.DSK` (the boot record) -> load a CPU target and reset. **Back to FB:** `boot --restore <the saved sector 1> --yes-write`, then `RT-11FB` must boot ("Booted from SD0:RT11FB").
RT-11XM needs the 2 MB window: QA7 `f11_ddr3_sd_rom_cp_2m`, `vm3_ddr3_sd_rom_cp_cc85x_2m` (misses setup by 0.054 ns), DE0 `f11_sdram_sd_rom_cp`, `vm3_sdram_sd_rom_cp`; the handler on the volume is `SDX.SYS` (`docs/rt11_sd.md` 5.4).

## Traps met

- A block whose CRC ends with a 0 bit fails to write at 25 MHz on the DE0 unless the sample shift is 3 (34 of 64 blocks; a delayed clock, pull-ups, f/4 of 100 MHz did not help).
- The SD card flips a bit in some reads of some blocks and does not report it: data reads are read twice and voted on a difference; a write is verified by one read compared with the data.
- `SDT.MAC` and `SDSET.MAC` have the card layout of the SIMH test compiled in: **never run them on a real card**. `XMT.MAC` writes blocks 100 .. 102 of `SD2:`.
- A Vivado, Quartus or Gowin run leaves large directories: build outside the repo and delete them when the result is saved; keep the bitstreams of the cards that are in use.
