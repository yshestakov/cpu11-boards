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

Status: the controller (`lib/wb_panel`), the host side (`tools/panel_proto.py`, `tools/cpu11_panel.py`) and the
wiring into `wb_soc` (`PANEL = 1`, channel 3) and `qa7_top` (`QA7_PANEL`, on by default) are written and tested in
simulation; the QA7 targets build with the panel and meet timing. **Tested on the QA7 board** (`vm2_mux`, 2026-12-14): see the verification table.

## Slide switches and push buttons (the DE0)

The protocol has one kind of input, a *key*: a bit that is 1 while pressed. A slide switch and a push button both
fit, they differ only in how the host treats the bit, so it is a question for the WebUI and not for the FPGA:

| | push button | slide switch |
|--|-------------|--------------|
| host widget | momentary: press on mouse-down / touch, release on mouse-up (`press` / `release`, or `tap`) | toggle: a click sends `press` or `release` and the state stays |
| FPGA | the same key bit | the same key bit, held until changed |

The DE0 has 10 slide switches and 3 push buttons, 13 keys, within the limit of 15: for example keys 0..9 are SW0..SW9
and keys 10..12 BUTTON0..BUTTON2 (board ID 2). The host learns which is which from the board ID (a table in the
WebUI) or from the labels file, which can carry the kind: `{"keys": {"0": {"name": "SW0", "kind": "slide"},
"10": {"name": "BUTTON0", "kind": "push"}}}`.

One limit comes from the OR of physical and virtual keys: a slide switch that is physically up (1) cannot be forced to 0
from the host, the host can only turn on switches that are physically off. For remote work, where nobody touches the
board, that is no restriction. The WebUI should show the **effective** state (`keys`) and mark a switch as "forced by
hardware" when `keys` is 1 and `virtual` is false. If forcing a switch off is ever needed, it takes a protocol
extension (an override mask: a key whose virtual value replaces the physical one), not a change of the host.

## WebUI (`tools/panel_web`)

A single static page served by `cpu11_panel.py serve`: `index.html`, `panel.js` (plain JavaScript, no build step) and
Bootstrap 5.3 CSS from the jsDelivr CDN with an integrity hash (the page needs internet access for the styling only; the
LEDs and keys work without it, unstyled). The page connects to `/ws` and reconnects with backoff.

- The badges at the top show the board, CPU and clock from INFO and the state of the connection (server, board).
- **LEDs** are round indicators, highest number first, with names and colours from the board file.
- A **push button** is held while the mouse button, the finger or the space/enter key is down (sent as a momentary
  press); a **slide switch** is a Bootstrap switch that stays where it is put. A key that is pressed on the board itself
  (the key is 1 but the server does not hold it) gets a dashed outline and the note "pressed on the board": it cannot be
  released from the page. "release all" releases every virtual key; the page also releases its held buttons when the
  window loses focus, is hidden or closed.
- **Board files** `boards/<board>.json` (chosen by the board ID of INFO: `qa7`, `de0`, `nano20k`, `nano9k`) give the names, colours, titles,
  the `kind` of every key (`push` or `slide`) and a `warn` text for the reset keys; a labels file of the server can
  override names and kinds. Without a file every LED and key gets a generic name and the keys are push buttons. The
  number of LEDs and keys always comes from the board, never from the file.
- Light/dark/auto theme (kept in the browser).

**`ERR_CONNECTION_REFUSED` in the browser** almost always means that the browser runs on another machine than the
server: the server listens on 127.0.0.1 only (no authentication), and 127.0.0.1 of the browser's machine is not the server.
Use an ssh tunnel (`ssh -L 8080:localhost:8080 <server host>`, then open `http://localhost:8080/`), or `--host <address>`
knowing that anybody who can reach that address can press the keys, the reset buttons included. The server prints the
tunnel command at start; a busy port gives a message and the exit code 1 (`--port` chooses another).

To try it without a board: `cpu11_panel.py serve --demo qa7` (or `de0`, `nano20k`, `nano9k`) simulates the board (a walking LED, the reset
keys of the QA7 light the reset LEDs) and serves the page at `http://127.0.0.1:8080/`.

Tested: the page logic in an embedded JavaScript engine (`tools/test_panel_web.py`), the page against the script (every
element the script looks up exists, pinned CDN link with integrity hash), the board files, the server (static files, no
path traversal). **The DOM part of `panel.js` (building the elements, the pointer events) has not been run in a browser
by me**: look at it with `--demo` first.

## The Tang Nano 20K

The board has two push buttons (S1, S2) and six LEDs (`boards/nano20k`, board ID 3, see `docs/board-nano20k.md`), so the top has 5 keys: keys 0 to 2 are the
timer enable, the slow clock and the halt request (**no switch on the board: the host only**), key 3 is S1 (the reset, as the reset buttons of the other boards) and key 4 is S2 (reported
only). The panel reports 8 LEDs, the status LEDs of the SoC; the board shows the first 6 of them, so LED6 and LED7 exist only on the host. The WebUI board file is `tools/panel_web/boards/nano20k.json`,
the demo is `cpu11_panel.py serve --demo nano20k`. The clock is reported exactly by the clock record (op 7: 60.75 MHz shows as 60.75); bitstreams built before it was added show the rounded op 5 only (60 MHz).


## The Tang Nano 9K

`boards/nano9k`, board ID 4, see `docs/board-nano9k.md`: **2 keys and 6 LEDs**, as on the board. Key 0 is S1 (resets, physical or virtual), key 1 is S2 (reported only); there are no timer, slow clock and halt
keys (the SoC inputs are 0). The panel reports the first 6 status LEDs of the SoC (`wb_soc` `PANEL_SOC_LEDS = 6`, active low, 1.8 V). The WebUI board file is `tools/panel_web/boards/nano9k.json`,
the demo is `cpu11_panel.py serve --demo nano9k`.

## In the SoC and on the QA7

`wb_soc` with `MUX = 1` and `PANEL = 1` puts `wb_panel` on channel 3 (`N_CH = 4`). The LEDs are the 8 `leds` of the
SoC (LED0 timer enable, 1 slow clock enable, 2 halt, 3 ACLO, 4 DCLO, 5 `sys_rst`, 6 `pwr_rst`, 7 console interrupt
request). The keys come in through `panel_keys_i` and the effective keys (physical OR virtual) go out through
`panel_keys_o`, so the top level decides what a key does. The panel is reset only at power-up, like the multiplexer,
so virtual presses survive a PDP-11 reset. The CPU ID, the board ID and the clock are parameters
(`PANEL_CPU_ID`, `PANEL_BOARD_ID`, `SYSCLK`).

`qa7_top` has 6 keys: key 0..4 are SW1..SW5 of the daughter board, key 5 is SW2 of the core board. The effective
SW1 and SW2 are the reset buttons, so a virtual press of key 0 or 5 resets the PDP-11 like the physical button (and
a held key holds the reset). The CPU ID comes from the target (`QA7_CPU_ID`), the board ID is 1. `QA7_PANEL=0` removes it.

**The bridge must know channel 3.** A bridge with `--channels 3` ignores the FPGA's `ESC 0x83` and the panel bytes
land in the channel that was selected before, the PDP-11 console. `cpu11_mux.py run` has 4 channels by default
for this reason; do not lower it for a bitstream with the panel.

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
| `0x81` (op 0, arg 1) | host to FPGA | report INFO (the bytes below, in the order of the opcodes: LEDs, keys, CPU, PLL, board, then the clock record and the memory record) |
| op 1, arg n | FPGA to host | number of LEDs, 0..15 |
| op 2, arg n | FPGA to host | number of keys, 0..15 |
| op 3, arg n | FPGA to host | a **nibble of the statistics record** (only between its start and end marker, ignored elsewhere); otherwise reserved (display) |
| op 4, arg n | FPGA to host | CPU ID: 1 vm1, 2 vm2, 3 vm3, 4 lsi, 5 t11, 6 f11, 7 am4; not sent if 0 |
| op 5, arg n | FPGA to host | system clock `(MHz - 50) / 5`, 50..125 MHz, **rounded down to 5 MHz**; not sent below 50 MHz (kept for hosts that do not know op 7) |
| op 6, arg n | FPGA to host | board ID: 1 `qa7`, 2 `de0`, 3 `nano20k`, 4 `nano9k`; not sent if 0 |
| op 7, arg 0xA, 0..9, 0xB | FPGA to host | **clock record**: `0xFA`, five bytes `0xF0 \| d`, `0xFB`; see below; not sent if the clock is 0 |
| op 7, arg 0xC, 0..9, 0xD | FPGA to host | **memory record**: `0xFC`, five bytes `0xF0 \| d`, `0xFD`; see below; not sent if the memory type is 0 |
| op 7, arg 0xE, 0xF | FPGA to host | start and end of the **statistics record** (`0xFE`, the type and the nibbles as op 3 bytes, `0xFF`); sent only on request, see below |
| `0x82` (op 0, arg 2) | host to FPGA | report the statistics record (ignored by a bitstream that has none) |

The limit of 15 signals per class comes from the 4-bit argument that carries the count.

**The clock record (op 7).** The nibble of op 5 has 5 MHz steps (60.75 MHz shows as 60, 85.5 as 85) and nothing below 50 MHz. The record carries the clock exactly, as five BCD
digits in units of 10 kHz, most significant first, between a start and an end byte: `ddd.dd` MHz, 0.01 to 999.99. Example, 60.75 MHz = 06075:
`0xFA 0xF0 0xF6 0xF0 0xF7 0xF5 0xFB`. The digits are 0..9 and the markers are the arguments 0xA (start) and 0xB (end), so a byte of the record is never mistaken for the other. It is
not self-contained like the other bytes: a host drops a record that does not have exactly five digits between the markers (a lost byte, a new start inside a record) and keeps the old value
until the next INFO. The FPGA sends the record at the end of INFO (after the board ID), so a host that ignores reserved opcodes sees nothing new, and a host that knows it prefers
the record to op 5 (`PanelState.pll_mhz`: a float if the clock is not a whole number of MHz). The clock comes from the parameter `PLL_10KHZ` of `wb_panel` (`wb_soc` passes `(SYSCLK + 5000) / 10000`;
0 takes `PLL_MHZ * 100`), the digits are computed at elaboration, no logic. Bitstreams built before 2026-12-19 have op 5 only.

**The memory record (op 7, markers 0xC and 0xD).** Which memory the RAM of the PDP-11 is and how much of it there is: five digits `t mm ww` between `0xFC` and `0xFD`.
`t` is the type: **1 block RAM** (inside the FPGA), **2 SDRAM**, **3 DDR3**, **4 PSRAM** (the embedded PSRAM of the Tang Nano 9K, [board-nano9k.md](board-nano9k.md); 5..9 are free, a host shows an unknown one as `memoryN`). `mm` is the size of the memory as the log2 of its size in KB (`04` is 16 KB, `13` is 8 MB,
`18` is 256 MB), `ww` the same for the **window**, the part of the memory the SoC maps for the CPU (`MEM_AW`: the PDP-11 sees a 64 KB or 2 MB window of the 256 MB of the DDR3). Example, the QA7 with the DDR3 and a 2 MB window, `3 18 11`:
`0xFC 0xF3 0xF1 0xF8 0xF1 0xF1 0xFD`. The record follows the clock record, so a host that does not know it sees only op 7 bytes with the arguments 0xC, 0..9 and 0xD, which the clock record decoder of this document
already ignores (a digit outside a record is dropped; a start byte of one record discards an open record of the other kind; a record that ends with the wrong marker or has a number of digits other than five is dropped).
The values come from the parameters of `wb_soc`: `MEM_TYPE` (0 means block RAM, or unknown when `MEM_EXT = 1`, the record is then not sent), `MEM_KB_LOG2` (0 means the window) and `MEM_AW` (the window, `MEM_AW - 9`):
a board with a block RAM (`MEM_EXT = 0`) needs nothing, the QA7 with the DDR3 sets `QA7_MEM_TYPE = 3` and `QA7_MEM_KB_LOG2 = 18` (the MT41J128M16, 256 MB). `wb_panel` has the parameters `MEM_TYPE`, `MEM_KB_LOG2` and `WIN_KB_LOG2`.
A board with an SDR SDRAM sets type 2 and its size the same way (see [mem_ctrl.md](mem_ctrl.md)), one with the embedded PSRAM type 4 (`wb_psram`, 4 MB is `12`). The host: `PanelState.mem_type / mem_name / mem_bytes / win_bytes / mem_text` (`DDR3 256 MB, window 2 MB`;
`block RAM 16 KB` when the window is all of the memory), `pp.memory_record(...)` builds one, the WebSocket `info` has `memory`, `memory_bytes` and `window_bytes` (`null` for a bitstream that does not send the record), the WebUI shows a badge.
Bitstreams built before this record was added do not send it: `cpu11_panel.py info` says `memory not reported`.

**The memory clock record and the cache record (op 7, the clock record with a kind digit in front).** Both are `0xFA`, a **kind** digit, five digits, `0xFB`: six digits instead of the five of the clock record,
so a host that does not know them drops them (wrong number of digits) and nothing else changes. They follow the memory record and are sent only if the memory record is.
Kind 1, the **memory clock**: the clock that counts the latency (`lat_max`, `slow`) in units of 10 kHz: the clock of the SDRAM controller (Nano 20K, 54.00 MHz in the `_sdram_27` targets: the SoC runs at half of it) or `ui_clk` of the DDR3 (QA7, 100 MHz; **with `QA7_DDR3_CDC = 1` the latency counters count SoC clocks, but the record still says 100 MHz**, so the nanoseconds of `stats` are wrong there, see [ddr3.md](ddr3.md)), or the system clock of the Nano 9K PSRAM targets (22.5 .. 31.5 MHz; the controller runs on it).
It is what turns the clocks of the statistics record into nanoseconds (`cpu11_panel.py stats`: `longest access 79 clocks = 1463 ns`); without it the host assumes 10 ns (DDR3) or, for an SDRAM, the system clock.
Kind 2, the **cache**: `ll bb w`: `ll` log2 of the number of lines, `bb` the words of the memory per line (the burst length, BL), `w` log2 of the bytes of such a word; the line is `bb << w` bytes, the cache `2**ll` lines
(Nano 20K: 9, 4, 2: 512 lines of 16 bytes, 8 KB; QA7: 11, 8, 1: 2048 lines of 16 bytes, 32 KB). `wb_panel` has the parameters `MEM_10KHZ`, `CACHE_AW`, `CACHE_BL`, `CACHE_WB2` (0: not sent), `wb_soc` `MEM_10KHZ`, `MEM_CACHE_AW`,
`MEM_CACHE_BL`, `MEM_CACHE_WB2`. The host: `PanelState.mem_clock_mhz`, `cache_lines`, `cache_line_bytes`, `cache_bytes`, `cache_text`; `info` prints `memory SDRAM 8 MB, window 64 KB, clock 54 MHz` and `cache 8 KB, 512 lines of 16 bytes, BL 4`;
the WebSocket `info` has `memory_clock_mhz`, `cache`, `cache_bytes` and the WebUI shows them in the badges.

**The statistics record (op 0 arg 2 to ask, op 7 markers 0xE and 0xF, nibbles in op 3).** Counters that change all the time are not sent on their own: the host asks (`0x82`) and gets one record,
`0xFE`, the **type** and the **nibbles** (each a byte `0xB0 | n`, hex, the most significant first), `0xFF`. The values are captured in one clock at the request, so the fields belong together.
Type 1, **the cache counters of `wb_ddr3`**, 36 nibbles = hits, misses, evictions (write-backs of a dirty line), slow accesses (32 bit each) and the longest access (16 bit), in this order;
the latency is counted in clocks of the DDR3 interface (`ui_clk`, 10 ns at 100 MHz) from the capture of a request to the acknowledge, and `slow` counts the accesses over `SLOW_THR` (62) clocks, see [ddr3.md](ddr3.md).
The counters run from the configuration of the FPGA to the next, they are not cleared by a CPU reset (the host computes differences; the longest access is a maximum since the configuration).
The record has 39 bytes, so a channel FIFO of `wb_uart_mux` (64 bytes, the rest is dropped) would overflow if it came together with INFO and a report of everything: the bytes of the record are **paced at the link rate**
(`STAT_GAP`, set by `wb_soc` to the time of one byte of the link as `wb_dbg` does). `wb_panel` has the parameters `STAT_TYPE` (0 - none), `STAT_NIBBLES`, `STAT_GAP` and the input `stat_i` (256 bits, the lowest `4 * STAT_NIBBLES` are used);
`wb_soc` has `PANEL_STAT_TYPE`, `PANEL_STAT_NIBBLES` and the input `panel_stat_i`, which the QA7 top connects to `{cnt_hit, cnt_miss, cnt_evict, cnt_slow, lat_max}` when the DDR3 is the RAM, and which the Nano 20K (SDRAM) and Nano 9K (PSRAM) tops connect the same way when their RAM is external (the other targets tie it to 0).
An old host sees only op 3 bytes and op 7 bytes with the arguments 0xE and 0xF, which it ignores. The host: `PanelClient.read_stats()` asks and waits, `PanelState.stats` (a dict `hits, misses, evictions, slow, lat_max`), `pp.stats_text()`;
`cpu11_panel.py stats [--watch SECONDS] [--interval 1]` prints it (and the rates between the lines with `--watch`); `serve` asks three times at the start whether there is a record and then every second, the WebSocket
message has `"stats"` (the dict or `null`) and `"stats_text"`, and the WebUI shows a line under the badges. `serve --demo qa7_ddr3` simulates a board with the DDR3 and running counters.

Example: LED10 is bit 2 of nibble 2, a frame `0x20 | v` with `v` bit 2 set, so `0x24`. A virtual press of key 4 is
nibble 1, value 1: `0x51`. A byte equal to the multiplexer escape (0x10) is escaped by `wb_uart_mux` and is
transparent here.

## Host tools

`tools/cpu11_mux.py run PORT --channels 4 --link-dir /tmp/cpu11` creates `/tmp/cpu11/ch3` for the panel.

```sh
tools/cpu11_panel.py info            # board qa7, CPU f11, system clock 100 MHz, 15 LEDs, 10 keys
                                     # memory DDR3 256 MB, window 2 MB
tools/cpu11_panel.py show            # LEDs and keys, MSB first, * = lit / pressed
tools/cpu11_panel.py stats           # DDR3 cache counters: cache: 1000 hits, 50 misses (hit rate 95.2 %), 20 write-backs, longest access 57 clocks = 570 ns, 0 slow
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
 "info": {"board": "qa7", "cpu": "f11", "pll_mhz": 100, "leds": 15, "keys": 10,
          "memory": "DDR3", "memory_bytes": 268435456, "window_bytes": 2097152},
 "leds": [0, 0, 1, ...], "keys": [0, 1, ...], "virtual": [false, true, ...], "labels": {}}
```

`leds` and `keys` are indexed by signal number (index 10 is LED10), `null` for a signal not received yet; `keys` are the
effective keys (physical OR virtual), `virtual` are the keys held through the server; `link` is false when the panel does
not answer the periodic request. Errors: `{"type": "error", "message": "..."}`. Client to server (a JSON object):

| Message | Effect |
|---------|--------|
| `{"cmd": "press", "key": 3}` | hold key 3 (a switch: it stays pressed after the client leaves) |
| `{"cmd": "press", "key": 3, "momentary": true}` | hold key 3 as a push button: the server releases it when this client disconnects or releases it (a closed browser tab must not hold the reset) |
| `{"cmd": "release", "key": 3}` / `{"cmd": "release"}` | release key 3 / all virtual keys |
| `{"cmd": "tap", "key": 3, "ms": 200}` | press and release after `ms` (1..5000), other held keys stay |
| `{"cmd": "keys", "mask": 5}` | set all virtual keys |
| `{"cmd": "refresh"}` | ask the panel for INFO and all nibbles |

The server holds the virtual presses itself (no state file), and if the FPGA was reset and lost them (a key it holds
shows as released in a report) it sends them again.

## Verification

| Check | Command | Result |
|-------|---------|--------|
| QA7 board, `vm2_mux` at 95 MHz, bridge with 4 channels | `cpu11_panel.py info/show/tap/hold/keys/release`, `serve` with a WebSocket client, `board_link_test.py` | INFO correct (qa7, vm2, 95 MHz, 8 LEDs, 6 keys); a tap of key 0 (SW1) and of key 5 (SW2) resets the PDP-11 (reset LEDs lit, banner again); virtual keys held and released; out-of-range key refused; the link test passes with the panel active (console, ESC, resets, echo) |
| SoC with the panel (vm2, `sim_vm2_panel`): INFO, LED nibbles equal the SoC LEDs, virtual key 0 resets the PDP-11 and is reported | `fusesoc run --target=sim_vm2_panel yshestakov:wb:wb_soc` | 16 checks OK |
| WebUI: page logic (quickjs), board files, page against script, served files; momentary release in the server | `.venv/bin/python -m unittest tools/test_panel_web.py tools/test_panel_server.py` | 47 tests OK; 7 of 7 mutations of the page logic and 4 of 4 of the momentary release caught; DOM glue not run in a browser |
| controller, two sizes (8/5 and 15/10) against a host model | `fusesoc run --target=sim yshestakov:wb:wb_panel` | PASS; 10 of 12 mutations caught, the other two have no observable effect |
| web server: real aiohttp server and WebSocket clients against the model of the panel, the `serve` command | `.venv/bin/python -m unittest tools/test_panel_server.py` | 21 tests OK; 9 of 9 mutations caught |
| host software: codec, client and CLI against a model of the panel (PTY), cross check with the RTL bytes | `CPU11_PANEL_SIM_DIR=<sim_dump-icarus dir> .venv/bin/python -m unittest tools/test_panel_proto.py` | 29 tests OK; 10 of 10 mutations of the Python caught |

The RTL dump comes from `fusesoc run --target=sim_dump yshestakov:wb:wb_panel`
(`panel_from_fpga.hex`, `panel_to_fpga.hex`, `panel_expect.txt`).

## Summary

| Question | Answer |
|----------|--------|
| What | `wb_panel`: the LEDs and keys of a board over channel 3 of the serial link (a request / answer protocol, the sizes learned from the board), `tools/cpu11_panel.py` (info, keys, stats, hold, release) and the WebUI of `tools/panel_web` |
| Boards | the QA7 (8 LEDs, 6 keys), the DE0 (10 LEDs, 13 keys: switches and buttons, effective value = board OR virtual), the Tang Nano 20K, the Nano 9K (6 LEDs, 2 keys); the memory record reports the RAM, the clock and the cache counters |
| Not done | the 7-segment display (a separate channel and block), the physical buttons and LEDs of the Gowin boards |
