# `wb_sdsrv`: the SD card for the host, without a CPU

`wb_sdsrv` is a second master of `wb_sdio` on channel 2 of the serial link, so the host reads and writes the SD card through `tools/sdsrv.py` without a working CPU; it is simulated (`lib/wb_sdsrv/tb/wb_sdsrv_tb.v`: 4677 frames, 0 errors) and ran on the QA7 target `vm2_ddr3_sd4_srv`.
The DE0 top has no `wb_sdsrv` (yet); the host tool is unit tested (`tools/test_sdsrv.py`).

## 1. What it is for

The SD card slot of a board is behind the CPU: to read the card a program must run on the PDP-11. `wb_sdsrv` lets the **host** read and write the card through the
serial link, with the CPU idle or even not working (a CPU that does not boot, a card that must be dumped or filled from a PC without taking it out of the
slot). It is channel 2 of `wb_uart_mux` (the supervisor console, which is otherwise only an echo on the QA7), so the link and the bridge `cpu11_mux.py` are
unchanged.

```mermaid
flowchart LR
    H["host: tools/sdsrv.py"] <-- "PTY DIR/ch2" --> B["cpu11_mux.py run --link-dir DIR"]
    B <-- "serial, channel 2" --> M["wb_uart_mux"]
    M <--> S["wb_sdsrv: frames"]
    S -- "second master (32 bit, pipelined)" --> D["wb_sdio"]
    C["CPU / wb_soc (16 bit bridge)"] -- "x_* port" --> D
    D --> Z["sdio_top (ZipCPU) and the card"]
```

The module is a **thin register server**: it carries 32-bit register reads and writes of the controller and moves FIFO words in bulk. The sequences (initialisation,
CMD17, CMD24, ...) are made by the host in Python, as `lib/soc/tst/sdlib.s` does on the PDP-11. So a new card command needs no new FPGA build.

## 2. Frames (channel 2)

The same shape as the transport of `wb_dbg` ([wb-dbg.md](wb-dbg.md) section 2), with a longer payload:

```
request:   STX  cmd  len  payload[len]  cks            response:  STX  st  len  payload[len]  cks
```

`STX` = 0x02, `len` = 0 .. 255, `cks` = the two's complement of the sum of the bytes from `cmd` (`st`) to the end of the payload. A frame with a bad checksum or one that
stops for 4 ms is dropped without an answer; the host times out and repeats.

| `cmd` | Name | Payload | Response payload |
|-------|------|---------|------------------|
| `0x01` | `RD_REG` | `a:1` (0 .. 15) | 4 bytes, the register, **little endian** |
| `0x02` | `WR_REG` | `a:1, v:4` (little endian) | - |
| `0x03` | `RD_FIFO` | `a:1, n:1` (1 .. 63, the host uses at most 15) | `4n` bytes: `n` reads of register `a`, each word **most significant byte first** |
| `0x04` | `WR_FIFO` | `a:1, data[4n]` (n = 1 .. 63, the host uses at most 15) | - (each word, most significant byte first, goes to the register `a`) |
| `0x7F` | `ID` | - | `"SDS1"`, version |

`st`: 0 OK, 1 unknown command or bad length, 2 register number above 15. The controller always answers, so there is no bus error.

The FIFO words come out in **card order**: the controller keeps the first byte of a block in bits 31:24 and `RD_FIFO` sends bits 31:24 first, so the response is the block
itself. `RD_FIFO` is **not repeated** on a timeout (the FIFO has moved on): the host redoes the command (CMD17) and reads again. `RD_REG`, `WR_REG` and `ID` are safe to
repeat; a repeated `WR_FIFO` would append the data twice, so the host does not repeat it either.

There is **one** FIFO read pointer for both FIFOs ([sdcard.md](sdcard.md)); a command that requests data, or one with the FIFO select bit, resets it. The host does
what the PDP-11 programs do: `0x80` into CMD clears it before a read.

## 3. The second master of `wb_sdio`

`wb_sdio` has a 32-bit pipelined port `m_*` next to the 16-bit bridge. It takes the controller when the bridge is idle (`own`), holds it while `m_cyc_i` is high, and gives
it back when `m_cyc_i` falls; while `m_cyc_i` is high the bridge starts no new access of the CPU (the CPU is **stalled**, not lost). A system without this master ties
`m_cyc_i`, `m_stb_i`, `m_we_i` low and the other inputs to 0 (all other boards do). **Do not run a program on the CPU that uses the card while the host does:** the two
would share the command register and the FIFO pointer. An idle CPU (the boot ROM waiting for the tape) is fine.

## 4. QA7

Target `vm2_ddr3_sd4_srv` = `vm2_ddr3_sd4` plus the macro `QA7_SDSRV`: channel 2 of `wb_soc` goes to `wb_sdsrv` instead of the echo. Same pins, same 4-bit SD interface.
Run the bridge with at least 3 channels and a link directory, and give the tool the PTY of channel 2:

```sh
tools/cpu11_mux.py run <the CP2102 by-id> --baud 925000 --channels 3 --link-dir <dir> --pidfile <dir>/pid
tools/sdsrv.py --dev <dir>/ch2 id
tools/sdsrv.py --dev <dir>/ch2 info
tools/sdsrv.py --dev <dir>/ch2 dump card.img
```

## 5. The host tool

`tools/sdsrv.py` initialises the card (CMD0, CMD8, ACMD41 with HCS for a version 2 card, CMD2, CMD3, CMD9, CMD7, ACMD6 for the 4-bit bus) and works in blocks of 512 bytes
(an SDSC card gets the byte address, SDHC / SDXC the block number): `info` (CID, CSD, capacity), `read LBA COUNT FILE`, `dump FILE [--start] [--count] [--resume]`,
`write LBA FILE --yes-write` (verifies every block it writes). Only `write` changes the card. The speed is bounded by the serial link: at 925000 baud about 90 KB/s
at best, so a dump of a 2 GB card takes hours; read the ranges you need (`--start`, `--count`) and use `--resume` for a long dump.

**How a block is read** (`Card.read_blocks`, `Card.stream`): one `CMD18` for up to 64 blocks, as `SD.SYS` does it: the blocks arrive in FIFO A and FIFO B in turn, the SD clock stops between
them (`SHDN`), the command for the next block goes out before the arrived one is read, `CMD12` goes out before the last block is read; the host polls the status once per block. A stream that fails is
redone block by block. **Voting:** the card flips a bit in some reads of some blocks and the controller does not report it, so a lone read of data is not trusted. `dump` and `read` read every block twice (two streams)
and vote (`read_block`, three reads or more) only on the blocks where the two differ; a **write** is verified by one read compared with the data, and only a difference triggers the voted read; the backup of the extent of
`sdsrv_volume.py put` is one stream (`--vote-backup` reads it twice); metadata, the bitmap, the directory and sector 1 stay voted.

**Frame size** (`--words`): `wb_uart_mux` does not pace a channel, so a response frame must fit into the FIFO of the channel: the default FIFO is 64 bytes, 15 words per frame. The `wb_sdsrv` targets are built with
`MUX_FIFO_AW = 9` (`QA7_MUX_FIFO_AW`, `DE0_MUX_FIFO_AW`: 512 bytes per channel and direction): **`--words 63`** (252 bytes, the most a frame can carry) makes a block 3 frames instead of 9.

### 5.1 Volume files: `tools/sdsrv_volume.py`

Reads the exFAT volume of the card through the link (`tools/rt11sd_map.py` on a `RemoteCard`, the same algorithm as `SDSCAN`) and changes only what it is told to, so that an
RT-11 volume and the boot record can be put on a card that stays in the board. Every write needs `--yes-write` and a backup file that does not exist yet, and is read back and compared.

| Command | What it does |
|---------|--------------|
| `scan` | the mapping `SDn` -> start sector and size, the root directory (read only) |
| `show` | the boot record of sector 1 (read only) |
| `alloc NAME.DSK BLOCKS` | gives a file of size 0 (made by `dd if=/dev/null`) a contiguous extent after the highest allocated cluster: the bits of the allocation bitmap, then the entry set of the file (first cluster, size, `NoFatChain`, checksum); the sectors that change go to the backup first; the bitmap is written first, so an interrupted run leaves unreferenced clusters, never a file over free ones; `fsck.exfat -n` on the result is clean |
| `put NAME.DSK FILE` | writes an image into the first blocks of the volume file (the backup is the old extent, 512 bytes per block) |
| `put NAME.DSK FILE --changed-from OLD` | only the blocks of `FILE` that differ from `OLD`, the image the card holds: each is read first and must equal the block of `OLD`, else nothing is written; the backup holds `(LBA, sector)` records. 23 blocks take seconds, the whole 10 MB image takes about 25 minutes |
| `restore BACKUP` | writes the `(LBA, sector)` records of an `alloc` or `put --changed-from` backup back |
| `boot NAME.DSK` / `boot --restore FILE` | the boot record of sector 1 for a volume file, the old sector 1 saved first; `--restore` writes a saved sector 1 back (switches the boot volume) |

Used on the QA7 (2027-01-01): `DISK1.DSK` and `DISK2.DSK` (size 0) got 20481 and 4096 blocks, the image of an RT-11XM system (`DISK1.DSK`) was written (about 25 minutes, verified block by block, the old extent saved first),
and the boot record was switched to it, leaving `SYS.DSK` (RT-11FB) untouched; see [rt11_sd.md](rt11_sd.md) section 5.4. Tests: `tools/test_sdsrv_volume.py` (a card image of `tools/simh/make_card.py`, needs `mkfs.exfat`).

## 6. Results

Board run on the QA7 (2026-12-29, bitstream `vm2_ddr3_sd4_srv`, the CP2102 at 925000 baud, bridge with `--channels 3`):

- `sdsrv.py id`: `SDS1 version 1`. `info`: the card of the board, SDSC, CID `1b53 4d30 3030 3030 100d ac9f fd00 a635`, OCR `80FF8000`, 4-bit bus, 3911680 blocks (2002.78 MB).
- Block 0 is the RT-11 boot block (`A000 0D01 ...`, `LAST FFFF`), identical to the `sdtest` dump through the CPU; the home blocks (`DECRT11A`, `INERAFOS`, `DECFILE11A`) are where the earlier scan found them.
- **Limit found on the board: `wb_uart_mux` does not pace a channel** (`tx_ready_o` is always 1 and the FIFO of a channel is 64 bytes, the rest is dropped and counted). A `RD_FIFO` response of 63 words (256 bytes) lost bytes; the host now asks for at most **15 words** per frame (60 data bytes + 4 = 64). The simulation did not show it, the testbench has no such FIFO. A faster link needs the module to send at the pace of the serial line, or a larger `FIFO_AW` for the channel.
- Speed: 32 .. 33 KB/s (a frame round trip per 60 bytes), 2 GB would take about 17 hours; so the RT-11 volumes are copied one by one.

**Speed, measured 2027-01-01** with the same script on both boards (256 blocks of the card; the card servers are built with `MUX_FIFO_AW = 9`; the wire carries 10 bits per byte):

| | QA7 | DE0 |
|--|-----|-----|
| link | 925000 baud, 92.5 KB/s at most | 458000 baud, 45.8 KB/s at most |
| SD bus | 4-bit, 25 MHz | 1-bit, 12.5 MHz; the same figures at 25 MHz (`f11_sdram_sd_rom_cp_25`'s clock and sample shift) |
| round trip of a frame | 0.37 ms | 0.39 .. 0.40 ms |

Read, KB/s:

| Way of reading | Frame | QA7 | DE0 |
|----------------|-------|-----|-----|
| one `CMD17` per block, each block read three times (the first tool) | 15 words | 14.0 | 10.0 |
| the same | 63 words | 17.8 | 11.4 |
| one `CMD17` per block, one read | 15 words | 41.6 | 30.2 |
| one `CMD17` per block, one read | 63 words | 54.0 | 34.2 |
| one `CMD18` stream, one read | 15 words | 45.7 | 33.4 |
| **one `CMD18` stream, one read** | 63 words | **59.8** (65 % of the wire) | **38.4** (84 % of the wire) |
| **two streams, a voted read only where they differ (`dump`, `read`)** | 63 words | **29.8** | **19.2** |

The stream and the two-stream read returned the same data as the voted reads on both boards (0 of 256 blocks differ). Write and verify (a scratch area of each card, CMD24 per block, 63 words):

| | QA7 | DE0 |
|--|-----|-----|
| write only | 43.9 | 29.7 (29.9 at 25 MHz) |
| verify by one `CMD18` stream | 60.5 | 38.2 |
| verify by one `CMD17` read per block | 53.4 | 34.1 |
| the 256 blocks read back equal | yes | yes (also at 25 MHz) |
| a 10 MB volume (20481 blocks): backup by one stream, then write and verify | 2.9 + 6.7 = **9.6 min** | 4.4 + 10.2 = **14.6 min** (about an hour with the first tool) |

The gain over the first tool is 4.3 times (QA7) and 3.8 times (DE0) for an unchecked read, 2.1 and 1.9 times for a checked one. The DE0 is limited by its link (the stream reaches 84 % of 45.8 KB/s), which is why 12.5 and 25 MHz give
the same figures there; the QA7 spends the rest on the frame round trips of a block (the status poll, the next-block command, three `RD_FIFO`, about 7 of 0.37 ms) and the wire time of 512 bytes. Sending the three `RD_FIFO` requests
back to back would need a 1 KB FIFO and a pipelined host. 1 to 4 MB/s is not possible on these links: the CP2102 stops at 921600 baud.

## 7. Summary

| Question | Answer |
|----------|--------|
| What | `wb_sdsrv`: frames on channel 2 of `wb_uart_mux`, a second master port of `wb_sdio`, the host tool `tools/sdsrv.py` (`id`, `info`, `read`, `dump`, `write --yes-write`), `tools/sdsrv_volume.py` for the volume files and the boot record |
| Result | board run on the QA7 (2026-12-29): the card read through the link equals the dump through the CPU; 32 .. 33 KB/s (a frame round trip per 60 bytes: `wb_uart_mux` does not pace a channel, the FIFO of a channel is 64 bytes) |
| Limits | a 2 GB card takes about 17 hours: volumes are copied one by one; only `write` changes the card; not wired on the DE0 |
