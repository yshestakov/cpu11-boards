# Board: QMTech QA7 (Artix-7 XC7A35T)

Core `yshestakov:boards:qa7`, directory `boards/qa7/`. The board is the QMTech XC7A35T DDR3 core board with the
daughter board (LEDs, buttons, 3 seven-segment digits, CP2102 USB-UART). The pins are those of
`xen/qa7` of cpu11; the top is a new `qa7_top` around the generic [`wb_soc`](architecture.md).

| File | Origin |
|------|--------|
| `rtl/qa7_top.v` | new, based on `xen/qa7/rtl/qa7_top.v` of cpu11 (same ports) |
| `rtl/xpll.v` | copied from cpu11 (MMCM wrappers for 50 .. 200 MHz, one per `CONFIG_PLL_n` macro); `qa7_pll80` (VCO 1000 MHz, divide 12.5) was added here |
| `syn/qa7.xdc` | copied unchanged from cpu11 (pins, clock, config voltage) |
| `syn/impl_strategy.tcl` | copied from cpu11: Vivado strategy `Performance_ExplorePostRoutePhysOpt` |

## Clocks of the seven CPUs (summary)

The clock of each target is one of the MMCM wrappers of `xpll.v` (50 MHz oscillator in). The table gives, for each CPU, the **highest clock at which a target of this
repository met timing and was tested on the board**, without and with the debug module [`wb_dbg`](wb-dbg.md) (`QA7_DEBUG=1`). Slack is the Vivado 2023.2 setup (WNS) / hold (WHS) slack
of the routed design in ns; all targets have 0 failing endpoints and no critical warning.

| CPU | without `wb_dbg`: clock, target | WNS / WHS | with `wb_dbg`: clock, target | WNS / WHS | Clock of the original cpu11 project (`xen/qa7`) |
|-----|---------------------------------|-----------|------------------------------|-----------|---------------------------------------------|
| vm1 | **125 MHz**, `vm1_mux` | +0.041 / +0.071 | **100 MHz**, `vm1_mux_debug_100` (50 MHz: `vm1_mux_debug`) | +0.367 / +0.036 (50 MHz: +4.868 / +0.040) | 125 MHz |
| vm2 | **100 MHz**, `vm2_mux_100` (recommended 95 MHz, `vm2_mux`) | +0.003 / +0.083 (95 MHz: +0.145 / +0.081) | **95 MHz**, `vm2_mux_dbg` | +0.130 / +0.032 | 105 MHz |
| vm3 | **85 MHz**, `vm3_mux_85n` (strategy `Performance_NetDelay_low`; 80 MHz: `vm3_mux_80`, 75 MHz: `vm3_mux`) | +0.047 / +0.036 (80 MHz: +0.054 / +0.031, 75 MHz: +0.679 / +0.047) | **85 MHz**, `vm3_mux_dbg_85n` (80 MHz: `vm3_mux_dbg_80`, 75 MHz: `vm3_mux_dbg`) | +0.106 / +0.025 (80 MHz: +0.148 / +0.040, 75 MHz: +0.421 / +0.025) | 85 MHz (misses the timing by 0.1 ns with FuseSoC and the default strategy, 75 MHz is used) |
| lsi | **85 MHz**, `lsi_mux` | +0.583 / +0.047 | **85 MHz**, `lsi_mux_debug_85` (75 MHz: `lsi_mux_debug`) | +0.175 / +0.023 (75 MHz: +0.869 / +0.072) | 85 MHz |
| am4 | **90 MHz**, `am4_mux_90` (85 MHz: `am4_mux`) | +0.209 / +0.094 (85 MHz: +0.465 / +0.072) | **90 MHz**, `am4_mux_dbg_90x` (strategy `Performance_ExtraTimingOpt`; 85 MHz: `am4_mux_debug`) | +0.074 / +0.104 (85 MHz: +0.158 / +0.038) | 85 MHz |
| t11 | **75 MHz**, `t11_mux` | +0.931 / +0.093 | **75 MHz**, `t11_mux_debug` | +0.432 / +0.039 | (new target, 75 MHz) |
| f11 | **115 MHz**, `f11_mux_115` (100 MHz: `f11_mux`) | +0.207 / +0.034 (100 MHz: +0.420 / +0.024) | **110 MHz**, `f11_mux_dbg_110` (100 MHz: `f11_mux_debug`) | +0.014 / +0.049 (100 MHz: +0.213 / +0.060) | 100 MHz |

**The slack of the seven plain targets (the first slack column) was rebuilt on 2026-12-19**, after the panel got the memory record ([panel.md](panel.md)): the new logic of `wb_panel` moved the placement and
the slack by up to 0.2 ns (the vm2 at 100 MHz is down to +0.003 ns, the vm3 at 85 MHz to +0.047 ns, all still met, 0 failing endpoints); the same sources reproduce the same numbers. The numbers in brackets and the
columns of the targets with `wb_dbg` are from the earlier builds and were not rebuilt; they may differ by the same amount.

Boot variants (`*_boot`, bootstrap loader and reader) have the clock of the plain target of the CPU. Hardware tests of every target in the table: the link test
(`tools/board_link_test.py`) for the plain ones, `tools/board_dbg_test.py` (soak for the vm1 at 100 MHz and the others) for the ones with `wb_dbg`; see the sections below and in [wb-dbg.md](wb-dbg.md).

**This is the best clock tried, not the maximum of the CPU.** For the lsi (85 MHz) and the t11 (75 MHz) the clock is the one of the original project and nothing higher was built here; the vm2 with `wb_dbg` was not tried above 95 MHz. What was tried above the clocks of the table:

| CPU, variant | Clock | Result |
|--------------|-------|--------|
| vm1, without `wb_dbg` | 125 MHz | met (critical path in the vm1 core, `mj_reg`, thin margin: 41 ps, 54 ps before the panel memory record) |
| vm1, with `wb_dbg` | 125 MHz | **not met**: -0.735 ns (default strategy), -0.495 ns (`Performance_NetDelay_low`); the path is in `wb_dbg` (the write-watch comparator, `wh0_v_reg`). 100 MHz met. The ceiling with the present RTL is about 105 MHz |
| vm2, without `wb_dbg` | 100 MHz | met only with the strategy `Performance_NetDelay_low` (+0.003 ns, +0.031 ns before the panel memory record; the default strategy gives -0.096 ns), see "Target `vm2_mux_100`" |
| vm2, without `wb_dbg` | 105 MHz | **not met**, by 7 ps after a one-gate change (`vm2_mux_105`, `vm2_mux_105_nosw2`) |
| am4, without `wb_dbg` | 95 MHz | **not met**: -0.197 ns (default strategy, 7 failing endpoints), -0.105 ns (`NetDelay_low`), -0.086 ns (`ExtraTimingOpt`); the path is in the microcode ROM / sequencer of the am4. 90 MHz met |
| am4, with `wb_dbg` | 90 MHz | **not met** with the default strategy (-0.055 ns, 3 failing); **met** with `ExtraTimingOpt` (+0.074 ns, used) and with `NetDelay_low` (+0.044 ns). 95 MHz: -0.106 ns (default), -0.197 ns (`NetDelay_low`) |
| f11, without `wb_dbg` | 120 MHz | **not met**: -0.205 ns (default), -0.017 ns (`NetDelay_low`, 3 failing endpoints); 125 MHz: -0.384 ns (default), -0.462 ns (`NetDelay_low`). 115 MHz met. The path is in the MMU RAM (`mmu/mrx`) |
| f11, with `wb_dbg` | 115 MHz | **not met**: -0.331 ns (default), -0.518 ns (`NetDelay_low`), -0.242 ns (`ExtraTimingOpt`), paths in `wb_dbg`; 125 MHz: -0.977 ns. 110 MHz met (thin: +0.014 ns) |
| vm3, without `wb_dbg` | 85 MHz | **not met** with the default strategy, by 0.1 ns (the original project, built with FuseSoC); **met with `Performance_NetDelay_low`** (+0.047 ns, +0.152 ns before the panel memory record, and +0.106 ns with `wb_dbg`); 80 MHz with the default strategy: met (+0.054 ns) |

Notes:

- **The speed of a CPU follows the clock.** The vm1 demo loop runs 1,000,000 iterations/s at 50 MHz and 1,999,000 at 100 MHz (measured on the board).
- **The slack at a clock does not tell the highest clock.** The vm1 had +4.868 ns at 50 MHz, which would suggest about 66 MHz, and it closes timing at 100 MHz (the tools stop optimising when
  the constraint is met). The only way to know is to build at the higher clock.
- **`wb_dbg` costs clock on the vm1 (125 to 100 MHz) and the f11 (115 to 110 MHz)**; in both cases the failing paths are inside `wb_dbg` (comparators, `sticky_a`, `hit_addr`). For the lsi (85 MHz), the vm3 (85 MHz, strategy `NetDelay_low`) and the am4 (90 MHz, but it needs `ExtraTimingOpt`) it was tried at the clock of the plain target and met timing,
  with a similar or smaller slack (lsi +0.583 to +0.175, am4 +0.209 to +0.074, vm3 +0.047 plain and +0.106 with it: the placement is luck at this margin); for the vm2, t11 the clock with it is the same as without it (vm2 +0.145 to +0.130).
  The slack is not monotonic: the plain vm3 at 80 MHz has less slack (+0.054) than the one with `wb_dbg` (+0.148), the tools stop optimising when the constraint is met; the strategy matters as much as the clock (vm3 at 85 MHz: -0.1 ns with the default one, met with `NetDelay_low`).
  Whether the vm2 with `wb_dbg`, the lsi and the t11 would close timing at a higher clock than listed was not tried. Implementation strategies tried: the default `Performance_ExplorePostRoutePhysOpt`, `Performance_NetDelay_low` (`syn/impl_strategy_100.tcl`) and `Performance_ExtraTimingOpt` (`syn/impl_strategy_extra.tcl`, target suffix `x`); none is best for all: they differ by 0.1 to 0.2 ns on the same design.
- The link divisor follows from `QA7_SYS_CLOCK` and `QA7_LINK_BAUD` (see the sections below); every clock in the table gives a rate within 0.5 % of 921600 baud (80 MHz: `QA7_LINK_BAUD=919000`, divisor 87, 919540 baud, -0.22 %).
- Tests on the board for the entries added on 2026-12-18: `lsi_mux`, `vm3_mux_80` and `vm3_mux_85n` `tools/board_link_test.py` (echo of 20000 random bytes, warm and power reset, PI with 30, 100 digits), `am4_mux_90`, `f11_mux_115` `tools/board_link_test.py` (PI with 100 digits), `am4_mux_dbg_90x`, `f11_mux_dbg_110` `tools/board_dbg_test.py --soak` (0 bad), `lsi_mux_debug_85`, `vm3_mux_dbg_80`, `vm3_mux_dbg_85n` and `vm1_mux_debug_100` `tools/board_dbg_test.py --soak` (0 bad).

## Target `vm2_mux`

The 1801BM2 SoC at **95 MHz** with the console over the multiplexed link, running the PDP-11 test
program (`lib/soc/tst/vm2.mem`, loaded into the block RAM by `$readmemh`).

```mermaid
flowchart LR
    subgraph PC
        TOOL["cpu11_mux.py<br/>PTY per channel"]
    end
    subgraph "QA7 board"
        CP["CP2102<br/>USB-UART"]
        subgraph FPGA["XC7A35T"]
            MUX["wb_uart_mux<br/>922330 baud"]
            VC["wb_uart_vc<br/>PDP-11 console"]
            SOC["wb_soc<br/>vm2, 16 KB RAM"]
            ECHO["ch2 echo"]
            DROP["ch1 discard"]
        end
        UI["LEDs, 7-segment,<br/>daughter board SW1<br/>= reset button"]
    end
    TOOL <-- "/dev/ttyUSB0" --> CP
    CP <-- "RXD, TXD" --> MUX
    MUX <-- "ch0" --> VC --> SOC
    MUX <-- "ch2" --> ECHO
    MUX -- "ch1" --> DROP
    SOC --> UI
```

- **Clock:** the 50 MHz oscillator feeds the MMCM `qa7_pll95` (95 MHz, two phases). `wb_rst` gets the system
  clock as its oscillator clock (`OSCCLK = SYSCLK`), so its millisecond counters are correct; the original
  top fed the system clock into counters that assumed 50 MHz.
- **Why 95 MHz:** the vm2 core has no margin at 105 MHz. The first build at 105 MHz closed timing (+0.212 ns), but after a
  one-gate change (the SW2 reset input) it missed by 7 ps on a half-cycle path inside the core (`ea_trdy0` to `wb_iak`).
  The SW2 input is not the cause: it is synchronized inside `wb_rst` and is on none of the failing paths. A comparison of two
  105 MHz builds (targets `vm2_mux_105` and `vm2_mux_105_nosw2`, which defines `QA7_NO_SW2`) gave WNS -0.011 ns with SW2
  and -0.153 ns without it, both on paths from `ea_trdy1_reg` in the core: the result is placement noise. 95 MHz is another
  PLL of `xpll.v`; it closed with +0.145 ns.
- **Panel (channel 3):** `QA7_PANEL = 1` (default) puts the virtual GPIO panel on channel 3, see [panel.md](panel.md): 8 LEDs
  of the SoC and 6 keys (SW1..SW5, SW2). Builds with the panel: `vm2_mux` (95 MHz) WNS +0.320 ns, `t11_mux` +1.025 ns.
  Run the bridge with the default `--channels 4`. Tested on the board with `vm2_mux`: INFO, LEDs, virtual keys, key 0 and key 5 reset the PDP-11.
- **Link baud rate:** `QA7_LINK_BAUD = 922000`, so that `95 MHz / 922000` is 103.04, rounded down to 103 clocks per bit;
  the real rate is 922330 baud, 0.08 % from the 921600 the host uses.
- **Console channel 0:** `wb_uart_vc`, DL11 registers at 177560, paced at 115200 baud.
- **Channel 2** is an **echo**: bytes sent to channel 2 come back. It is a link test that needs no PDP-11,
  not the final supervisor console. **Channel 1** discards what it receives and sends nothing.
- **Buttons:** there are two reset buttons, either one works (both active low, the design uses their AND):
  **SW1 of the daughter board** (`qa7_button[0]`, pin B7) and **SW2 of the core board** (`qa7_reset_n`, pin K5, 4.7 kΩ
  pull-up, the button pulls it to ground). A short press is a warm reset, held for about a second a power reset (the
  times are real, see the oscillator note above). The mux commands `ESC 0xFE` / `ESC 0xFD` do the same without any
  button. The other daughter-board buttons are not used. **SW2 of the core board is confirmed on the board**
  (see the test section); SW1 of the daughter board has not been pressed.
  **Do not press SW1 of the core board: it is `PROG_B` and erases the FPGA configuration** (the bitstream is loaded
  over JTAG into SRAM, it is not in the flash); the board stays blank until it is programmed again.
- **LEDs / display:** `qa7_led[5:0]` show the `wb_soc` status bits (timer enable, slow clock, halt,
  ACLO, DCLO, system reset ...: `leds[5:0]` of `wb_soc`), the seven-segment digits show the first three bytes of the two
  `wb_gpio` display registers, written by the program at 177700. The PMOD pins `qa7_gpio1[1:0]` carry the 1 µs and 1 ms strobes.
- **Timer:** `ena_timer = 1` as in the simulation. The original qa7 top had it at 0.
- **Not connected:** DDR3 and SDRAM, SPI flash, SD card, VGA, I2C, the other GPIO. The RAM is 16 KB of block RAM.

## Targets `vm3_mux` and `am4_mux` (other CPUs)

The same SoC and link with the PI test program, for two more CPUs. The board top takes the RAM size and the position of
the display registers per CPU (macros `QA7_MEM_AW`, `QA7_GPIO_ADDR`, `QA7_GPIO_AMASK`, `QA7_GPIO_SEL`), the board images
come from the flags `image_vm3` and `image_am4`.

| | `vm3_mux` | `am4_mux` |
|---|---|---|
| Clock | 75 MHz (`qa7_pll75`), as the old `soc_qa7` | 85 MHz (`qa7_pll85`), as the old `soc_qa7` |
| RAM | 32 KB (`MEM_AW = 14`), display registers at 177714, select bit 1 | 16 KB, display registers at 177700 |
| Link | divisor 81 (`QA7_LINK_BAUD` 925000), 925926 baud, +0.47 % | divisor 92 (921600), 923913 baud, +0.25 % |
| Timing (Vivado 2023.2) | met: setup **+0.679 ns**, hold **+0.047 ns**, 0 failing of 4334 | met: setup **+0.465 ns**, hold **+0.072 ns**, 0 failing of 2004 |
| Resources | 2765 LUTs (13.3 %), 1785 registers | 839 LUTs (4.0 %), 548 registers |
| Image / ROM | `test.mem` read in synthesis | `mc.rom` (microcode) and `test.mem` read in synthesis |
| `tools/board_link_test.py` | **all nine checks passed** | **all nine checks passed** |
| 1,000,000 random bytes through the channel 2 echo | no bad chunk (21.1 s) | no bad chunk (21.3 s) |
| 100 digits of PI calculated by the CPU | correct (1.2 s) | correct (1.2 s) |

Tested on the board on 2026-12-14: each bitstream was loaded in turn and the link test run. The am4 console shows its own banner
(`AM4 cpu, 16K`), the vm3 one has none. The 50 Hz timer counted in both. Not tested: the display registers and LEDs, the SW2
reset button, the bootstrap loader on these two (simulation only), the old vm3 debug register at 177710 (not implemented),
temperature or hours of running.

## Targets `f11_mux`, `t11_mux`, `f11_boot` and `t11_boot` (F11 and T-11)

The last two CPUs on the board, with the clocks of the old `soc_qa7` of cpu11. The board top got three more per-CPU macros
(`QA7_CPU_REGS`, `QA7_ACK_UNMAPPED`, `QA7_START`) for the T-11: IREQ/IVEC at 177700 and the display registers at 177710,
unmapped addresses acknowledged (no bus timeout), and the start word 5 that is the BSEL pins (start at address 0).

| | `f11_mux` | `f11_boot` | `t11_mux` | `t11_boot` |
|---|---|---|---|---|
| CPU, clock | F11 at 100 MHz | F11 at 100 MHz | T-11 at 75 MHz | T-11 at 75 MHz |
| RAM | 32 KB, display registers at 177714 (select bit 0) | same | 16 KB | 16 KB |
| Link | divisor 108 (925000), 925926 baud, +0.47 % | same | divisor 81 (925000), 925926 baud | same |
| Image | PI test program | loader, 32 KB layout (`7FE4` = 077744) | the t11 test program | loader, `JMP @#037744` at 0 |
| Reader on channel 1 | no | yes | no | yes |
| Timing (Vivado 2023.2) | met: setup **+0.420**, hold **+0.024** | met: **+0.343** / **+0.072** | met: **+0.931** / **+0.093** | met: **+0.656** / **+0.071** |
| Resources | 4058 LUTs | 4125 LUTs | 1421 LUTs | 1493 LUTs |
| Read in synthesis | `000.rom`, `001.rom`, `002.rom`, image | same | image | image |

For the loader targets serve `boot_test32.tape` (F11) and `boot_test_wait.tape` (T-11, whose program ends in `WAIT`: a reset
that catches the T-11 model in a spinning loop can deadlock it, see [bootloader.md](bootloader.md)).

**Test on the board (2026-12-14):** all four bitstreams were loaded in turn.

| | Result |
|---|---|
| `f11_mux`, `tools/board_link_test.py` | all nine checks passed (echo of 20000 bytes, resets over the link, `0`, PI digits); 1,000,000 echoed bytes without a bad chunk and 100 correct digits of PI |
| `f11_boot`, `tools/board_boot_test.py` | the first load, ten loads in a row, and three loads alternating two tapes on the same loader: all passed |
| `t11_mux`, `tools/board_link_test.py --program t11` | all checks passed: channel 2 echo, both messages after a warm and a power reset, the console echoes all 256 byte values (interrupt-driven receive and transmit through `wb_vic` and the coded priority pins), channel 1 silent |
| `t11_boot` with the `WAIT`-ending tape (`boot_test_wait.tape`) | the first load, ten loads in a row and three loads alternating two tapes: all passed |
| `t11_boot` with the ordinary tape (program ends in `BR .`), one reset each | **7 of 12 resets failed**: the T-11 did not restart |

**The T-11 restart problem is real on the board.** After a reset the T-11 comes back only if the reset does not arrive in the middle of one
of its bus cycles: in the pin-level simulation a scan of the DCLO arrival time against a `BR .` loop (one bus cycle every 12 clocks) shows
a deadlock for 6 consecutive phases out of every 12, and none for the other 6; on the board 7 of 12 resets failed with the spinning loop and
about 1 of 10 with the t11 test program's echo loop (the link check repeats a reset up to six times and prints the number of attempts).
The T-11 start sequence issues bus cycles before it clears `BCLR`, and the core issues no CAS while `BCLR` is asserted, so a reset that
interrupts a bus cycle leaves it waiting forever. Once stuck it stays stuck through further resets until one arrives in the right phase.
No workaround is built in yet; see [bootloader.md](bootloader.md).

## Targets `vm3_boot` and `am4_boot` (bootstrap loader on the other CPUs)

The bootstrap loader and the PC11 reader on channel 1 for the vm3 and the am4, as `vm2_boot` for the vm2 (see below): the
RAM image `boot_vm3.mem` / `boot_am4.mem`, `QA7_READER = 1`. The vm3 uses the 32 KB layout (loader at 077744, tape
`lib/soc/tst/boot_test32.tape`), the am4 the 16 KB one (`boot_test.tape`); both start through the vector 24.

| | `vm3_boot` | `am4_boot` |
|---|---|---|
| Clock, link | 75 MHz, divisor 81 | 85 MHz, divisor 92 |
| Timing (Vivado 2023.2) | met: setup **+0.612 ns**, hold **+0.012 ns**, 0 failing of 4548 | met: setup **+0.288 ns**, hold **+0.049 ns**, 0 failing of 2232 |
| Resources | 2818 LUTs | 906 LUTs |
| Image | `test.mem` starts with `7FE4 00E0` (PC 077744) | `mc.rom`, `test.mem` starts with `3FE4 00E0` (PC 037744) |
| `tools/board_boot_test.py` | **passed** | **passed** |
| 10 loads in a row | all passed | all passed |
| two different tapes loaded alternately by resets | passed (second, first, second) | passed (second, first, second) |

Tested on the board on 2026-12-14. The channel 2 echo still worked with the am4 image (256 byte values). Not tested: the
display registers and LEDs, SW2, long runs. The hold slack of `vm3_boot` is small (12 ps), it is met.

## Target `vm2_boot` (bootstrap loader and paper tape reader)

The same 95 MHz SoC with `READER = 1` and the RAM image `lib/soc/tst/boot_vm2.mem` instead of the PI program: the
CPU starts the [bootstrap loader](bootloader.md) at 037744, which reads a tape from the PC11 reader (177550) that is
channel 1 of the link. The console is still channel 0, channel 2 is still the echo.

| Build result (Vivado 2023.2) | |
|---|---|
| Timing | met: setup **+0.130 ns**, hold **+0.023 ns**, 0 failing endpoints of 2691 |
| Resources | 1905 slice LUTs (9.2 %), 991 registers, block RAM as `vm2_mux` |
| Image | `test.mem` read in synthesis; it holds the start vector `3FE4 00E0` (PC 037744, PSW 340) and the loader at word 1FF2 |
| Board test | **passed**, see below |

```sh
fusesoc --config fusesoc.conf run --build-root /tmp/qa7 --target=vm2_boot yshestakov:boards:qa7
# program the FPGA as described under "Run it", then:
.venv/bin/python tools/cpu11_mux.py run /dev/ttyUSB0 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid \
        --lda lib/soc/tst/boot_test.tape
.venv/bin/python tools/board_boot_test.py --pidfile /tmp/cpu11.pid       # rewinds the tape, resets, expects LOADED @
```

**Test on the board (2026-12-13):** the bitstream was loaded and `tools/board_boot_test.py` run:
- first run: `LOADED CR LF @` on the console 0.1 s after the warm reset, the bridge log shows exactly the tape sent (no more, no less);
- the repeated runs **failed** until the tape got its restore stub (the loader was damaged by the first load, see
  [bootloader.md](bootloader.md)); after reloading the FPGA and with the new 69 byte tape **10 loads in a row passed**;
- a second program (`A SECOND PROGRAM, LOADED FROM ANOTHER TAPE`), then `boot_test.tape`, then the second again, each on
  the same loader after a reset: all printed their text. The channel 2 echo still works (256 byte values).
Not tested: the SW2 button with this image, a long run, tapes near the limit of 214 bytes.

Right after the configuration the loader has already started and asked for its first byte before the host script
was running; nobody answered, so it waits. Reset the PDP-11 once (SW2, or `kill -USR1`) after the bridge is up:
the loader starts again and its request is answered. `tools/board_boot_test.py` does exactly that.

## Target `vm2_mux_100` (100 MHz, experimental)

The same SoC at 100 MHz (`qa7_pll100`, link divisor 108 clocks, 925926 baud, 0.47 % fast). The vm2 core has
half-cycle paths (`ea_trdy0` to `wb_iak`, 4.7 ns of 5.0 ns) and the strategy of the 95 MHz target misses by 96 ps. Two
other Vivado strategies close it, with very little margin:

| Strategy | Setup slack | Hold slack | Timing |
|----------|-------------|------------|--------|
| `Performance_ExplorePostRoutePhysOpt` (the default of this board) | -0.096 ns | +0.096 ns | **not met** |
| `Performance_Explore` | -0.096 ns | +0.096 ns | **not met** |
| `Performance_ExtraTimingOpt` | +0.011 ns | +0.066 ns | met |
| `Performance_NetDelay_low` (**used by the target**, `syn/impl_strategy_100.tcl`) | **+0.031 ns** | +0.047 ns | met, 0 failing endpoints of 2467 |

(Rebuilt on 2026-12-19 after the panel memory record: **+0.003 ns** setup, +0.083 ns hold, met; the table is the experiment of the time.)
Vivado is deterministic for the same sources, so the result repeats; but any change of the design can move it
below zero, as happened at 105 MHz after a one-gate change. Both builds were repeated after the later library
changes (vm1 adapter, reader slot): the numbers did not change because those parts are optimised away when they
are off.

**Test on the board (2026-12-13):** the 100 MHz bitstream was loaded and `tools/board_link_test.py` passed all nine checks
(link synchronised, channel 2 echo including all 256 byte values and 20000 random bytes, warm and power reset over the
link, the banner, typing `0`, PDP-11 calculating and printing 32 correct digits of PI, channel 1 silent). Longer runs:
1,000,000 random bytes through the channel 2 echo with no bad chunk (21 s), and a PI run of 100 digits whose printed
digits are the first 100 digits of PI. The link runs at 925926 baud there (108 clocks per bit), 0.47 % above the 921600 of
the host, which the CP2102 and the script tolerate. Not tested: temperature or voltage margins (the timing slack is
31 ps), the SW2 button at 100 MHz, hours of running. 95 MHz (`vm2_mux`) stays the recommended one because of the margin.

## Build

```sh
. /opt/xilinx/Vivado/2023.2/settings64.sh
fusesoc --config fusesoc.conf run --build-root /tmp/qa7 --target=vm2_mux yshestakov:boards:qa7
# bitstream: /tmp/qa7/yshestakov_boards_qa7_0.1.0/vm2_mux-vivado/yshestakov_boards_qa7_0.1.0.runs/impl_1/qa7_top.bit
```

Do not run several Vivado builds at once (the router has crashed that way before). A build takes a few minutes.

### Result of the build (Vivado 2023.2, 2026-12-13, 95 MHz with SW2 connected)

| | |
|---|---|
| Timing | all constraints met: setup WNS **+0.145 ns**, hold WHS **+0.081 ns**, 0 failing endpoints of 2467 |
| Resources | 1831 slice LUTs (8.8 %), 948 registers (2.3 %), 4 block RAM tiles (8 %) |
| Test image | `$readmem data file 'test.mem' is read successfully` in the synthesis log |
| Synthesis warnings | unconnected inputs (unused buttons, `wb_sel_i` of `wb_gpio`, `rq[2]` of the vm2 PLI) and a note about a set/reset register in `wb_vic`; no critical warnings, no latches |

### Test on the board (2026-12-13, repeated at 95 MHz after SW2 was connected)

The bitstream was loaded over JTAG (Xilinx Platform Cable USB II, "End of startup status: HIGH") and tested through the
CP2102 (`/dev/ttyUSB0`) with `tools/cpu11_mux.py` and `tools/board_link_test.py`. All checks passed:

| Check | Result |
|-------|--------|
| the script synchronises with the multiplexer (`ESC 0xFF` after `ESC 0xFC`) | yes |
| channel 2 echo: text, `ESC`/`0xFF`/`0x80`, all 256 byte values | identical |
| channel 2 echo: 20000 random bytes in 200 byte writes (0.4 s) | identical, 0 bytes lost |
| warm reset over the link (`SIGUSR1`, `ESC 0xFE`) | the PDP-11 restarts, banner `Press zero to start PI calculation..` on channel 0 |
| power reset over the link (`SIGUSR2`, `ESC 0xFD`) | same |
| typing `0` | next prompt `Enter the number of PI-digits fo calculate:` (receive path and interrupts on real hardware) |
| typing `30` and CR | the PDP-11 calculates and prints `31415926535897932384626433832795`, the first 32 digits of PI, correct; `System ticks (50Hz) elapsed: 00001` (the timer interrupt counts) |
| channel 1 | sends nothing back |
| SW2 of the core board, one short press (a watcher on channel 0 was started, the press came 47 s later) | the PDP-11 restarted and printed the banner `Press zero to start PI calculation..`; a short press is a warm reset, the test did not tell a warm from a power reset |

What this does **not** show: the daughter-board SW1 (not pressed; it may not be fitted), a long press (power reset after about a second), the LEDs and the seven-segment display were not looked at; long runs and
many digits were not tried; the link was not stress-tested for throughput (the 20000 byte test was limited by the test,
not the link); the drop counters of the multiplexer are not visible outside the FPGA, so a drop would show only as a mismatch.

## Run it

```sh
# program the FPGA over JTAG with the script that edalize generated (this is what was done):
. /opt/xilinx/Vivado/2023.2/settings64.sh
D=/tmp/qa7/yshestakov_boards_qa7_0.1.0/vm2_mux-vivado
vivado -mode batch -nojournal -log /tmp/pgm.log -source $D/yshestakov_boards_qa7_0.1.0_pgm.tcl \
       -tclargs xc7a35tftg256-1 $D/yshestakov_boards_qa7_0.1.0.bit
# (`fusesoc ... --run` is meant to do the same; in my session it printed nothing, so it is not what was tested)

# the host side, the USB-UART of the board:
.venv/bin/python tools/cpu11_mux.py run /dev/ttyUSB0 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid &
screen /tmp/cpu11/ch0       # the PDP-11 console; kill -USR1 $(cat /tmp/cpu11.pid) gives a warm reset and the banner again

# automatic test of the link and of the PDP-11 (needs the bridge above to run)
.venv/bin/python tools/board_link_test.py --pidfile /tmp/cpu11.pid
```

Expected:
1. the script prints `link synchronised` (the multiplexer answered `ESC 0xFC` with `ESC 0xFF`);
2. channel 0 shows the banner of the test program after a reset (the program prints it once at start, so right
   after configuring the board it was printed before the script was running); typing `0` gives the next prompt;
3. bytes typed into `/tmp/cpu11/ch2` come back (the echo);
4. SW2 of the core board restarts the program (confirmed; SW1 of the daughter board should do the same), `kill -USR1 <pid of cpu11_mux.py>` does the same through the link.

`/dev/ttyUSB0` needs the group `dialout` (or `sudo`).

If the link does not synchronise: check that nothing else holds the port, and look at the two baud rates
(the script uses 921600 by default, which is within 0.06 % of the FPGA).

## microSD slot

The daughter board provides a MicroSD slot to extend MicroSD or TF card. In
this experiment, we used 8GB Micro SDHC card provided by Kingston. The Micro
SDHC card meets the specification of SD V2.0.
Below table shows the hardware pinout of MicroSD slot (all pins have `IOSTANDARD LVCMOS33`):


| Pin | sdio signal | SPI signal |
|-----|-------------|------------|
| J4  | SD_DAT2     |            |
| J5  | SD_DAT3     | SD_cs      |
| K5  | SD_CMD      | SD_datain  | 
| E6  | SD_CLK      | SD_clk     |
| B5  | SD_DAT0     | SD_dataout |
| B6  | SD_DAT1     |            |
| A7  | SD_CD       |            |


**The pins are shared with the core board.** K5 is also SW2 of the core board (`qa7_reset_n`, 4.7 kΩ pull-up) and E6 is also its LED 0, so a build with the slot (`QA7_SDIO`) has
neither of them (SW1 of the daughter board still resets). The 4.7 kΩ pull-up on K5 is the pull-up of CMD: **do not press SW2 while the card is in use**. The XDC of the two core-board pins is in
`syn/qa7_core_io.xdc`, the pins of the slot in `syn/qa7_sd.xdc`. The QMTech example `Test07_MicroSD_Test` (SPI mode) uses the same four pins (J5, K5, E6, B5).

### Run on the board (1-bit SD mode)

The controller is the ZipCPU SDIO core behind `lib/wb_sdio`, the same as on the DE0 ([sdcard.md](sdcard.md)): 16 registers of 4 bytes at 17777400, only CLK, CMD, DAT0 are used (DAT3 and DAT2
are inputs, DAT1 and the card-detect pin are not connected in the design). The target `vm2_ddr3_sd` is `vm2_ddr3_rom` (100 MHz, the DDR3 as the RAM, boot ROM) with the slot and the counters
`wb_timer` (17777500); Vivado 2023.2: 8720 LUTs (42 %), WNS +0.043 ns, WHS +0.052 ns.

```sh
fusesoc --config fusesoc.conf run --build-root <dir> --target=vm2_ddr3_sd yshestakov:boards:qa7     # then the programming script, as above
tools/cpu11_mux.py run /dev/serial/by-id/usb-Silicon_Labs_CP2102_... --baud 925000 --link-dir <dir> --pidfile <dir>/pid --lda lib/soc/tst/sdtest.lda --lda-blank
```

Result of `sdtest` (2026-12-26, the 2 GB microSD card of the board, no other change to the programs): the card initialised on the first attempt (CMD0, CMD8, ACMD41, CMD2, CMD3, CMD7),
CID `1B53 4D30 3030 3030 100D AC9F FD00 A635`, RCA 0002, OCR 80FF8000 (an SDSC card, byte addressed), block 0 was read and printed (`OK`). Block 0 of this card is not an MBR: it is a PDP-11 boot block
(it contains `?BOOT-U-` and `I/O error`), so the card holds a PDP-11 disk image rather than a FAT file system and `sdls` has nothing to list on it.

What this does **not** show: reads of other blocks, the faster SD clock (`sdtest` stays at the default divider), writes, 4-bit mode, and the card-detect pin.

### Read speed (`sdrawspeed`, 2026-12-26)

`lib/soc/tst/sdrawspeed.s` (tape `sdrawspeed.lda`) reads the first 256 KB of the card, 512 sectors one by one (CMD17), at each divider of the SD clock and prints the counters of `wb_timer`
(`KHZ` = 86A0: the counters run at the 100 MHz of the SoC). It needs no file system, so it works on this card (`sdspeed.lda` looks for a JPEG on a FAT card and would not find it). The result:

| divider | CLK (hex) | time | KB/s | ms/sector | bus cycles/sector |
|---|---|---|---|---|---|
| 2 | 04B8F25E | 792 ms | 323 | 1.55 | 29561 |
| 3 | 04E2AA87 | 820 ms | 312 | 1.60 | 30583 |
| 4 | 056F2D6B | 912 ms | 281 | 1.78 | 34021 |
| 6 | 066E8B1B | 1079 ms | 237 | 2.11 | 40270 |
| 8 | 076B330C | 1245 ms | 206 | 2.43 | 46453 |
| 12 | 0977C04E | 1588 ms | 161 | 3.10 | 59289 |
| 16 | 0B922728 | 1941 ms | 132 | 3.79 | 72464 |

The time per sector is about 1.2 ms plus 0.16 ms per divider step; the second part is the transfer (twice as fast per step as on the DE0, which has half the clock). The fixed 1.2 ms is
probably the access time of this card for one single-block read (the CPU polls at full speed while it waits); it is not measured separately. The DE0 card had almost none of it (0.61 ms per sector at
divider 2), so on the QA7 the speed is limited by the card's latency, not by the SD clock; multi-block reads (CMD18) remove most of it, see "Multi-block read" below.

### 4-bit SD mode (`vm2_ddr3_sd4`, `sd4speed`, 2026-12-26)

All four data lines of the slot are wired (DAT0 B5, DAT1 B6, DAT2 J4, DAT3 J5, see the table), so the card can run in the 4-bit SD mode. `wb_sdio` has the parameter `NUMIO` (1 or 4) and the port
`sd_dat_io[NUMIO-1:0]`; the QA7 top has the macro `QA7_SDIO4` (with `QA7_SDIO`) that makes DAT1 .. DAT3 inout, the target is `vm2_ddr3_sd4` (as `vm2_ddr3_sd`, Vivado 2023.2: WNS +0.139 ns, WHS +0.026 ns).
The card starts in the 1-bit mode; the software switches it with ACMD6 (argument 2) and then writes the width field of the PHY register, bits 11:10 = 01 (`set4` in `lib/soc/tst/sdlib.s`;
`setphy` keeps the width in the variable `wdt`). The testbench of `wb_sdio` does the same against the card model (a block read, and a block written and read back, on four lines: PASS).

`lib/soc/tst/sd4speed.s` (tape `sd4speed.lda`) on the 2 GB card of the board: a checksum of the first 64 sectors read with one line and with four is the same (`SUM1 11E2 SUM4 11E2 SAME`); then
the first 256 KB, one sector at a time (CMD17), at each divider of the SD clock, timed with `wb_timer` (100 MHz):

| divider | 1 bit: ms | KB/s | 4 bits: ms | KB/s | ms/sector, 1 bit | ms/sector, 4 bits |
|---|---|---|---|---|---|---|
| 2 | 794 | 322 | 764 | 335 | 1.55 | 1.49 |
| 3 | 834 | 307 | 775 | 330 | 1.63 | 1.51 |
| 4 | 920 | 278 | 795 | 322 | 1.80 | 1.55 |
| 6 | 1090 | 235 | 843 | 304 | 2.13 | 1.65 |
| 8 | 1261 | 203 | 884 | 290 | 2.46 | 1.73 |
| 12 | 1601 | 160 | 974 | 263 | 3.13 | 1.90 |
| 16 | 1948 | 131 | 1065 | 240 | 3.80 | 2.08 |

The transfer itself is 3.8 times faster (0.16 ms per divider step with one line, 0.042 with four); the 1.2 ms per block that does not depend on the line count is the access time of this card for a single-block
read (see the speed section above), so 4 bits gain about 4 % at divider 2 and 1.8 times at divider 16. The speed is limited by that latency; multi-block reads (CMD18) remove it, see "Multi-block read" below.
What this does **not** show: writes on four lines on the real card (only the model), the pull-ups of DAT1 .. DAT3 on the board beyond the weak FPGA pull-ups (the reads were error free at all dividers), and
the SD clock on the pins.

### Multi-block read (CMD18, `sdmulti`, 2026-12-26)

`readmulti` in `lib/soc/tst/sdlib.s` reads `mcnt` sectors with one CMD18 and a CMD12, the way `emmcdrv.c` of the controller does it:

1. The PHY register needs the clock-shutdown bit (SDIOCK_SHUTDN, bit 15, `shdn` in `sdlib.s`), so that the card clock stops between the blocks while the CPU copies a block out and asks for the next.
2. CMD18 (`CMD | R1 | MEM`, plus 18) puts block 0 into FIFOA. When the controller is idle again the **next block is requested** by a command word with MEM and the FIFO bit (bit 12, 010000) and no CMD bit: block 1 goes into FIFOB, block 2 into FIFOA, and so on (a data request is refused while a block is still arriving).
3. The block that has arrived is copied out of its FIFO while the next one comes in. Before the last block is copied the **CMD12** (`CMD | R1B | ERR`, plus 12) goes out.
4. The FIFO read pointer is shared by the two FIFOs and every command resets it to 0, so each block is read from word 0.

`sdmulti.lda` (QA7, `vm2_ddr3_sd4`, the 2 GB card) first reads the first 32 sectors one by one (CMD17) and with one `readmulti` and compares them word by word, then reads 3 sectors from 5 and 1 sector from 7:
**0 different words in every sector, in 1-bit and in 4-bit mode.** Then it reads 256 KB in `readmulti` calls of 32 sectors at each divider of the SD clock (`wb_timer`, 100 MHz), against the single-sector reads (CMD17) above:

| divider | 1 bit: ms | KB/s | faster than CMD17 | 4 bits: ms | KB/s | faster than CMD17 |
|---|---|---|---|---|---|---|
| 2 | 139 | 1845 | 5.7x | 138 | 1853 | 5.5x |
| 3 | 170 | 1502 | 4.9x | 139 | 1846 | 5.6x |
| 4 | 256 | 1001 | 3.6x | 139 | 1836 | 5.7x |
| 6 | 425 | 602 | 2.6x | 174 | 1474 | 4.9x |
| 8 | 595 | 430 | 2.1x | 217 | 1179 | 4.1x |
| 12 | 935 | 274 | 1.7x | 305 | 840 | 3.2x |
| 16 | 1274 | 201 | 1.5x | 392 | 653 | 2.7x |

The 1.2 ms per block of the single reads was the card's latency for each CMD17; one CMD18 pays it once. With four lines the divider 2 .. 4 rows stay at 139 ms (1.85 MB/s): the limit is then the PDP-11, which copies a block out
through the 16-bit bridge in about 0.27 ms, not the card. Not tried: multi-block writes (CMD25), the DMA of the controller, chunks other than 32 sectors, the DE0.

**Traps met while testing** (all in the test programs, none in the controller): `readsec` and `cmd` return the status in `r4:r5`, so a pointer kept in `r4` is destroyed after the first read; `put16` clobbers `r3`; a sector is 01000 (512) bytes, not 0750;
and a testbench that reads FIFOB right after reading FIFOA without a command in between reads it from word 128 (the shared pointer), which looks like missing data.



## RT-11 from the microSD card on the DDR3 targets (2026-12-29)

Targets `<cpu>_ddr3_sd_rom_cp` (vm1, vm2, vm3, lsi, f11, am4; macro `QA7_SDCOPY`): the RAM in the DDR3 (64 KB window), the boot ROM and the reader, `wb_sdio` as on the Nano 9K (`BSWAP`, the CSR, the interrupt, the copy engine `COPY = 1`, the arbiter `DMA = 1` of `wb_soc`), 1-bit SD mode,
`SD.SYS` with `SDCPY`. The boot tape `lib/soc/tst/sdboot_nano.lda` is served by `cpu11_mux.py --lda` (the bridge needs `--channels 4`; the tape runs at each reset: `kill -USR1 <pid of the bridge>`). The card: the owner's 64 GB SDXC card, an exFAT partition,
`RT11SDIO.INI`, `SYS.DSK` (LBA 0x1B00, 20481 blocks) and empty `DISK1.DSK` .. `DISK3.DSK`, the boot record in sector 1.
Clocks: vm1, vm2, f11 100 MHz, vm3, lsi, am4 50 MHz (as the `_ddr3_rom` targets). `f11_ddr3_sd_rom_cp_50` is the f11 at 50 MHz.
Test (every CPU, after a reset): `SHOW CONFIGURATION`, `RUN SY:SDSCAN`, `COPY *.* NL:` (144 files, about 4500 blocks), `COPY` of `RT11FB.SYS` (93 blocks), `SYSMAC.SML`, `HELP.SAV`, `KMOVLY.MAC` to `.TMP` files and `DIFFERENCES/BINARY` of each, `UNPROTECT` and `DELETE` of the copies, free blocks 15349 again.

| target | SoC clock | SD clock | boot, `SDSCAN` | `COPY *.* NL:` | writes and `DIFFERENCES/BINARY` | WNS / WHS |
|--------|-----------|----------|----------------|----------------|-------------------------------|-----------|
| `vm2_ddr3_sd_rom_cp`, first build | 100 MHz | 50 MHz (divider 2) | ok | 0.6 s | **fail**: `?PIP-F-Output error`, `?LD-W-Unable to update disk copy of LD handler` at the start | -0.001 / +0.012 |
| `vm1_ddr3_sd_rom_cp`, `f11_ddr3_sd_rom_cp` (first builds) | 100 MHz | 50 MHz | ok | 0.7 s | **fail**, the same | +0.237 / +0.012, +0.285 / +0.033 |
| `vm3_`, `lsi_`, `am4_ddr3_sd_rom_cp` | 50 MHz | 25 MHz | ok | 1.2 .. 1.3 s | ok (no differences) | +0.906 / +0.012 .. +0.019 |
| `vm2_`, `vm1_ddr3_sd_rom_cp` with the divider limit (`CLK_HZ`) | 100 MHz | 25 MHz (divider 3) | ok | 0.9 s (vm2), 1.0 s (vm1) | ok | +0.142 / +0.009, +0.212 / +0.036 |
| `f11_ddr3_sd_rom_cp` with the limit, before the `wb_sdio` fix | 100 MHz | 25 MHz | ok | **stops in 5 of 6 runs** (after `DATIME.SAV` or `DEMOBG.MAC`) | not reached | +0.285 / +0.033 |
| `f11_ddr3_sd_rom_cp_50` | 50 MHz | 25 MHz | ok | **crashes into ODT** (`153116`, `@`) at the first `COPY *.* NL:` (2 of 2) | not reached | +0.906 / +0.016 |
| `vm3_ddr3_sd_rom_cp_as` (`ASYNC = 1`), first build: **the constraint file did not bind** (`No clocks found for command get_clocks -of_objects ...`: `qa7_sd_async.xdc` was read before `qa7.xdc` created the clock), the crossing was timed as synchronous | 50 MHz | 25 MHz, own clock | ok | 1.2 s, 6 of 6 resets | ok | +0.906 / +0.016 |
| the same, second build: `sd_async` is the last fileset, no warning, the paths between `c0_i` and `c2_i` are datapath-only (slack 4.5 and 1.9 ns against 8 ns, no hold check) | 50 MHz | 25 MHz, own clock | ok | 1.2 s, 6 of 6 resets | ok (4 copies, no differences) | +0.282 / +0.020 |
| `vm2_ddr3_sd_rom_cp_as` (`ASYNC = 1`) | 100 MHz | 25 MHz, own clock | not run | not run | not run | **-0.203** / +0.008 (7 failing endpoints, in the vm2 core: `ea_trdy1` -> `wb_we`, the known thin half-cycle path at 100 MHz) |
| `vm2_ddr3_sd_rom_cp_as` at 94.1 MHz (MMCM divider 8.5, an experiment, not kept) | 94.1 MHz | 25 MHz, own clock | not run | not run | not run | **-4.110** / +0.012 (483 failing endpoints) |
| `f11_ddr3_sd_rom_cp_as` | 100 MHz | 25 MHz, own clock | ok | 1.0 s | ok (4 copies, no differences, 15349 free blocks), 7 of 7 resets | +0.162 / +0.012 |
| `f11_ddr3_sd_rom_cp_xd` (`wb_sdio` fix, counters; the plain target without ASYNC) | 100 MHz | 25 MHz | ok | passes | ok, 6 of 6 resets (4 copies, no differences, 15349 free blocks), 14670 interrupts per run, stuck 0 | +0.455 / +0.016 |
| `vm1_ddr3_sd_rom_cp_as` | 100 MHz | 25 MHz, own clock | ok | 1.0 s | ok, 6 of 6 resets | +0.138 / +0.018 |
| `lsi_ddr3_sd_rom_cp_as` | 50 MHz | 25 MHz, own clock | ok | 1.3 s | ok, 6 of 6 resets | +0.906 / +0.008 |
| `am4_ddr3_sd_rom_cp_as` | 50 MHz | 25 MHz, own clock | ok | 1.2 s | ok, 6 of 6 resets | +0.906 / +0.028 |
| `vm3_ddr3_sd_rom_cp_cc85` (cache in the SoC clock, `QA7_DDR3_CDC`; ASYNC) | 85 MHz | 25 MHz, own clock | ok | 1.0 s, 6 of 6 resets | ok (4 copies, no differences) | +0.108 / +0.020 |
| `vm3_ddr3_sd_rom_cp_cc85` rebuilt after the `MEM_10KHZ` change (default strategy), not run | 85 MHz | - | - | - | - | **-0.199** / +0.018 (6 endpoints, `io_dc_reg[5]` -> `wb_stb_reg` and 5 more, the MMU path of the vm3 core: 17 logic levels, 11.98 ns of 11.77 ns; the same RTL gave +0.108 before, so place and route) |
| `vm3_ddr3_sd_rom_cp_cc85n` (strategy `Performance_NetDelay_low`), not run | 85 MHz | - | - | - | - | **-0.090** / +0.017 (4 endpoints) |
| `vm3_ddr3_sd_rom_cp_cc85x` (strategy `Performance_ExtraTimingOpt`; `constraints_extra_sd`) | 85 MHz | 25 MHz, own clock | ok | 1.0 s | ok, 6 of 6 resets (4 copies, no differences, 15349 free blocks); longest DDR3 access 57 clocks = 671 ns, `stats` shows the right clock | **+0.062** / +0.003, 0 failing |
| `lsi_ddr3_sd_rom_cp_cc85` (cache in the SoC clock; ASYNC) | 85 MHz | 25 MHz, own clock | ok | 1.1 s | ok, 6 of 6 resets | +0.337 / +0.008 |
| `am4_ddr3_sd_rom_cp_cc90` (cache in the SoC clock; ASYNC) | 90 MHz | 25 MHz, own clock | ok | 1.0 s | ok, 6 of 6 resets | **-0.041** / +0.033 (2 endpoints in the core: `rom/q_reg_0` -> `seq/pc_reg[8]`) |
| `am4_ddr3_sd_rom_cp_cc90x` (strategy `Performance_ExtraTimingOpt`, `constraints_extra_sd`) | 90 MHz | 25 MHz, own clock | ok | 1.0 s | ok, 6 of 6 resets (4 copies, no differences, 15349 free blocks); longest DDR3 access 60 clocks = 667 ns, 0 over 62 | **+0.037** / +0.013, 0 failing |
| `am4_ddr3_sd_rom_cp_cc90x` rebuilt with the fixed `wb_sdio` (`ExtraTimingOpt`), not run | 90 MHz | - | - | - | - | **-0.071** / +0.049 (the slack varies between builds) |
| am4 90 MHz, strategy `ExplorePostRoutePhysOpt` / `Performance_Explore` (same tree), not run | 90 MHz | - | - | - | - | **-0.014** / +0.025 (1 endpoint; both strategies give the same result) |
| am4 90 MHz, strategy `Performance_RefinePlacement`, not run | 90 MHz | - | - | - | - | **-0.025** / +0.014 (2 endpoints) |
| am4 90 MHz, strategy `Performance_WLBlockPlacement`, not run | 90 MHz | - | - | - | - | **-0.334** / +0.026 (9 endpoints) |
| `am4_ddr3_sd_rom_cp_cc90_retime` (strategy `Performance_Retiming`, `constraints_s_retime`) | 90 MHz | 25 MHz, own clock | ok | - | ok, 6 of 6 resets (4 copies, no differences, 15349 free blocks); longest DDR3 access 59 clocks = 656 ns, 0 slow | **+0.086** / +0.014, 0 failing |
| `vm2_ddr3_sd_rom_cp_cc95` (cache in the SoC clock; ASYNC) | 95 MHz | 25 MHz, own clock | ok | 0.9 s | ok, 6 of 6 resets | +0.097 / +0.022 |
| `vm1_ddr3_sd_rom_cp_cc125` (cache in the SoC clock; ASYNC) | 125 MHz | 25 MHz, own clock | ok | 1.0 s | ok, 6 of 6 resets | **-0.030** / +0.021 (7 endpoints) |
| `vm1_ddr3_sd_rom_cp_cc125x` (strategy `Performance_ExtraTimingOpt`, `constraints_extra_sd`) | 125 MHz | 25 MHz, own clock | ok | 1.0 s | ok, 6 of 6 resets (4 copies, no differences, 15349 free blocks); longest DDR3 access 82 clocks = 656 ns, 29998 over 62, no bus timeout | **+0.177** / +0.022, 0 failing |
| `f11_ddr3_sd_rom_cp_cc115` (cache in the SoC clock; ASYNC) | 115 MHz | 25 MHz, own clock | ok | 1.0 s | ok, 6 of 6 resets | +0.019 / +0.032 |
| `vm1_ddr3_sd_rom_cp_cc120` (cache in the SoC clock; ASYNC; VCO 1200 MHz) | 120 MHz | 25 MHz, own clock | ok | 1.0 s | ok, 6 of 6 resets | +0.077 / +0.005 |
| `vm1_ddr3_sd_rom_cp_cc115` (cache in the SoC clock; ASYNC) | 115 MHz | 25 MHz, own clock | ok | 1.0 s | ok, 6 of 6 resets | +0.031 / +0.022 |

Strategies on the am4 at 90 MHz (the tree with the fixed `wb_sdio`, one Vivado build per strategy): only `Performance_Retiming` closes timing (+0.086 ns, no failing endpoint) and the board suite passes 6 of 6; `ExtraTimingOpt` closed the build before the fix (+0.037 ns) and missed by 0.071 ns after it, so the result depends on the build as much as on the strategy. Rebuild and check the slack after any RTL change; the target `am4_ddr3_sd_rom_cp_cc90_retime` is the one to use.

Findings:
- **The SD clock of the 100 MHz targets was 50 MHz**, not 12.5 MHz (see [sdcard.md](sdcard.md), "The SD clock, read from `sdckgen.v`"): reads work, **writes fail**. A card in the default speed mode may be clocked at 25 MHz at most (50 MHz needs CMD6). With the divider limited to 25 MHz the writes work on the vm1 and vm2.
  The 50 MHz targets (vm3, lsi, am4) run the card at exactly 25 MHz and write correctly.
- **`wb_sdio ASYNC = 1`** (the controller in its own 50 MHz clock, [sdcard.md](sdcard.md)) gives the vm3 the same result and speed as the single clock design, 6 of 6 resets.
  The board test runs the two clocks from one MMCM (1:1, in phase), so it shows that the protocol works on the hardware; the crossing against any phase is shown by the simulations (clocks at 1.3:1, 0.7:1 and 2:1, not multiples).
- **The f11 stopped or crashed in `COPY *.* NL:` with the card at 25 MHz (before the fix of `wb_sdio`, see below)** when the SD controller runs in the clock of the CPU (at 100 MHz and at 50 MHz CPU clock), and reads 6 of 6 times with the card at 50 MHz (the first build, which cannot write). The vm2 and vm3 repeat 6 of 6 at 25 MHz. The card rate alone is not the cause: the Nano 9K f11 passes the same
  `SD.SYS` `SDCPY` with the card at 11 MHz (22.5 MHz / 2), and **`f11_ddr3_sd_rom_cp_as` (ASYNC = 1, the same 25 MHz card) passes everything**. Ruled out by builds with the 64 KB RAM in the block RAM (`f11_bram_sd_rom_cp`: also stops, so not the DDR3, `MEM_GNT` or the bus timer; `vm3_bram_sd_rom_cp` passes, so not the block RAM or the engine) and by the register tapes `sdirq`, `sdcopy`, `sdstream` (pass on the f11).
  The stopped f11 sits in the idle loop of RT-11 with the SD handler idle and the console alive, and the keyboard monitor never starts; a healthy f11 shows the same idle loop. **Cause found (2026-12-30): a stranded interrupt event in `wb_sdio`, not the f11.** `irq_o` was only the rising edge of `(INT | CPINT) & IE`. An event that arrives between the CSR read of the `SD.SYS` interrupt routine and its clearing write (CPINT after INT, or the same kind in the clock of the write) keeps the level high, makes no edge, and is never delivered; the handler waits for it for ever. The timing of the single clock design is deterministic, so the f11 hit the window at the same interrupt of every boot; the ASYNC crossing moves the events by a few clocks and the other CPUs did not meet the window. Found with counters of the request path (`wb_soc` `XDBG = 1`, `QA7_XDBG = 1`, targets `*_xd`, the panel statistics record: pulses, vector acknowledges, dropped and merged requests, acknowledges without a request in the device, the time the level stays high with nothing pending): the hung f11 had no dropped, merged or spurious request but ended every run with **the level high and nothing pending** (stuck count 1 per run); the ASYNC f11 and the vm3 had 0.
  **Fix:** a CSR write that leaves the level high pulses `irq_o` again (`csr_wq`, [sdcard.md](sdcard.md)); the test `strand` of `wb_sdio_tb` fails two checks without it, and all `wb_sdio` simulation targets pass. On the board `f11_ddr3_sd_rom_cp_xd` (the plain `f11_ddr3_sd_rom_cp` with the counters; 100 MHz, ASYNC off, card 25 MHz, WNS +0.455) passes the whole suite on 6 of 6 resets with 14670 interrupts per run and a stuck count of 0. The earlier numbers of the single-clock f11 above (stops in 5 of 6 runs, ODT crash at 50 MHz) were measured with the RTL before the fix; the `_as` target is no longer needed for the f11. The other CPUs have not been re-run with the fixed `wb_sdio`; the fix only adds a pulse after a CSR write that leaves the level high, and `SD.SYS` takes a surplus pulse as a spurious interrupt (`SPUR`).
- **A DDR3 SoC clock that is not ui_clk or ui_clk / 2 needs the cache in the SoC clock.** With the bridge `wb_ddr3` in `ui_clk` the vm2 at 94.1 MHz (800 MHz / 8.5) failed by 4.1 ns (paths between the SoC clock and the 100 MHz `ui_clk`, for example `sdcard/g_cp.cadr_reg` to `ddr3/bridge/lat_adr_reg`, timed against edges 0.625 ns apart). `QA7_DDR3_CDC = 1` (`wb_ddr3_cc`, [ddr3.md](ddr3.md), "The cache in the SoC clock") moves the cache into the SoC clock and bounds the crossing with `set_max_delay -datapath_only 8.0`: the vm2 at 95 MHz now closes timing (+0.097 ns) and passes. All the `_cc` targets also have `ASYNC = 1` for the SD controller.
- **The `_cc` targets, results.** The clock is exactly the target (vm3, lsi 85, am4 90, vm2 95, f11 115, vm1 125 MHz); no "No clocks found"; 6 of 6 resets with the whole suite, 15349 free blocks, `COPY *.* NL:` 0.9 to 1.1 s. The f11 at 115 MHz and the vm1 at 125 MHz run with a 64-clock (f11) bus timer against the DDR3 worst case of 570 ns (66 clocks at 115 MHz) without a timeout in these runs; `lat_max` of the new bridge is **not measured**. Two targets are not timing-closed: the am4 at 90 MHz (-0.041 ns) and the vm1 at 125 MHz (-0.030 ns), both inside the CPU core, not in the crossing; they ran correctly, but the margin is gone (a build with another strategy or a lower clock would close them). The vm1 at 120 MHz (+0.077 ns) and 115 MHz (+0.031 ns) closes timing and passes: 120 MHz is the vm1 clock to use with the DDR3.
- **Summary per CPU with the DDR3 cache in the SoC clock (2026-12-30):** RT-11FB from `SD.SYS`, card 25 MHz (SD controller in its own clock), 6 resets with the suite, 15349 free blocks, `lat_max` from the panel (SoC clocks, [ddr3.md](ddr3.md)).

| CPU | target | SoC clock (before: `_as` target) | setup / hold slack | `COPY *.* NL:` | longest DDR3 access |
|-----|--------|----------------------------------|--------------------|----------------|---------------------|
| vm1 | `vm1_ddr3_sd_rom_cp_cc125x` (ExtraTimingOpt; the default-strategy `_cc125` misses by 0.030 ns, `_cc120` closes) | **125 MHz** (100) | +0.177 / +0.022 ns | 1.0 s | 82 clocks, 656 ns |
| f11 | `f11_ddr3_sd_rom_cp_cc115` | **115 MHz** (100) | +0.019 / +0.032 ns | 1.0 s | 76 clocks, 661 ns |
| vm2 | `vm2_ddr3_sd_rom_cp_cc95` | **95 MHz** (100 misses timing) | +0.097 / +0.022 ns | 0.9 s | 63 clocks, 663 ns |
| am4 | `am4_ddr3_sd_rom_cp_cc90x` (ExtraTimingOpt; the default-strategy `_cc90` misses by 0.041 ns) | **90 MHz** (50) | +0.037 / +0.013 ns | 1.0 s | 60 clocks, 667 ns |
| vm3 | `vm3_ddr3_sd_rom_cp_cc85x` (ExtraTimingOpt; the default-strategy `_cc85` closes or misses by 0.2 ns depending on the placement) | **85 MHz** (50) | +0.062 / +0.003 ns | 1.0 s | 57 clocks, 671 ns |
| lsi | `lsi_ddr3_sd_rom_cp_cc85` | **85 MHz** (50) | +0.337 / +0.008 ns | 1.1 s | 57 clocks, 671 ns |
| t11 | - | not built (RT-11 on the t11 is postponed) | - | - | - |

  **Re-run with the fixed `wb_sdio` (2026-12-30)** (the CSR write that leaves the level high pulses `irq_o` again, see the f11 finding below): each CPU was rebuilt from the tree with the fix and run on the board, 6 resets with the whole suite, 15349 free blocks, 4 `DIFFERENCES/BINARY` without differences at every reset, no `-E-` / `-F-` message. No regression on any CPU; a surplus pulse is taken by `SD.SYS` as a spurious interrupt (`SPUR`).

| CPU | target | SoC clock | setup / hold slack (this build) | longest DDR3 access | accesses over 62 clocks (6 resets) |
|-----|--------|-----------|---------------------------------|---------------------|-------------------------------------|
| vm3 | `vm3_ddr3_sd_rom_cp_cc85x` | 85 MHz | +0.036 / +0.050 ns | 57 clocks, 671 ns | 0 |
| vm1 | `vm1_ddr3_sd_rom_cp_cc125x` | 125 MHz | +0.012 / +0.035 ns | 81 clocks, 648 ns | 24655 |
| vm2 | `vm2_ddr3_sd_rom_cp_cc95` | 95 MHz | +0.282 / +0.008 ns | 63 clocks, 663 ns | 671 |
| am4 | `am4_ddr3_sd_rom_cp_cc90x` | 90 MHz | **-0.071** / +0.049 ns | 60 clocks, 667 ns | 0 |
| lsi | `lsi_ddr3_sd_rom_cp_cc85` | 85 MHz | +0.199 / +0.023 ns | 57 clocks, 671 ns | 0 |
| f11 | `f11_ddr3_sd_rom_cp_xd` (100 MHz, no ASYNC, counters; the fix on its own) | 100 MHz | +0.455 / +0.016 ns | not read (the statistics record holds the XDBG counters) | - |
| f11 | `f11_ddr3_sd_rom_cp` (100 MHz, no ASYNC, no counters) | 100 MHz | +0.243 / +0.008 ns | 55 clocks, 550 ns | 0 |
| f11 | `f11_ddr3_sd_rom_cp_cc115` (ASYNC) | 115 MHz | +0.022 / +0.029 ns | 76 clocks, 661 ns | 21486 |

  - **The slack is not reproducible between builds of the same target.** A change of a few gates in `wb_sdio` moved the placement: the vm3 `_cc85x` went from +0.062 to +0.036 ns, the vm1 `_cc125x` from +0.177 to +0.012 ns, the lsi from +0.337 to +0.199 ns, the vm2 from +0.097 to +0.282 ns, and the **am4 `_cc90x` from +0.037 to -0.071 ns** (the target misses setup in this build; the board run was clean, but the 90 MHz am4 has no margin: another strategy, another seed or 88 MHz would be needed to close it). The timing numbers of the table above are of the earlier builds.
  - **The f11 at 115 MHz** (`f11_ddr3_sd_rom_cp_cc115`, ASYNC, default strategy, rebuilt from `main` with the fixed `wb_sdio`, no failing endpoints) passes 6 of 6 resets with the whole suite: 15349 free blocks, 4 `DIFFERENCES/BINARY` without differences each, 99.9 % cache hit rate. The accesses over 62 clocks (21486 in 6 resets) did not cause a timeout.
  - **The plain f11 at 100 MHz** (`f11_ddr3_sd_rom_cp`, no ASYNC, no debug counters, the card at 25 MHz from the CPU clock, the old bridge: the longest access is 550 ns) passes 6 of 6 resets with the whole suite (15349 free blocks, 4 `DIFFERENCES/BINARY` without differences each, 99.9 % hit rate); before the `wb_sdio` fix it stopped in 5 of 6 runs (the table above). This confirms the fix without the counters in the design.
  - **Not re-run:** nothing of the RT-11 CPU set. The t11 has no RT-11 target.

  FPGA resources of the same builds (Vivado 2023.2, `impl_1` placed utilization; **the whole design**: CPU, SoC, MIG and DDR3 bridge, `wb_sdio` with the copy engine, `wb_uart_mux`, boot ROM; XC7A35T: 20800 LUTs, 41600 registers, 50 block RAM tiles, 0 DSPs used, 76 of 170 IO pins):

| CPU | SoC clock | Slice LUTs | Slice registers | Slices | Block RAM tiles (RAMB36 + RAMB18) |
|-----|-----------|------------|-----------------|--------|-----------------------------------|
| vm1 | 120 MHz | 8634 (41.5 %) | 7534 (18.1 %) | 3024 (37.1 %) | 3.5 (2 + 3) |
| f11 | 115 MHz | 11371 (54.7 %) | 8364 (20.1 %) | 3637 (44.6 %) | 4 (2 + 4) |
| vm2 | 95 MHz | 8862 (42.6 %) | 7696 (18.5 %) | 3089 (37.9 %) | 3.5 (2 + 3) |
| am4 | 90 MHz | 7893 (38.0 %) | 7299 (17.5 %) | 2818 (34.6 %) | 5.5 (4 + 3) |
| vm3 | 85 MHz | 9904 (47.6 %) | 8534 (20.5 %) | 3424 (42.0 %) | 3.5 (2 + 3) |
| lsi | 85 MHz | 8507 (40.9 %) | 7497 (18.0 %) | 2992 (36.7 %) | 4.5 (3 + 3) |

  The f11 is the largest (11.4 k LUTs), the am4 the smallest in LUTs but with the most block RAM.
- The vm2 at 100 MHz is at the edge of timing with every change of the logic (+0.142, -0.001, -0.203 ns in three builds): the path is in the CPU core.
