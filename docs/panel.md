# Virtual GPIO panel (`wb_panel`, `cpu11_panel.py`)

For remote work: the LEDs and keys of a board are carried over one channel of the serial link, so they can be
watched and pressed from the host. The block knows nothing about a board (numbers of signals are parameters), and
the host software learns the sizes from the board. The 7-segment display is **not** part of it (a separate channel
and block later, because the boards differ).

```mermaid
flowchart LR
    subgraph FPGA
        LED[LED outputs of the SoC] --> P[wb_panel]
        K[physical keys] --> P
        P -- "in_o = keys OR virtual" --> L[SoC logic]
        P <--> M[wb_uart_mux channel 3]
    end
    M <-- "921600 baud link" --> B[cpu11_mux.py bridge, DIR/ch3]
    B <--> T[cpu11_panel.py / panel_proto.py]
```

Status: the controller (`lib/wb_panel`) and the host side (`tools/panel_proto.py`, `tools/cpu11_panel.py`) are
written and tested in simulation. It is **not yet wired into `wb_soc` and `qa7_top`** (channel 3 does not exist in
a bitstream), so it has not run on a board.

## Protocol

Every byte is self-contained. A lost byte damages one nibble until the next report.

| Bit 7 | Format | Meaning |
|-------|--------|---------|
| 0 | `0 C NN VVVV` | data: `C` = 0 LED, 1 KEY; `NN` nibble number (signals `4*NN .. 4*NN+3`); `VVVV` the four values |
| 1 | `1 OOO AAAA` | control: opcode `OOO`, argument `AAAA` |

Direction FPGA to host: data bytes are the LED nibbles and the **effective** key nibbles (physical OR virtual), sent
when a nibble changes (rate limit `GAP_CLKS` between two such bytes), and all nibbles after the reset, on request and
every `REFRESH_CLKS` (0 = never). Host to FPGA: data bytes of class KEY are the **virtual presses**: they are ORed with
the physical keys and held until the next byte for that nibble. A LED byte, a nibble that does not exist and the
reserved control bytes are ignored.

| Control byte | Direction | Meaning |
|--------------|-----------|---------|
| `0x80` (op 0, arg 0) | host to FPGA | report all nibbles |
| `0x81` (op 0, arg 1) | host to FPGA | report INFO (the bytes below, in the order of the opcodes: LEDs, keys, CPU, PLL, board) |
| op 1, arg n | FPGA to host | number of LEDs, 0..15 |
| op 2, arg n | FPGA to host | number of keys, 0..15 |
| op 3 | | reserved (display) |
| op 4, arg n | FPGA to host | CPU ID: 1 vm1, 2 vm2, 3 vm3, 4 lsi, 5 t11, 6 f11, 7 am4; not sent if 0 |
| op 5, arg n | FPGA to host | system clock `(MHz - 50) / 5`, 50..125 MHz; not sent below 50 MHz |
| op 6, arg n | FPGA to host | board ID: 1 `qa7`; not sent if 0 |
| op 7 | | reserved |

The limit of 15 signals per class comes from the 4-bit argument that carries the count.

Example: LED10 is bit 2 of nibble 2, a frame `0x20 | v` with `v` bit 2 set, so `0x24`. A virtual press of key 4 is
nibble 1, value 1: `0x51`. A byte equal to the multiplexer escape (0x10) is escaped by `wb_uart_mux` and is
transparent here.

## Host tools

`tools/cpu11_mux.py run PORT --channels 4 --link-dir /tmp/cpu11` creates `/tmp/cpu11/ch3` for the panel.

```sh
tools/cpu11_panel.py info            # board qa7, CPU f11, system clock 100 MHz, 15 LEDs, 10 keys
tools/cpu11_panel.py show            # LEDs and keys, MSB first, * = lit / pressed
tools/cpu11_panel.py watch           # follow the changes
tools/cpu11_panel.py tap 2 --ms 200  # press key 2 for 200 ms
tools/cpu11_panel.py hold 3          # press and keep; release 3 / release all
tools/cpu11_panel.py keys 0x2A5      # set all virtual keys
```

The FPGA keeps the virtual presses after the script has ended but cannot report which presses are virtual, so the
mask of the held keys is kept in `DIR/ch3.virtual` (`--state FILE`). After reprogramming the FPGA run `release all`.
`--labels FILE` takes `{"leds": {"10": "red"}, "keys": {"0": "SW1"}}`. `panel_proto.py` is the codec
(`PanelState.feed`, `cmd_*`) and `PanelClient` for other tools; it works on any file descriptor.

## Web server for a WebUI (`cpu11_panel.py serve`)

```sh
.venv/bin/pip install aiohttp                       # only the server needs it
tools/cpu11_panel.py serve --port 8080              # http://127.0.0.1:8080/
tools/cpu11_panel.py serve --host 0.0.0.0 ...       # reachable from the network: there is NO authentication
```

One process owns the panel channel and serves any number of browsers (`tools/panel_server.py`, aiohttp). It listens
on 127.0.0.1 by default: for remote work use an ssh tunnel (`ssh -L 8080:localhost:8080 host`), the panel can press
keys of the board. `GET /` serves `index.html` of `--static DIR` (default `tools/panel_web`, the WebUI is the next
stage; without it a built-in page shows the raw state), `GET /api/state` returns the state as JSON, `GET /ws` is the
WebSocket.

```mermaid
sequenceDiagram
    participant B as Browser (WebUI)
    participant S as panel_server.py
    participant F as FPGA panel
    B->>S: WebSocket /ws
    S-->>B: {"type":"state", ...}
    S->>F: 0x81 0x80 (INFO, report all) until the panel answers, then 0x80 every --refresh s
    F-->>S: INFO and nibbles
    S-->>B: {"type":"state", ...} after every change
    B->>S: {"cmd":"press","key":3}
    S->>F: 0x4n (virtual key nibble)
    F-->>S: effective key nibble
    S-->>B: {"type":"state", ...}
```

Server to client, on connect and after every change, always the whole state:

```json
{"type": "state", "link": true,
 "info": {"board": "qa7", "cpu": "f11", "pll_mhz": 100, "leds": 15, "keys": 10},
 "leds": [0, 0, 1, ...], "keys": [0, 1, ...], "virtual": [false, true, ...], "labels": {}}
```

`leds` and `keys` are indexed by signal number (index 10 is LED10), `null` for a signal not received yet; `keys` are the
effective keys (physical OR virtual), `virtual` are the keys held through the server; `link` is false when the panel does
not answer the periodic request. Errors: `{"type": "error", "message": "..."}`. Client to server (a JSON object):

| Message | Effect |
|---------|--------|
| `{"cmd": "press", "key": 3}` | hold key 3 |
| `{"cmd": "release", "key": 3}` / `{"cmd": "release"}` | release key 3 / all virtual keys |
| `{"cmd": "tap", "key": 3, "ms": 200}` | press and release after `ms` (1..5000), other held keys stay |
| `{"cmd": "keys", "mask": 5}` | set all virtual keys |
| `{"cmd": "refresh"}` | ask the panel for INFO and all nibbles |

The server holds the virtual presses itself (no state file), and if the FPGA was reset and lost them (a key it holds
shows as released in a report) it sends them again.

## Verification

| Check | Command | Result |
|-------|---------|--------|
| controller, two sizes (8/5 and 15/10) against a host model | `fusesoc run --target=sim yshestakov:wb:wb_panel` | PASS; 10 of 12 mutations caught, the other two have no observable effect |
| web server: real aiohttp server and WebSocket clients against the model of the panel, the `serve` command | `.venv/bin/python -m unittest tools/test_panel_server.py` | 21 tests OK; 9 of 9 mutations caught |
| host software: codec, client and CLI against a model of the panel (PTY), cross check with the RTL bytes | `CPU11_PANEL_SIM_DIR=<sim_dump-icarus dir> .venv/bin/python -m unittest tools/test_panel_proto.py` | 29 tests OK; 10 of 10 mutations of the Python caught |

The RTL dump comes from `fusesoc run --target=sim_dump yshestakov:wb:wb_panel`
(`panel_from_fpga.hex`, `panel_to_fpga.hex`, `panel_expect.txt`).
