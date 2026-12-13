# Board: QMTech QA7 (Artix-7 XC7A35T)

Core `yshestakov:boards:qa7`, directory `boards/qa7/`. The board is the QMTech XC7A35T DDR3 core board with the
daughter board (LEDs, buttons, 3 seven-segment digits, CP2102 USB-UART). The pins are those of
`xen/qa7` of cpu11; the top is a new `qa7_top` around the generic [`wb_soc`](architecture.md).

| File | Origin |
|------|--------|
| `rtl/qa7_top.v` | new, based on `xen/qa7/rtl/qa7_top.v` of cpu11 (same ports) |
| `rtl/xpll.v` | copied unchanged from cpu11 (MMCM wrappers for 50 .. 200 MHz, one per `CONFIG_PLL_n` macro) |
| `syn/qa7.xdc` | copied unchanged from cpu11 (pins, clock, config voltage) |
| `syn/impl_strategy.tcl` | copied from cpu11: Vivado strategy `Performance_ExplorePostRoutePhysOpt` |

## Target `vm2_mux`

The 1801BM2 SoC at **105 MHz** with the console over the multiplexed link, running the PDP-11 test
program (`lib/soc/tst/vm2.mem`, loaded into the block RAM by `$readmemh`).

```mermaid
flowchart LR
    subgraph PC
        TOOL["cpu11_mux.py<br/>PTY per channel"]
    end
    subgraph "QA7 board"
        CP["CP2102<br/>USB-UART"]
        subgraph FPGA["XC7A35T"]
            MUX["wb_uart_mux<br/>921053 baud"]
            VC["wb_uart_vc<br/>PDP-11 console"]
            SOC["wb_soc<br/>vm2, 16 KB RAM"]
            ECHO["ch2 echo"]
            DROP["ch1 discard"]
        end
        UI["LEDs, 7-segment,<br/>SW1 reset button"]
    end
    TOOL <-- "/dev/ttyUSB0" --> CP
    CP <-- "RXD, TXD" --> MUX
    MUX <-- "ch0" --> VC --> SOC
    MUX <-- "ch2" --> ECHO
    MUX -- "ch1" --> DROP
    SOC --> UI
```

- **Clock:** the 50 MHz oscillator feeds the MMCM `qa7_pll105` (105 MHz, two phases). `wb_rst` gets the system
  clock as its oscillator clock (`OSCCLK = SYSCLK`), so its millisecond counters are correct; the original
  top fed 105 MHz into counters that assumed 50 MHz.
- **Link baud rate:** `QA7_LINK_BAUD = 921000`, so that `105 MHz / 921000` is exactly 114 clocks per bit;
  the real rate is 921053 baud, 0.06 % from the 921600 the host uses. (A request for 921600 would be rounded
  down to 113 clocks, 0.8 % fast.)
- **Console channel 0:** `wb_uart_vc`, DL11 registers at 177560, paced at 115200 baud.
- **Channel 2** is an **echo**: bytes sent to channel 2 come back. It is a link test that needs no PDP-11,
  not the final supervisor console. **Channel 1** discards what it receives and sends nothing.
- **Buttons:** SW1 (`qa7_button[0]`) is the reset button: a short press is a warm reset, held for about a
  second a power reset (see the oscillator note above: the times are now real). The mux commands `ESC 0xFE` /
  `ESC 0xFD` do the same. The other buttons and SW2 are not used.
- **LEDs / display:** `qa7_led[5:0]` show the `wb_soc` status bits (timer enable, slow clock, halt,
  ACLO, DCLO, system reset ...: `leds[5:0]` of `wb_soc`), the seven-segment digits show the first three bytes of the two
  `wb_gpio` display registers, written by the program at 177700. The PMOD pins `qa7_gpio1[1:0]` carry the 1 µs and 1 ms strobes.
- **Timer:** `ena_timer = 1` as in the simulation. The original qa7 top had it at 0.
- **Not connected:** DDR3 and SDRAM, SPI flash, SD card, VGA, I2C, the other GPIO. The RAM is 16 KB of block RAM.

## Build

```sh
. /opt/xilinx/Vivado/2023.2/settings64.sh
fusesoc --config fusesoc.conf run --build-root /tmp/qa7 --target=vm2_mux yshestakov:boards:qa7
# bitstream: /tmp/qa7/yshestakov_boards_qa7_0.1.0/vm2_mux-vivado/yshestakov_boards_qa7_0.1.0.runs/impl_1/qa7_top.bit
```

Do not run several Vivado builds at once (the router has crashed that way before). A build takes a few minutes.

### Result of the build (Vivado 2023.2, 2026-12-13)

| | |
|---|---|
| Timing | all constraints met: setup WNS **+0.212 ns**, hold WHS **+0.059 ns**, 0 failing endpoints of 2469 |
| Resources | 1854 slice LUTs (8.9 %), 948 registers (2.3 %), 4 block RAM tiles (8 %) |
| Test image | `$readmem data file 'test.mem' is read successfully` in the synthesis log |
| Synthesis warnings | unconnected inputs (unused buttons, `wb_sel_i` of `wb_gpio`, `rq[2]` of the vm2 PLI) and a note about a set/reset register in `wb_vic`; no critical warnings, no latches |

**Not tested on the board.** The bitstream was built and checked for timing; it has not been loaded.

## Run it

Programming and the first test are described here, they have not been done:

```sh
# program the FPGA over JTAG (the generated script of the edalize backend does the same):
fusesoc --config fusesoc.conf run --build-root /tmp/qa7 --target=vm2_mux --run yshestakov:boards:qa7

# the host side, the USB-UART of the board:
.venv/bin/python tools/cpu11_mux.py run /dev/ttyUSB0 --link-dir /tmp/cpu11
screen /tmp/cpu11/ch0       # the PDP-11 console: "Press zero to start PI calculation.."
```

Expected, in this order:
1. after configuration the script prints `link synchronised` (the multiplexer sent `ESC 0xFF`);
2. channel 0 shows the banner of the test program; typing `0` gives the next prompt;
3. bytes typed into `/tmp/cpu11/ch2` come back (the echo);
4. SW1 restarts the program, `kill -USR1 <pid of cpu11_mux.py>` does the same through the link.

`/dev/ttyUSB0` needs the group `dialout` (or `sudo`).

If the link does not synchronise: check that nothing else holds the port, and look at the two baud rates
(the script uses 921600 by default, which is within 0.06 % of the FPGA).
