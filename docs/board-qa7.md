# Board: QMTech QA7 (Artix-7 XC7A35T)

The QMTech QA7 (Artix-7 XC7A35T, DDR3, daughter board with LEDs, buttons, 3 seven-segment digits, CP2102 USB-UART and a microSD slot) runs all seven CPUs through the generic [`wb_soc`](architecture.md) (core `yshestakov:boards:qa7`, directory `boards/qa7/`, pins from `xen/qa7` of cpu11), from block RAM and from the DDR3, with RT-11 from the SD card.
This page is the build and the clocks of every target, the board tests, the microSD slot and the RT-11 results; the DDR3 bridge is in [ddr3.md](ddr3.md).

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

`tools/program_qa7.sh FILE.bit` does the programming step of this section for any bitstream: it loads the SRAM with Vivado in batch mode and **refuses while a process has the serial port open** (a bridge that keeps sending into a new bitstream has hung the card server before; stop the bridge by its pid file first). Environment: `VIVADO_SETTINGS`, `VIVADO_EXTRA_LIBS` (the library workaround of a newer host), `HW_SERVER` (a remote `hw_server`), `QA7_PORT`, `PROGRAM_QA7_FORCE=1`. Tested 2027-01-01: the guard with a bridge running, the usage message, a load of the card server and of the f11, each checked by what answers on channel 2.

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

The daughter board has a microSD slot with all four data lines wired (all pins `LVCMOS33`): DAT0 B5, DAT1 B6, DAT2 J4, DAT3 J5, CMD K5, CLK E6, card detect A7. **The pins are shared with the core board:** K5 is also SW2 (`qa7_reset_n`, 4.7 kOhm pull-up, which is the pull-up of CMD: do not press SW2 while the card is in use) and E6 its LED 0, so a build with the slot (`QA7_SDIO`) has neither (SW1 of the daughter board still resets);
the XDC is `syn/qa7_core_io.xdc` and `syn/qa7_sd.xdc`. The controller is the ZipCPU SDIO core behind `lib/wb_sdio` ([sdcard.md](sdcard.md)); `QA7_SDIO4` makes DAT1 .. DAT3 inout (`NUMIO = 4`), `QA7_SDCOPY` adds `BSWAP`, the CSR, the interrupt and the copy engine, `QA7_SDASYNC` the own clock domain.

The card of the board is a 2 GB SDSC card (OCR `80FF8000`, byte addressed) that holds a PDP-11 boot block at block 0, not an MBR. Targets: `vm2_ddr3_sd` (1-bit, 100 MHz, WNS +0.043 ns), `vm2_ddr3_sd4` (4-bit, WNS +0.139 ns), `vm2_ddr3_sd4_srv` (+ `wb_sdsrv`, [sdsrv.md](sdsrv.md)), then the RT-11 targets below. Tapes run as `cpu11_mux.py run <CP2102 by-id> --baud 925000 --link-dir <dir> --pidfile <dir>/pid --lda lib/soc/tst/<tape>.lda`.

**Speed of the card** (`sdrawspeed`, `sd4speed`, `sdmulti`; 256 KB, `wb_timer`, 100 MHz, KB/s; CMD17 = one sector per command; CMD18 = 32 sectors per command, the clock stops between the blocks, `readmulti` in `sdlib.s`; all checked word by word against CMD17, 0 different words, in both bus widths):

| Divider | 1-bit CMD17 | 4-bit CMD17 | 1-bit CMD18 | 4-bit CMD18 |
|---------|-------------|-------------|-------------|-------------|
| 2 | 323 | 335 | 1845 | 1853 |
| 3 | 312 | 330 | 1502 | 1846 |
| 4 | 281 | 322 | 1001 | 1836 |
| 8 | 206 | 290 | 430 | 1179 |
| 16 | 132 | 240 | 201 | 653 |

CMD17 costs about 1.2 ms per block that does not depend on the clock (the card's latency for a single-block read) plus 0.16 ms per divider step with one line (0.042 with four): the SD clock is not the limit at the small dividers. One CMD18 pays the latency once: 1.5 to 5.7 times faster; with four lines the dividers 2 .. 4 give 1.85 MB/s, limited by the PDP-11, which copies a block through the 16-bit bridge in about 0.27 ms.
Traps in the tests: `readsec` and `cmd` return the status in `r4:r5`; `put16` clobbers `r3`; a sector is 01000 bytes; reading FIFOB right after FIFOA without a command in between reads from word 128 (the shared read pointer).

## RT-11 from the microSD card on the DDR3 targets

RT-11FB boots from the card and passes a copy suite on every CPU but the t11, with the SoC at 85 to 125 MHz, the cache in the SoC clock and the SD controller in its own clock; this section is the set-up, what was found on the way, and the final targets.

**Set-up.** Targets `<cpu>_ddr3_sd_rom_cp` (macro `QA7_SDCOPY`): the RAM in the DDR3 (64 KB window), the boot ROM and the reader, `wb_sdio` as on the Nano 9K (`BSWAP`, CSR, interrupt, copy engine, arbiter `DMA = 1`), 1-bit SD mode, `SD.SYS` with `SDCPY`. The boot tape `lib/soc/tst/sdboot_nano.lda` is served by `cpu11_mux.py --lda` (bridge with `--channels 4`; the tape runs at each reset: `kill -USR1 <pid>`).
The card: a 64 GB SDXC card with an exFAT partition, `RT11SDIO.INI`, `SYS.DSK` (20481 blocks), empty `DISK1.DSK` .. and the boot record in sector 1. The suite (every CPU, after every reset): `SHOW CONFIGURATION`, `RUN SY:SDSCAN`, `COPY *.* NL:` (144 files, about 4500 blocks), `COPY` of `RT11FB.SYS`, `SYSMAC.SML`, `HELP.SAV`, `KMOVLY.MAC` to `.TMP` files and `DIFFERENCES/BINARY` of each, `UNPROTECT` and `DELETE`, free blocks 15349 again.

**What was found** (in this order):

| Step | Finding |
|------|---------|
| first builds, SoC 100 MHz | the card ran at **50 MHz** (divider 2 of `f / 2`): reads work, **writes fail** (`?PIP-F-Output error`, `?LD-W-Unable to update disk copy of LD handler`). A card in the default speed mode may be clocked at 25 MHz at most. `CLK_HZ` / `SD_MAX_HZ` of `wb_sdio` limit the divider (3 at 100 MHz): writes work. The 50 MHz targets (vm3, lsi, am4) ran the card at exactly 25 MHz and wrote correctly |
| `ASYNC = 1` | the controller in its own 50 MHz clock (the second output of the MMCM, `QA7_SDASYNC`, `syn/qa7_sd_async.xdc`: `set_max_delay -datapath_only` 8 ns both ways) gives the same result and speed; the first build's constraint file did not bind (`No clocks found`: it was read before `qa7.xdc` created the clock), the second (`sd_async` last) does |
| **f11 stopped or crashed in `COPY *.* NL:`** | with the SD controller in the CPU clock: 5 of 6 runs at 100 MHz, the ODT crash at 50 MHz; the `_as` target passed. Ruled out: the DDR3 and `MEM_GNT` (a BRAM f11 also stopped), the engine and the block RAM (the vm3 BRAM passed), the register level (tapes pass). **Cause (2026-12-30): a stranded interrupt event in `wb_sdio`**: `irq_o` was only the rising edge of `(INT \| CPINT) & IE`; an event between the CSR read of the interrupt routine and its clearing write kept the level high without an edge and was never delivered (the timing of the single clock design is deterministic, so the f11 hit it at the same interrupt of every boot). Fix: a CSR write that leaves the level high pulses again (`csr_wq`, test `strand`). Counters of the XIRQ path (`XDBG`, `QA7_XDBG`) showed `lvl = 1, pend = 0, stuck = 1` at the hang. After the fix the f11 passes 6 of 6 with 14670 interrupts per run, stuck 0 |
| a SoC clock that is neither `ui_clk` nor `ui_clk / 2` | with the bridge `wb_ddr3` in `ui_clk` the vm2 at 94.1 MHz failed by 4.1 ns (paths between the SoC clock and the 100 MHz `ui_clk`). `QA7_DDR3_CDC = 1` (`wb_ddr3_cc`, [ddr3.md](ddr3.md)) puts the cache in the SoC clock and bounds the crossing with `set_max_delay -datapath_only 8.0`: the `_cc` targets run at any clock; all have `ASYNC = 1` |
| strategies | the slack of the same RTL moves by 0.1 to 0.3 ns with a few gates (the vm3 `_cc85x` +0.062 to +0.036, the vm1 `_cc125x` +0.177 to +0.012, the am4 `_cc90x` +0.037 to -0.071). On the am4 at 90 MHz (the tree with the fixed `wb_sdio`) only `Performance_Retiming` closed it (+0.086 ns; `ExplorePostRoutePhysOpt` and `Explore` -0.014, `RefinePlacement` -0.025, `ExtraTimingOpt` -0.071, `WLBlockPlacement` -0.334): target `am4_ddr3_sd_rom_cp_cc90_retime`. Rebuild and check the slack after any RTL change |
| the SD start-up clock | `SD.SYS` starts the card at 397 kHz at 100 MHz (198 kHz at 50 MHz, the ASYNC domain) instead of 595 kHz .. 1.19 MHz: 6 of 6 resets on the f11 at 100 MHz and on the vm3 `_cc85x` ([sdcard.md](sdcard.md)) |

**The targets** (2026-12-30/31; every row passes 6 of 6 resets with the whole suite, 15349 free blocks, 4 clean `DIFFERENCES/BINARY` per reset, `COPY *.* NL:` 0.9 to 1.1 s, 99.9 % cache hits; the longest access is the `lat_max` of the panel in clocks of the SoC; the slack is of the build that was run):

| CPU | Target | SoC clock | Setup / hold slack | Longest DDR3 access | LUTs, registers, block RAM tiles |
|-----|--------|-----------|--------------------|---------------------|----------------------------------|
| vm1 | `vm1_ddr3_sd_rom_cp_cc125x` (`ExtraTimingOpt`; the default `_cc125` misses by 0.030 ns, `_cc120` closes) | **125 MHz** | +0.012 / +0.035 ns (earlier build +0.177) | 81 clocks, 648 ns | 8634 (41.5 %), 7534, 3.5 (at 120 MHz) |
| f11 | `f11_ddr3_sd_rom_cp_cc115` (the plain 100 MHz `f11_ddr3_sd_rom_cp` also passes: +0.243 ns, 55 clocks = 550 ns) | **115 MHz** | +0.022 / +0.029 ns | 76 clocks, 661 ns | 11371 (54.7 %), 8364, 4 |
| vm2 | `vm2_ddr3_sd_rom_cp_cc95` (100 MHz misses by 0.203 ns) | **95 MHz** | +0.282 / +0.008 ns | 63 clocks, 663 ns | 8862 (42.6 %), 7696, 3.5 |
| am4 | `am4_ddr3_sd_rom_cp_cc90_retime` | **90 MHz** | +0.086 / +0.014 ns | 59 clocks, 656 ns | 7893 (38.0 %), 7299, 5.5 |
| vm3 | `vm3_ddr3_sd_rom_cp_cc85x` (the default `_cc85` closes or misses by 0.2 ns with the placement) | **85 MHz** | +0.036 / +0.050 ns | 57 clocks, 671 ns | 9904 (47.6 %), 8534, 3.5 |
| lsi | `lsi_ddr3_sd_rom_cp_cc85` | **85 MHz** | +0.199 / +0.023 ns | 57 clocks, 671 ns | 8507 (40.9 %), 7497, 4.5 |
| t11 | not built (RT-11 on the t11 is postponed, [rt11_sd.md](rt11_sd.md)) | | | | |

The f11 is the largest design (11.4 k LUTs of 20800), the am4 the smallest in LUTs with the most block RAM. The f11 at 115 MHz and the vm1 at 125 MHz run with a 64-clock bus timer against a DDR3 worst case of 570 ns (66 clocks at 115 MHz) without a timeout (21486 and 24655 accesses over 62 clocks in 6 resets). The vm2 at 100 MHz with the bridge in `ui_clk` is at the edge of timing with every change (+0.142, -0.001, -0.203 ns in three builds; the path is in the CPU core).

### RT-11XM on the f11 with a 2 MB window (2027-01-01)

The XM monitor needs extended memory: its startup (`BSTRAP`) switches the MMU to 22 bits and steps the window at APR 6 through memory until a trap 4 (a bus timeout) or the I/O page, so the size it reports is the size of the window. The `_ddr3_sd_rom_cp` targets decode 64 KB (`QA7_MEM_AW = 15`): RT-11XM boots from the card and reads, but `SHOW CONFIG` says 64 KB and a program cannot create a region (`.CRRG failed`). Target **`f11_ddr3_sd_rom_cp_2m`** is the same design with `QA7_MEM_AW = 20` (2 MB of the DDR3 behind the cache bridge; nothing answers above it, so the scan ends with the trap 4; no aliasing).

| | |
|-|-|
| Build (Vivado 2023.2) | setup slack +0.347 ns, hold +0.011 ns, 100 MHz, 11365 LUTs (54.6 %), 8125 registers, 4 block RAM tiles (as the 64 KB target) |
| Boot | `SHOW MEMORY`: `MEMTOP 10000000`, 917504 words of extended memory (`VM`); `SDSCAN` maps the three volumes |
| Tests | `XMT` (a virtual job, a window of extended memory): `WR3`, `RD3`, `RD1x3`, `SIZE` all `000000`; `COPY` of four files to a scratch volume and `DIFFERENCES/BINARY`: no differences; `COPY *.* NL:` 146 files in 1.18 s; 6 of 6 resets; with the handler built with `SDCPY = 1` (the copy engine gets the physical address of the user buffer, [rt11_sd.md](rt11_sd.md) 5.4) |

The card is the one of the board (a 64 GB SDXC card): `DISK1.DSK` holds the XM system and the boot record names it, `SYS.DSK` (RT-11FB) is untouched; the volumes were written through the CPU-less bridge (`tools/sdsrv_volume.py`, [sdsrv.md](sdsrv.md)), so the card never left the board. To go back to FB: `sdsrv_volume.py boot --restore <the saved sector 1> --yes-write` with the `vm2_ddr3_sd4_srv` bitstream.

**The vm3** (target `vm3_ddr3_sd_rom_cp_cc85x_2m`: `vm3_ddr3_sd_rom_cp_cc85x` with `QA7_MEM_AW = 20`, 85 MHz, the cache in the SoC clock, the SD controller in its own clock; the bridge runs at 923000 baud) boots the same card without any change:

| | |
|-|-|
| Build (Vivado 2023.2) | **setup slack -0.054 ns** (3 failing endpoints), hold +0.015 ns; 9909 LUTs (47.6 %), 8536 registers. Timing is not met: a retry with another strategy or a lower clock would close it; it ran clean in the tests below |
| Boot | `SHOW MEMORY` `MEMTOP 10000000`, 917504 words of extended memory; `SHOW CONFIG` "PDP 11/34 Processor", 2048 KB, MMU, EIS |
| Tests | `XMT` `000000` four times; `COPY` of four files and `DIFFERENCES/BINARY` clean; `COPY *.* NL:` 146 files in 1.15 s; 6 of 6 resets; the handler built with `SDCPY = 1` |

## Summary

| Question | Answer |
|----------|--------|
| Board | QMTech QA7 (Artix-7 XC7A35T), CP2102 USB-UART at 925000 baud, microSD slot with 4 data lines, DDR3 |
| Best clocks of the seven CPUs (plain, link test and board) | vm1 125, vm2 100 (95 recommended), vm3 85, lsi 85, am4 90, t11 75, f11 115 MHz; with `wb_dbg`: vm1 100, vm2 95, vm3 85, lsi 85, am4 90, t11 75, f11 110 MHz (the table at the top) |
| RT-11 from the SD card | vm1, vm2, vm3, lsi, f11, am4 at 85 to 125 MHz with the DDR3 cache in the SoC clock and the SD controller in its own clock; 6 of 6 resets each; the t11 not built; RT-11XM on the f11 (`f11_ddr3_sd_rom_cp_2m`, 2 MB window, 100 MHz) |
| What limits the clock | the CPU core (the vm1 `mj_reg`, the f11 MMU RAM, the am4 microcode ROM, the vm3 MMU path), `wb_dbg` comparators; the strategy matters as much as the clock |
| Lessons | the card must not run above 25 MHz in the default speed mode; a level interrupt as an edge strands an event; a clock that is not a ratio of `ui_clk` needs the cache in the SoC clock; check the slack after every RTL change |
