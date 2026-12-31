# Host tools

## `tools/cpu11_mux.py`

The PC side of [`wb_uart_mux`](uart-mux.md). It opens the serial port of the FPGA board with
[pyserial](https://pyserial.readthedocs.io/), decodes the escape framing and shows every channel as a
pseudo terminal (PTY).

```mermaid
flowchart LR
    SP["serial port<br/>/dev/ttyUSBx, 921600 8N1"]
    subgraph TOOL["cpu11_mux.py run"]
        DEC["FrameDecoder"]
        ENC["FrameEncoder"]
        SYNC["sync and discard<br/>before the first ESC FF"]
        BQ["backlog per channel<br/>64 KiB, then dropped"]
    end
    P0["PTY ch0<br/>console"]
    P1["PTY ch1<br/>reader"]
    P2["PTY ch2<br/>supervisor"]
    SIG(["SIGUSR1 warm reset<br/>SIGUSR2 power reset"])

    SP --> DEC --> SYNC --> BQ
    BQ --> P0
    BQ --> P1
    BQ --> P2
    P0 --> ENC
    P1 --> ENC
    P2 --> ENC
    ENC --> SP
    SIG --> ENC
```

### Setup

```sh
python3 -m venv .venv
.venv/bin/pip install pyserial
```

### Run

```sh
.venv/bin/python tools/cpu11_mux.py run /dev/ttyUSB1 --link-dir /tmp/cpu11
# prints the PTY name of every channel, and makes /tmp/cpu11/ch0 .. ch2 links to them

screen /tmp/cpu11/ch0          # the console of the emulated PDP-11
screen /tmp/cpu11/ch2          # the supervisor console
```

Options of `run`:

| Option | Default | Meaning |
|--------|---------|---------|
| `--baud` | 921600 | link baud rate, must match `wb_uart_mux` `BAUD` |
| `--channels` | 4 | number of channels, at least the `N_CH` of the FPGA (3, or 4 with the panel). Keep it at 4 or more: a bridge that does not know channel 3 ignores the FPGA's `ESC 0x83` and the panel bytes would land in the console channel |
| `--esc` | 0x10 | escape byte, must match `ESC` |
| `--link-dir DIR` | none | create symlinks `DIR/ch0`, `DIR/ch1`, ... |
| `--reset warm\|power` | none | send a reset request right after the start |
| `--lda FILE` | none | serve the paper tape reader (channel 1) from `FILE`, one byte per request token; `SIGHUP` reloads and rewinds ([bootloader.md](bootloader.md)) |
| `--pidfile FILE` | none | write the process id to `FILE`; no file is written without the option |

The script puts the PTYs in raw mode and keeps their slave side open, so a terminal program can be
started and stopped without the channel closing.

At start it sends `ESC 0xFF` and `ESC 0xFC`, and **discards everything until the first `ESC 0xFF`** from the
FPGA, because bytes before it cannot be assigned to a channel. After 2 seconds without the marker it prints
a warning (the multiplexer is probably not running).

While it runs:

| Signal | Action |
|--------|--------|
| `SIGUSR1` | send a warm reset request (`ESC 0xFE`) |
| `SIGUSR2` | send a power reset request (`ESC 0xFD`) |
| `SIGHUP` | with `--lda`: reload the tape file and rewind it |
| `SIGINT`, `SIGTERM` | stop |

```sh
kill -USR1 $(cat /run/cpu11.pid)         # warm reset of the PDP-11 (start with --pidfile /run/cpu11.pid)
```

With `--pidfile` the process id is written at start and removed when the script stops (also on `SIGINT` and
`SIGTERM`; after `SIGKILL` the file stays, and the next start replaces it because that process is gone).
A second instance with the same file refuses to start while the first one is alive. This is also what keeps two
bridges from fighting for the same serial port when they use the same file.

### Running it as a service

The script stays in the foreground, which is what a service manager wants. An example for systemd
(**not tested**, adjust the paths and the port; the user needs the group `dialout`):

```ini
[Unit]
Description=cpu11 multiplexer bridge

[Service]
Type=simple
User=cpu11
RuntimeDirectory=cpu11
ExecStart=/opt/cpu11-boards/.venv/bin/python /opt/cpu11-boards/tools/cpu11_mux.py run /dev/ttyUSB0 \
          --link-dir /run/cpu11 --pidfile /run/cpu11/mux.pid
ExecReload=/bin/kill -USR1 $MAINPID
Restart=on-failure

[Install]
WantedBy=multi-user.target
```

`systemctl reload cpu11` then gives a warm reset of the PDP-11. Without systemd use `nohup ... &` or `tmux`;
there is no daemon option on purpose.

If a channel's PTY is not read, its backlog grows up to 64 KiB, then it is dropped with a message.
This is the host side of the same drop policy that the FPGA uses.

### One shot reset

```sh
.venv/bin/python tools/cpu11_mux.py reset /dev/ttyUSB1            # warm reset
.venv/bin/python tools/cpu11_mux.py reset /dev/ttyUSB1 --power    # power reset
```

### Library use

`FrameDecoder` and `FrameEncoder` have no I/O and can be used from other tools, for example a storage
backend that serves a channel:

```python
import cpu11_mux as mux
enc, dec = mux.FrameEncoder(), mux.FrameDecoder()
wire = enc.encode(1, b"\x00\x10")               # channel 1: select + data, ESC doubled
events = dec.feed(wire)                          # [("select", 1), ("data", 1, b"\x00\x10")]
```

Events: `("data", ch, bytes)`, `("select", ch)`, `("resync",)`, `("warm",)`, `("power",)`, `("txsync",)`.

### Board test

`tools/board_link_test.py [--pidfile FILE] [--program pi|t11]` runs against a running bridge and a board with `wb_soc` `MUX = 1`: echo on channel 2, resets over the link, the banner and the PI program on channel 0 ([board-qa7.md](board-qa7.md)).

### Boot loader tools

`tools/boot_loader.py` makes the RAM image with the PDP-11 bootstrap loader for a CPU (`mem`) and bootstrap-format
tapes from a binary (`tape`); `lib/soc/tst/build_boot_test.py` rebuilds the test files with the `pdp11-aout`
binutils. See [bootloader.md](bootloader.md).

`--program t11` is the variant for the t11 test program (it prints `Interrupt test...` and `T-11 started, echo test...@` after a reset and echoes the console): channel 2 echo, both messages after a warm and a power reset (a reset is repeated up to `--attempts` times because the T-11 model does not always restart), the echo of all 256 byte values, channel 1 silent.

### Not done

Flow control or low latency settings of the USB-UART, a real device behind channel 1 (reader protocol) and
channel 2, a storage backend. The script was run against the QA7 board ([board-qa7.md](board-qa7.md)) and against a software model of the multiplexer and the Verilog test bench ([verification.md](verification.md)).

## Summary

| Tool | What |
|------|------|
| `tools/cpu11_mux.py` | the host side of `wb_uart_mux`: a PTY per channel, `run` (also as a service, `--pidfile`, `--lda` for the tape service of the reader, `--channels`, SIGUSR1 / SIGUSR2 reset requests), `reset` |
| `tools/board_link_test.py`, `board_boot_test.py`, `board_dbg_test.py`, `board_rom_pi_test.py` | the board tests of the link, the boot loaders, the debug module and the boot ROM |
| other tools | `cpu11_panel.py` ([panel.md](panel.md)), `cpu11_gdb.py` and `cpu11_dbg.py` ([gdb-host.md](gdb-host.md)), `sdsrv.py` ([sdsrv.md](sdsrv.md)), `rt11sd_map.py` ([rt11_sd.md](rt11_sd.md)), `ddr3_test.py` |
