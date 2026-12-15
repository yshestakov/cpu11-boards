# Terasic DE0 board (`boards/de0`)

The DE0 (Cyclone III EP3C16F484C6) with the generic `wb_soc`: PDP-11 CPU, console, the virtual GPIO panel and
the other channels over one serial link on the RS-232 connector.

**Status: written and simulated, never compiled by Quartus and never on the board.** Quartus is not installed on the
development machine yet (the DE0 needs a Quartus II / Quartus Prime Lite with Cyclone III support). What was checked:
`fusesoc run --setup` writes a project with the right device, macros, files, pins script and SDC; the whole top was
simulated with a stand-in PLL (`sim_vm2`). Resource use, timing and the pin assignments are untested.

## What is where

| Path | Content |
|------|---------|
| `boards/de0/de0.core` | the core `yshestakov:boards:de0`, targets `vm2_mux` (100 MHz), `vm2_mux_50` (50 MHz), `sim_vm2` |
| `boards/de0/rtl/de0_top.v` | the top, the port names of `xen/de0/rtl/de0_top.v` of cpu11 for the ports it uses |
| `boards/de0/rtl/de0_pll.v` | the four PLL modules (`de0_pll50/66/75/100`), Altera MegaWizard output copied unchanged from `xen/de0/rtl/de0_alib.v` of cpu11 |
| `boards/de0/syn/de0_pins.tcl` | pin locations, I/O standards and fitter options: the lines of `xen/de0/syn/de0.qsf` for these ports (60 pins), plus `RESERVE_ALL_UNUSED_PINS "AS INPUT TRI-STATED"` so the unused SDRAM, flash, VGA, SD and GPIO pins are not driven |
| `boards/de0/syn/de0.sdc` | clocks (`derive_pll_clocks`, `derive_clock_uncertainty`), false paths for the switches, buttons and the UART |
| `boards/de0/tb/` | `de0_pll_model.v` (stand-in PLLs for the simulation) and `de0_tb.v` |

## Link to the host

```mermaid
flowchart LR
    subgraph DE0["DE0 board"]
        direction TB
        SOC["wb_soc (vm2) + wb_uart_mux"]
        RS["ADM3202 level shifter"]
        SOC <--> RS
    end
    RS <-- "RS-232, 460800 baud" --> USB["USB-RS232 adapter"]
    USB --> H["host: cpu11_mux.py run /dev/ttyUSB0 --baud 460800"]
```

The serial port of the DE0 is a real **RS-232** port (DB9, ±V levels), not a USB-UART: the host needs a USB-RS232
adapter (an FTDI based one is fine), a 3.3 V USB-UART connected to it would not work. The level shifter on the board is
specified up to 460 kbit/s, so the link runs at **460800 baud** instead of 921600 as on the QA7:

```sh
tools/cpu11_mux.py run /dev/ttyUSB0 --baud 460800 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid
```

At 100 MHz the link divisor is 217 (460829 baud, 0.006 % off); at 50 MHz it is 109 (458716 baud, 0.45 % off, `DE0_LINK_BAUD=458000`).
The channels are the same as on the QA7: 0 console, 1 reader (`DE0_READER=1`) or discarded, 2 echo, 3 panel.

## Switches, buttons, LEDs

The switches and buttons are the keys of the panel (13 keys, `boards/de0.json` of the WebUI describes them: 10 slide
switches and 3 push buttons). A key has the **effective** value: the board OR the virtual press of the host, so everything
can be done remotely. The physical inputs pass two flip-flops of the system clock first (they are asynchronous).

| Key | Pin | Function |
|-----|-----|----------|
| 0 | SW0 | enable the system timer (as in the original DE0 top; the PDP-11 test program prints 0 ticks while it is down) |
| 1 | SW1 | slow clock |
| 2 | SW2 | halt request |
| 3..9 | SW3..SW9 | no function (visible in the panel) |
| 10 | BUTTON0 | reset (a held virtual key holds the reset) |
| 11, 12 | BUTTON1, BUTTON2 | LED8, LED9 follow them |

LED0..LED7 are the status LEDs of the SoC (timer enable, slow clock, halt, ACLO, DCLO, system reset, power reset,
console interrupt); the panel reports 10 LEDs. The four 7-segment digits are the display registers of the SoC (not on the panel).

## What was checked

| Check | Result |
|-------|--------|
| `fusesoc run --target=vm2_mux --setup yshestakov:boards:de0` | the Quartus project script: `Cyclone III`, `EP3C16F484C6`, top `de0`, the macros, 18 Verilog files, `source de0_pins.tcl`, `SDC_FILE`, `test.mem` copied into the project directory |
| `fusesoc run --target=sim_vm2 yshestakov:boards:de0` (about 45 minutes) | 18 checks, 0 errors: banner, LED0 follows SW0, INFO (10 LEDs, 13 keys, vm2, 100 MHz, de0), SW3 and BUTTON1 reported, LED8 follows BUTTON1, a virtual press of key 5, BUTTON0 resets the PDP-11, a virtual press of key 10 resets it too |
| 4 mutations of `de0_top.v` (reset ignores the virtual key, LED8 on the wrong key, timer from SW1, button polarity) | all 4 caught |
| `sim_vm2_panel` of `wb_soc` after adding `PANEL_XLEDS` | 16 checks OK |

Not checked: the Quartus synthesis, the fitter, the timing, the pin assignments on a real board.

## Not decided or not done

- **Which CPUs.** Only the vm2 is a target. The other adapters work with the generic RAM, but vm1, vm3 and f11 had vendor
  RAM primitives in the original DE0 project (`*_alib.v`); a Quartus run has to show whether the inferred RAM is enough.
- **Timing.** 100 MHz for the vm2 is the clock the original DE0 target used, on a speed grade 6 device it is a guess;
  `vm2_mux_50` is the fallback. The SDC is new and was never run through TimeQuest.
- **Quartus version.** The original project is a Quartus II 12.1 one. `$readmemh` initialises the inferred RAM from
  `test.mem` in the project directory; if the Quartus version in use does not, the image has to become a `.mif`.
- **The 7-segment display on the panel** (see [panel.md](panel.md)).
