# Status and plan

Everything is verified in simulation (Icarus Verilog) or in software, and the QA7 build `vm2_mux` has
been run on the real board (link, resets, console, the PDP-11 test program). Other boards and CPUs have not.

## Blocks

| Block | State | Notes |
|-------|-------|-------|
| `wb_rst` | ported, extended | identical to `wbc_rst` with the supervisor inputs low; request inputs `sup_rst_i`, `sup_pwr_i` added |
| `wb_uart` | ported | identical to `wbc_uart`, ports unchanged |
| `wb_vic` | ported | identical to `wbc_vic` |
| `wb_uart_vc` | written | console channel with a byte-stream side, 115200 baud pacing |
| `wb_uart_mux` | written (stage 1) | 3 channels, escape framing, reset commands |
| `wb_intercon` | written | one master, N slaves, base and mask decoding |
| `wb_mem` | written | generic inferred RAM, from `wbc_mem_generic` |
| `wb_gpio` | written | the two display registers of the old SoCs |
| `cpu_adapt_vm2` | written | runs the PDP-11 test program, console output identical to the old `wbc_vm2` |
| `cpu_adapt_vm1` | written | with the CPU register block through the slave port; console output identical to the old `wbc_vm1` SoC |
| `cpu_adapt_lsi` | written | LSI-11 with the original microcode ROM; console output identical to the old `wbc_lsi` SoC, bootstrap loader works (start through vector 24, boot mode 11) |
| `cpu_adapt_vm3` | written | 22-bit address with the MMU in the CPU, 32 KB RAM (`MEM_AW = 14`), display registers at 177714; console output identical to the old `wbc_vm3` SoC; bootstrap loader works (32 KB layout, loader at 077744) |
| `cpu_adapt_am4` | written | like the lsi (16-bit address, boot mode); console output identical to the old `wbc_am4` SoC (55 lines); bootstrap loader works (vector 24) |
| `cpu_adapt_f11` | written | 22-bit address, unaddressed fast read (`wbi_una_o`) answered by the VIC, 32 KB RAM, display registers at 177714; console output identical to the old `wbc_f11` SoC; bootstrap loader works (32 KB layout) |
| `cpu_adapt_t11` | written | wraps `t11_wb`: vector levels to the coded priority pins, internal-vector timer (100), IREQ/IVEC test registers through the slave port, no bus timeout (`ACK_UNMAPPED`); console output identical to the old `wbc_t11` SoC (54 lines); bootstrap loader works in simulation (see the restart quirk in [bootloader.md](bootloader.md)) |
| `wb_pc11r` | written | PC11 reader at 177550 on channel 1, polled (no interrupt), request/answer protocol |
| bootstrap loader images | generated for 7 CPUs, run on **all seven CPUs** in simulation | `lib/soc/tst/boot_<cpu>.mem`, see [bootloader.md](bootloader.md) |
| `wb_timer` | **skeleton** | the old SoCs have no separate timer, the tick comes from `wb_rst` |
| `wb_soc` | written, vm2 only | `MUX = 0` serial console, `MUX = 1` console over the link (simulated: banner, typed `0`, warm reset over the link) |
| `wb_panel`, `tools/cpu11_panel.py` | written, simulated, wired into `wb_soc` (`PANEL`) and `qa7_top` (`QA7_PANEL`); QA7 targets build with it; **tested on the board** with `vm2_mux` (INFO, LEDs, virtual keys, SW1/SW2 reset, web server); other CPUs not run with the panel | virtual LEDs and keys on a channel of the link, see [panel.md](panel.md) |
| `tools/cpu11_mux.py` | written | host side, tested against a model and the Verilog bench |
| `boards/de0` | written, **never compiled** (no Quartus): `vm2_mux` (100 MHz) and `vm2_mux_50`; `--setup` writes the Quartus project, the whole top passes a simulation with a stand-in PLL (`sim_vm2`); see [board-de0.md](board-de0.md) |
| `boards/qa7` | `vm2_mux`, `vm3_mux` and `am4_mux` built and **tested on the board**; `f11_mux`, `f11_boot`, `t11_mux`, `t11_boot` built and **tested on the board** (the t11 does not restart reliably after a reset, see [bootloader.md](bootloader.md)); `vm2_boot`, `vm3_boot` and `am4_boot` (bootstrap loader + reader) **tested on the board**, `vm2_mux_100` (100 MHz, 31 ps of slack) **tested on the board** (link test, 1 MB echo, 100 digits of PI) | `vm2_mux`: timing met at 95 MHz (the core board SW2 reset button confirmed by a press, the daughter board SW1 not tried); link, resets, console and PI program checked on hardware, see [board-qa7.md](board-qa7.md) |

## T-11 console stall (found with the 200 us timer tick, fixed in `t11_wb`)

With a timer tick of 200 us the T-11 test program stopped printing after 28 characters (the board did the same about once
in a thousand characters with the normal 20 ms tick). Cause: the T-11 runs the interrupt acknowledge cycle (SEL = 10) for
every interrupt, also for a request with the internal vector (the timer), and `t11_wb` gave the vector strobe to the VIC
every time. If the UART transmitter requested an interrupt while the CPU had already latched the timer request, the VIC
acknowledged (and cleared) the UART request in a cycle that was not for it; the UART request is edge triggered, so nothing
raised it again. Fix in `t11/hdl/wbc/rtl/t11_wb.v`: `wbi_stb_o` is given only if the core latched an external vector
request (`t11_virq` sampled while the core's PI output is high, which matched the core's own latch registers in all
10412 latches of a run). Checked in simulation: the 200 us configuration runs (40 rounds of the echo test), `sim_t11` is
identical to the old SoC, `sim_boot_t11` passes.

On the board (`t11_mux` and `t11_boot` rebuilt with the fix and the panel; WNS +0.671 and +0.604 ns): `t11_boot` loads
the `BR .` tape in 52 of 52 resets, `t11_mux` passes the link test 20 of 20. The no-reset echo soak, which stalled within
about 1000 characters before the fix, ran **1091 rounds (about 280000 characters) before it stalled once**: the fix
removed the common failure (about 300 times rarer), **a second, rarer stall mechanism is still there** and not
understood yet. The simulation hunts could not reach that rate (about 3300
characters per hour of wall time against one stall per 280000 on the board), the board is the fast way to reproduce it.

**Caught on the board** with `t11_mux_dbg` (QA7 target with `QA7_PANEL_DEBUG=1`: the panel shows 7 more LEDs with the state of the
console UART, `tools/board_echo_soak.py` runs the echo soak and reads them): a stall after 48520 characters (8 s). State at the
stall: the transmitter is **ready and its interrupt enabled** (LED9, LED8), **no request** (LED12) and **no request memory**
(LED14), while the echo stops with characters waiting in the transmit ring. The last LED changes show the request and its memory
being set and then cleared by an acknowledge. So a transmitter interrupt was acknowledged without the interrupt service routine
sending a character or disabling the interrupt; as the UART request is edge triggered nothing raises it again.

**The second cause, and a correction of the first fix.** The first fix sampled the pin VEC while the core's PI output was high and
claimed to match the core's latch in 10412 of 10412 latches. That check compared one clock after each latch, **not at the
acknowledge cycle**, and the pin can change between the latch and the acknowledge (the core latches several bus cycles earlier):
a simulation that compared at the start of every acknowledge cycle found `vec_lat` different from the core's latched VEC in 1 of
1066 cycles (the core had latched the timer, the pins already showed the UART request), the original bug through a narrower
window. The real fix: `t11.v` gets one output, `pin_vlat` (the core's own latched VEC, not a pin of the chip), and `t11_wb`
strobes the vector source only when it is 1. Checked in simulation over 3012 acknowledge cycles (2897 external, 115 internal):
0 strobes wrongly given, 0 wrongly withheld; `sim_t11` identical to the old SoC, `sim_boot_t11` passes, the pin-level T-11
testbench output is identical to the committed version.

**On the board** (`t11_mux_dbg` rebuilt with the fix, WNS +0.533 ns): the echo soak ran **7680000 characters in 19 minutes without a
stall**, against a stall after 48520 characters with the first fix and one per at most 280000 before; at that rate about 27 stalls
would be expected. `t11_mux` and `t11_boot` rebuilt with the final core (`pin_vlat`, from the files of cpu11 commit d5bdd09; WNS +0.935 and
+0.212 ns) and tested on the board: `t11_boot` loads the `BR .` tape in 52 of 52 resets; `t11_mux` passes the link test 20 of 20
(`--attempts 1`), a virtual reset (key 0) prints both T-11 messages, and the no-reset echo soak ran **7680000 characters in 19
minutes without a stall**. The results quoted above for these two targets, from the first fix, are superseded by this.

## Plan

The owner's goal is a **supervisor CPU** next to the PDP-11 SoC: it controls the reset and the PLL
configuration, the start address and boot mode, and shares one USB-UART between the PDP-11 console, a
reader (LDA) channel, its own console and a block device emulation.

Done towards it: start options as ports (`start_i`, `boot_i`), the reset request inputs of `wb_rst`, the
multiplexer with the reset commands, the console channel, the host script.

Open, in rough order:

1. A DEC absolute loader (or a small one of our own) for `.lda` files; the reader interrupt; the supervisor channel logic.
2. T-11 restart: fixed in `t11_wb` (supervised cold restart), verified in simulation and on the board (`t11_boot`, `BR .` tape: 52 of 52 resets passed, 7 of 12 failed before the fix); `t11_mux` link test (`--program t11 --attempts 1`) passed 3 runs of 3, every reset restarted at the first attempt.
3. More boards (Gowin, Altera); other CPUs on the QA7.
4. Bus registers for the reset requests and for the start options, run-time configurable reset timing.
5. Block device emulation: a packet channel with a length and a CRC, a storage backend in the host script (floppy, RL02).
6. Flow control per channel if the drop policy turns out to be a problem in use.

## Known limits

- The link uses 108 clocks per bit at 100 MHz and 921600 baud, 0.5 % off; the other side must tolerate it (USB-UART chips do).
- Channel bytes that do not fit into a FIFO are dropped (counted), not delayed.
- `wb_uart_vc` has no break or parity reception.
- `wb_gpio` writes reg1 only for odd byte addresses, a quirk of the old SoC kept on purpose.
- The test images in `lib/soc/tst/` are copied from cpu11 (`xen/tst/`), prebuilt with the PDP-11 toolchain of its docker image; only the vm2 image is here.
