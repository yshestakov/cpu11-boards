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

## 6. Results

Board run on the QA7 (2026-12-29, bitstream `vm2_ddr3_sd4_srv`, the CP2102 at 925000 baud, bridge with `--channels 3`):

- `sdsrv.py id`: `SDS1 version 1`. `info`: the card of the board, SDSC, CID `1b53 4d30 3030 3030 100d ac9f fd00 a635`, OCR `80FF8000`, 4-bit bus, 3911680 blocks (2002.78 MB).
- Block 0 is the RT-11 boot block (`A000 0D01 ...`, `LAST FFFF`), identical to the `sdtest` dump through the CPU; the home blocks (`DECRT11A`, `INERAFOS`, `DECFILE11A`) are where the earlier scan found them.
- **Limit found on the board: `wb_uart_mux` does not pace a channel** (`tx_ready_o` is always 1 and the FIFO of a channel is 64 bytes, the rest is dropped and counted). A `RD_FIFO` response of 63 words (256 bytes) lost bytes; the host now asks for at most **15 words** per frame (60 data bytes + 4 = 64). The simulation did not show it, the testbench has no such FIFO. A faster link needs the module to send at the pace of the serial line, or a larger `FIFO_AW` for the channel.
- Speed: 32 .. 33 KB/s (a frame round trip per 60 bytes), 2 GB would take about 17 hours; so the RT-11 volumes are copied one by one.

## 7. Summary

| Question | Answer |
|----------|--------|
| What | `wb_sdsrv`: frames on channel 2 of `wb_uart_mux`, a second master port of `wb_sdio`, the host tool `tools/sdsrv.py` (`id`, `info`, `read`, `dump`, `write --yes-write`) |
| Result | board run on the QA7 (2026-12-29): the card read through the link equals the dump through the CPU; 32 .. 33 KB/s (a frame round trip per 60 bytes: `wb_uart_mux` does not pace a channel, the FIFO of a channel is 64 bytes) |
| Limits | a 2 GB card takes about 17 hours: volumes are copied one by one; only `write` changes the card; not wired on the DE0 |
