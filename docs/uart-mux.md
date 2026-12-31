# UART multiplexer (`wb_uart_mux`)

A board has one USB-UART but the emulated machine needs several serial devices. `wb_uart_mux`
carries several **byte-stream channels** over one serial link; the PC side is
[`tools/cpu11_mux.py`](host-tools.md), which shows each channel as a PTY.

| Channel | Use | In the FPGA |
|---------|-----|-------------|
| 0 | console of the emulated PDP-11 | `wb_uart_vc` (DL11-compatible registers) |
| 1 | paper tape reader (PC11 at 177550) | `wb_pc11r` with `READER = 1`, otherwise the stream ports `ch1_*` of `wb_soc`; protocol: [bootloader.md](bootloader.md) |
| 2 | supervisor console | stream ports `ch2_*` of `wb_soc`: an echo for the link test on most boards, the host SD server `wb_sdsrv` on the QA7 target `vm2_ddr3_sd4_srv` ([sdsrv.md](sdsrv.md)) |
| 3 | virtual GPIO panel (LEDs and keys) | `wb_panel`, only with `PANEL = 1` in `wb_soc` (`N_CH` is then 4); protocol: [panel.md](panel.md) |
| 4 | debug module | `wb_dbg`, only with `DEBUG = 1` (`N_CH` is then 5); transport: [wb-dbg.md](wb-dbg.md) |

```mermaid
flowchart LR
    subgraph FPGA
        direction LR
        VC["wb_uart_vc<br/>console, registers on the bus"]
        P1["ch1 streams<br/>reader"]
        P2["ch2 streams<br/>supervisor"]
        PN["wb_panel<br/>LEDs and keys (PANEL = 1)"]
        subgraph MUX["wb_uart_mux"]
            direction TB
            DEC["frame decoder"]
            ENC["frame encoder<br/>round robin"]
            RF["rx FIFO per channel"]
            TF["tx FIFO per channel"]
            SER["serial 8N1"]
            DEC --> RF
            TF --> ENC
        end
        VC <--> MUX
        P1 <--> MUX
        P2 <--> MUX
        PN <--> MUX
        MUX -- "rst_req_o, pwr_req_o" --> RST["wb_rst"]
    end
    SER <-- "RXD / TXD" --> HOST["PC: cpu11_mux.py<br/>PTY per channel"]
```

## Frame format

Both directions use the same escape coding. `ESC` is a parameter, default **`0x10` (DLE)**; it must be
below `0x80`. Every byte other than `ESC` is a data byte of the *current channel*. After reset the
current channel is 0 in both directions.

| Sequence | Meaning | Direction |
|----------|---------|-----------|
| `b` (any byte except `ESC`) | data byte for the current channel | both |
| `ESC ESC` | the data byte `ESC` itself | both |
| `ESC 0x80+n` | select channel `n` (`n < N_CH`, otherwise ignored) | both |
| `ESC 0xFF` | resync: the current channel becomes 0 | both; the multiplexer sends it after reset |
| `ESC 0xFE` | **warm reset request**: `rst_req_o` is high for `PULSE_CLKS` clocks | host to FPGA |
| `ESC 0xFD` | **power reset request**: `pwr_req_o` is high for `PULSE_CLKS` clocks | host to FPGA |
| `ESC 0xFC` | ask the multiplexer to resync its own direction (it sends `ESC 0xFF`, continues with channel 0) | host to FPGA |
| `ESC` + anything else | ignored | both |

The commands do not change the current channel (except `0xFF`), so they can be sent in the middle of
any stream. A channel number is `0x80 + n` with `n` up to 3 (channel 3 exists with `N_CH = 4`; a host that selects a channel the FPGA does not have is ignored, an FPGA that talks on channel 3 to a host that does not know it is ignored by `cpu11_mux.py --channels 3`), the codes `0xFC..0xFF` are reserved
for commands. The escape byte is `0x10` and not `0x1B`, because terminal output (ANSI colours) is full
of `0x1B`; avoid `0x11` and `0x13` (XON/XOFF), which drivers may swallow.

Example (the host sends `A`, then `B` to channel 1, then a literal `ESC` to channel 1, then back to channel 0):

```
41              A            -> channel 0
10 81 42        select 1, B  -> channel 1
10 10           ESC          -> channel 1
10 80 43        select 0, C  -> channel 0
```

## Decoder (host to FPGA)

```mermaid
stateDiagram-v2
    [*] --> Data
    Data --> Data: byte is not ESC / push to current channel
    Data --> Escaped: ESC
    Escaped --> Data: ESC / push ESC to current channel
    Escaped --> Data: 0xFF / current = 0
    Escaped --> Data: 0x80+n, n below N_CH / current = n
    Escaped --> Data: 0xFE / warm reset pulse
    Escaped --> Data: 0xFD / power reset pulse
    Escaped --> Data: 0xFC / request tx resync
    Escaped --> Data: anything else / ignored
```

A byte for a channel whose FIFO is full is dropped and counted (saturating 8-bit counter per channel,
`rx_drops_o`). A byte with a bad stop bit is dropped and raises `ferr_o` for one clock.

## Encoder (FPGA to host)

The multiplexer takes the channel FIFOs round robin. A channel stays on the link for up to 16 bytes in a row;
changing the channel costs two bytes (`ESC`, `0x80+n`). A data byte equal to `ESC` is sent twice.

```mermaid
stateDiagram-v2
    [*] --> SendEsc0
    SendEsc0 --> SendFF: send ESC
    SendFF --> Idle: send 0xFF
    Idle --> SendEsc0: tx resync requested (ESC 0xFC), current = 0
    Idle --> SelEsc: a channel other than the current one has data
    Idle --> Data: the current channel has data
    SelEsc --> SelCh: send ESC
    SelCh --> Data: send 0x80+n, current = n
    Data --> Idle: pop FIFO, send the byte
    Data --> DataEsc: the byte is ESC, send it
    DataEsc --> Idle: send ESC again
```

`tx_ready_o` of every channel is always 1: the channel may write whenever it has a byte. If the
FIFO is full the byte is dropped and counted in `tx_drops_o`, so one stalled channel can never block
the others (head-of-line blocking).

## Start-up and reset handshake

The multiplexer sends `ESC 0xFF` after its reset; the host script sends `ESC 0xFF` and `ESC 0xFC` when it
starts, so both sides know the channel state whichever side started first.

```mermaid
sequenceDiagram
    participant H as host (cpu11_mux.py)
    participant M as wb_uart_mux
    participant R as wb_rst
    Note over H: starts, discards data until the first ESC FF
    H->>M: ESC FF (decoder: channel 0)
    H->>M: ESC FC (please resync)
    M-->>H: ESC FF (encoder: channel 0)
    Note over H: link synchronised
    H->>M: channel 0 data ("0")
    M-->>H: channel 0 data (console output)
    H->>M: ESC FE
    M->>R: rst_req_o pulse
    Note over R: warm reset: SYS_RST, DCLO, ACLO
    Note over M: the multiplexer is not reset, the link stays up
```

## Ports and parameters

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `REFCLK` | 100000000 | system clock, Hz |
| `BAUD` | 921600 | link baud rate (8N1); clocks per bit = `REFCLK / BAUD`, rounded down (108 at 100 MHz is 0.5 % off) |
| `ESC` | `8'h10` | escape byte, below `0x80` |
| `N_CH` | 3 | number of channels (`wb_soc` sets it to 4 with `PANEL = 1`) |
| `FIFO_AW` | 6 | FIFO of `2**FIFO_AW` bytes per channel and direction |
| `PULSE_CLKS` | 16 | width of the reset request pulses, 1..255 clocks |

| Port | Meaning |
|------|---------|
| `clk`, `rst` | system clock, reset (the SoC resets it only at power-up and on PLL lock loss) |
| `rxd_i`, `txd_o` | serial link |
| `rx_data_o`, `rx_valid_o`, `rx_ready_i` | bytes from the host to the channels, `N_CH` bytes wide, `valid`/`ready` handshake |
| `tx_data_i`, `tx_valid_i`, `tx_ready_o` | bytes from the channels to the host, `tx_ready_o` is always 1 |
| `rx_drops_o`, `tx_drops_o` | dropped bytes per channel (8 bits each, saturating) |
| `ferr_o` | framing error on the link, one clock |
| `rst_req_o`, `pwr_req_o` | reset request pulses for `wb_rst` (`sup_rst_i`, `sup_pwr_i`) |

## Console channel: `wb_uart_vc`

The channel device has the register map and interrupt logic of `wb_uart` (DL11: RCSR 177560, RBUF 177562,
XCSR 177564, XBUF 177566), but byte streams instead of the serial line. Characters are **paced** at an
emulated baud rate (`BAUD`, 10 bit times per character by default) in both directions, so software that
depends on character timing behaves like on the real speed; `PACE = 0` removes the delay.
The maintenance bit of XCSR loops XBUF back to RBUF. Differences from `wb_uart`: no parity or break
reception, the break bit of XCSR is only stored.

## Throughput

At 921600 baud a byte takes 10.85 µs on the wire, about 92 KB/s per direction. The emulated console at
115200 baud needs 11.5 KB/s, so there is room for the other channels. With heavy traffic on several
channels the switching overhead can double the byte count; the FIFOs absorb bursts, and bytes that do not
fit are dropped and counted instead of blocking.

## Summary

| Question | Answer |
|----------|--------|
| What | `wb_uart_mux`: up to five byte-stream channels over one serial link, an escape byte (`DLE` 0x10) framing, per-channel FIFOs that drop and count on overflow, the commands `ESC 0xFE` / `0xFD` (warm / power reset request), `0xFF` (resync), `0xFC` (resync the direction) |
| Channels | 0 console (`wb_uart_vc`), 1 reader (`wb_pc11r`), 2 supervisor (echo or `wb_sdsrv`), 3 panel, 4 debug |
| Limits | the module does not pace a channel (a FIFO of 64 bytes, the rest is dropped and counted): devices that receive data must ask for each byte; the DE0 link runs at 460800 baud, the QA7 at 921600 |
| Tests | `--target=sim`: 51 checks, 420 random bytes both ways without a drop; the Python decoder recovers the Verilog wire dumps |
