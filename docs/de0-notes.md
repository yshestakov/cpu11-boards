# DE0 notes: what carries over from the QA7 work

Written 2026-12-18 for continuing on a machine that has a Terasic DE0 attached (host `samar`). It does not repeat
[board-de0.md](board-de0.md) (the DE0 board layer: files, link, switches, what was checked); it says what the QA7 work learned that applies to the DE0,
what does not carry over, and where to start. Items marked **(check)** are from memory or untested and have to be verified on the new machine.

## 1. Where the DE0 is today

| Item | State |
|------|-------|
| `boards/de0/` (top, PLLs, pins script, SDC, testbench) | written; **never compiled by Quartus, never on a board** (board-de0.md) |
| Targets | `vm2_mux` (100 MHz), `vm2_mux_50` (50 MHz), `sim_vm2`; **only the vm2** |
| Simulation | `sim_vm2` passes (18 checks, about 45 minutes) with a stand-in PLL |
| Debug module, GDB | **not wired in `de0_top.v`** (no `DEBUG` parameter, link has the channels 0..3 only); `docs/wb-dbg.md` says "the DE0 board is not changed" |
| Original project | `xen/de0` and `xen/soc_de0.core` of the cpu11 repository: vm1, vm2, vm3, lsi, f11, am4 (Quartus II 12.1 era, never compiled by FuseSoC either) |

The QA7 is the reference: everything below was done there first, on all seven CPUs.

## 2. The DE0 is not a QA7: differences that matter

| | QMTech QA7 (Artix-7 XC7A35T-1) | Terasic DE0 (Cyclone III EP3C16F484**C6**) |
|---|--------------------------------|------------------------------------------|
| Logic | 20,800 LUT6 (33k logic cells) | about 15k LEs (LUT4): expect clearly more LEs than the LUT counts of board-qa7.md; the f11 (4058 LUTs there), vm3 and the debug module may not fit or may fit tightly **(check)** |
| Block RAM | 50 RAMB36 | 56 M9K (504 kbit in total) **(check)**: the 32 KB layouts (vm3, f11), the MMU RAMs, the microcode ROMs and `wb_dbg` all compete for it |
| Speed | clocks 75 to 125 MHz reached | speed grade 6, slower: the 100 MHz of the original DE0 target is "a guess" (board-de0.md); start at 50 MHz |
| Host link | CP2102 USB-UART, 921600 baud, plugged into the board | **RS-232 DB9** (ADM3202 level shifter), 460800 baud: a USB-RS232 adapter is needed, a 3.3 V USB-UART will not work |
| Programming | Vivado, JTAG | Quartus, USB-Blaster on the board's mini-USB **(check the cable and the driver on samar)** |
| Tools in this repo | `build_one.sh`-style Vivado flows (not in the repo, scratch scripts) | `fusesoc run --target=... yshestakov:boards:de0` generates a Quartus project; `quartus_sh --flow compile` is not run by FuseSoC here |

The link speed halves: GDB, the memory loader and the panel run at 460800 baud, about half of the QA7's rate. Bandwidth is not a problem for the panel and the console;
a program download (`load`) and the soak tests take about twice as long.

## 3. What carries over unchanged

- **The SoC.** `lib/soc/wb_soc.v`, the CPU adapters, `wb_uart_mux`, the panel, the bootstrap loader and its PC11 reader, `wb_dbg`: board independent, verified on seven CPUs
  (see [architecture.md](architecture.md), [verification.md](verification.md)).
- **The host tools.** `tools/cpu11_mux.py run <tty> --baud 460800 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid`, `tools/board_link_test.py` (it reads `--pidfile`; it
  checks the echo of 20000 random bytes, warm and power reset, the PI program), `tools/board_boot_test.py`, `tools/board_dbg_test.py --soak`, `tools/cpu11_gdb.py`, `tools/cpu11_dbg.py`.
  Run them in the `.venv` of the repository (`pyserial`).
- **The PDP-11 side.** The PI test program images (`lib/soc/tst/*.mem`), the debug demo images (`dbg_demo_*.mem`), the bootstrap tapes, `boot_loader.py`.
- **GDB.** The PDP-11 GDB is built by `gdb-port/build.sh` (about 3 minutes on 16 cores, needs a C++ toolchain and network access for the upstream clone, or `UPSTREAM_REFERENCE=<local clone>`),
  usage in [gdb-port.md](gdb-port.md). Example programs: `gdb-port/example/`, `pdp11-toolchain` (branch `fix/hello-gcc-sav`, bare-metal tape in `hello-gcc/bare`).
- **The design lessons below.**

## 4. QA7 lessons that apply to the DE0

1. **Slack at a relaxed clock is not Fmax.** The vm1 showed +4.9 ns at 50 MHz and closed at 100 MHz. The only way to know is to build at the higher clock.
   Build the clocks as separate targets and keep the failing results in the documents, as board-qa7.md does.
2. **The implementation settings matter as much as the clock.** On the Vivado side the three strategies differed by 0.1 to 0.2 ns on the same design and none was best everywhere;
   the vm3 closed 85 MHz only with a non-default one. On Quartus expect the same from the fitter effort, `SEED` and the physical synthesis options
   **(check which are available in the Quartus version of samar)**: try more than one before concluding that a clock is out of reach.
3. **`wb_dbg` costs clock where its paths are the critical ones.** The failing paths were the address comparators and `sticky_a` / `hit_addr` (vm1 125 to 100 MHz, f11 115 to 110 MHz).
   On a slower, smaller FPGA expect the debug module to limit the clock more, and to cost real resources (about 3800 LUTs on the vm1 QA7 target, 4 block RAMs).
4. **Measure the speed on the board.** The demo loop with the debug interface (stop, read R0, run a fixed time, stop, read again, two durations so that the stop latency cancels)
   gave exactly 1,000,000 and 1,999,000 iterations/s at 50 and 100 MHz for the vm1. Use runs short enough that the 16-bit R0 does not wrap.
5. **The link divisor.** `DE0_LINK_BAUD` is floored: choose the value from the divisor you want (`floor(clock / baud)`), as in board-de0.md (109 at 50 MHz, `458000`).
6. **Memory images.** On Vivado the images need `file_type: mem` plus `copyto`; on Quartus `$readmemh` of an inferred RAM may not initialise it, the image may have to be a `.mif`
   (board-de0.md "Not decided"); the CPU microcode ROMs need the same care. Look for "read successfully" style messages in the synthesis log, and verify with the first run (the banner).
7. **String macros with quotes** (ROM file names) break the Quartus project script written by FuseSoC: set them from a Tcl file (`de0_macros_<cpu>.tcl` in cpu11, `docs/fusesoc.md` there).
   The `ram_vendor` flag removes the generic RAM models of vm1, vm3 and f11 so the board can supply Altera ones (`*_alib.v` of cpu11); whether the inferred RAM is enough is open.
8. **Do not trust a quick test.** Several "bugs" on the QA7 were setup errors (a stack pointer in the interrupt vectors, a program over the demo handlers, wrong radix). Reprogram the FPGA before
   concluding anything after an odd result, and link test programs at 0x1000 with `set $sp = 02000`.
9. **Reset and start conventions are per CPU** (start at address 0 or via vector 24, PSW 340, T-11 needs `QA7_START`-like handling: `DE0_START`); the DE0 top already carries the same macros as the QA7 top (`DE0_CPU_ID`, `DE0_START`, `DE0_MEM_AW`, ...).

## 5. First steps on the new machine

1. **Install and check the tools** **(check each)**: a Quartus version that supports Cyclone III (the original project is a Quartus II 12.1 one; `/tank/modelsim-q13` on the
   old machine suggests 13.x; some newer Quartus Prime Lite releases dropped Cyclone III, so confirm before installing), the USB-Blaster driver (`jtagconfig` lists the cable),
   `iverilog`, FuseSoC in a venv (`pipx install fusesoc` or a venv, not the system Python), the `pdp11-aout-*` toolchain, a USB-RS232 adapter (`/dev/ttyUSB*`, add yourself to `dialout`).
2. **Clone and set up**: `cpu11` and `cpu11-boards` (branch `main`; the QA7 clock work is on `feat/qa7-new-clocks` until merged). `cpu11-boards` needs the CPU library as `deps/cpu11` (a git clone of
   `https://github.com/yshestakov/cpu11.git`, ignored by git, registered by its `fusesoc.conf`; `git clone ... deps/cpu11` as in its README); check which commit the old machine has there
   (`git -C deps/cpu11 log -1`; it was `d5bdd09 t11_wb: strobe the vector source by the VEC the core latched` on 2026-12-18) and use the same one. Run `.venv/bin/python -m unittest` of the host tools first (no hardware needed).
3. **Generate and read**: `fusesoc --config fusesoc.conf run --setup --target=vm2_mux_50 yshestakov:boards:de0`, then check the Quartus project script (device, 18 Verilog files, `de0_pins.tcl`, SDC).
4. **Compile at 50 MHz first** (`quartus_sh --flow compile <project>`): read the fitter report (LEs, M9K), the TimeQuest result (the SDC was never run), unconnected-pin and latch warnings, and the memory initialisation messages.
5. **Program and test**: `quartus_pgm -c USB-Blaster -m jtag -o "p;<file>.sof"` **(check the exact syntax)**; then
   `tools/cpu11_mux.py run /dev/ttyUSB0 --baud 460800 ...` and `tools/board_link_test.py --pidfile /tmp/cpu11.pid`. Expected: banner, echo, PI digits; the switches and buttons
   through the panel (board-de0.md).
6. **Then** 100 MHz for the vm2 (the original target's clock; expect to need `vm2_mux_50` as the fallback), then the other CPUs one at a time as targets (start with the smallest: lsi, am4, vm2),
   then the bootstrap loader (`DE0_READER=1`, tape service as on the QA7).
7. **Debug module and GDB last**: add a `DE0_DEBUG` parameter and the channel 4 plumbing as `qa7_top.v` does (`QA7_DEBUG`, the 5-channel link), check that it fits, then
   `tools/board_dbg_test.py --soak` and a GDB session ([gdb-port.md](gdb-port.md), `gdb-port/pdp11.gdbinit`).

## 6. Where the rest of the QA7 work is documented

| Topic | Document |
|-------|----------|
| the clocks of all seven CPUs, strategies tried, what failed | [board-qa7.md](board-qa7.md) (section "Clocks of the seven CPUs") |
| the debug module, per-CPU facts, the vm1 clock limit | [wb-dbg.md](wb-dbg.md) |
| the GDB design and the PDP-11 port | [gdb-plan.md](gdb-plan.md), [gdb-host.md](gdb-host.md), [gdb-port.md](gdb-port.md) |
| the link, the bootstrap loader and tapes | [uart-mux.md](uart-mux.md), [bootloader.md](bootloader.md) |
| RT-11 formats and linking with RT-11 libraries (not DE0 specific) | [rt11-plan.md](rt11-plan.md) |
