# DDR3 for the QA7: MIG and the Wishbone bridge `wb_ddr3`

Goal: more RAM for the PDP-11 CPUs on the QMTech QA7 (`QM_XC7A35T_DDR3`), above all for the vm3 and f11 with their MMU (22-bit physical address, 4 MB),
where the block RAM allows only 16 to 32 KB. Plan and decisions: the milestones M0 to M4 below.

**Status (2026-12-19): M0 to M2 are done: the bridge works in xsim against the real MIG and DDR3 model, and on the QA7 board the whole 256 MB passes the tests over the USB-UART link.** The CPUs do not use it yet (M3).

## The memory

From the QMTech example `Test04_DDR3_mig_7series_0_ex` (`QM_XC7A35T_DDR3/Software`, Vivado 2016.4), read from its MIG project files:

| | |
|---|---|
| DDR3 device | `MT41J128M16XX-15E`: 128M x 16, **256 MB**, one 16-bit device |
| FPGA | `xc7a35tftg256-1` (the same part as the other QA7 targets), DDR3 bank at 1.5 V |
| MIG | 7-series MIG, DDR3 clock period 2500 ps (**400 MHz, DDR3-800**), PHY ratio 4:1, **`ui_clk` 100 MHz**, 200 MHz input clock, data mask on, no ECC |
| User interface | `app_addr` 28 bits, **128-bit data** (one DDR3 burst of 8 x 16 bit), 16-bit byte mask, command 0 = write, 1 = read |
| Clock | the example gets its 200 MHz from an MMCM (`clk_wiz_0`, 50 MHz in): the MIG is configured "No Buffer", `sys_rst` active low |

A PDP-11 CPU of the 22-bit class (vm3, f11, lsi) addresses at most 4 MB (`wb_soc`: `ADDR_W = 22`), so the DDR3 is far larger than any physical memory the CPUs can use.
The rest could be a backing store for emulated disks (not planned yet).

## What is in the repository

| File | Content |
|------|---------|
| `boards/qa7/ddr3/qa7_ddr3_mig.prj` | the MIG configuration: the QMTech file (the variant with the "No Buffer" system clock) with **one change, `Debug_En` OFF** (no ILA/VIO/debug ports) |
| `boards/qa7/ddr3/create_mig.tcl` | generates the MIG with Vivado 2023.2 (MIG 4.2) from that file, optionally its example design (`ex`) and simulates it (`sim`) |
| `lib/wb_ddr3/rtl/wb_ddr3.v`, `wb_ddr3.core` | the bridge (`yshestakov:wb:wb_ddr3`), no vendor primitives, lints with iverilog |
| `boards/qa7/ddr3/rtl/wb_ddr3_mig.v` | the MIG and the bridge together: DDR3 pins, `sys_clk_i` (200 MHz), Wishbone slave in the `ui_clk` domain |
| `boards/qa7/ddr3/sim/` | the xsim test: `run_xsim.sh`, `mk_tb.py`, `wb_ddr3_test.vh`, `wb_ddr3_test_decl.vh` |
| `boards/qa7/ddr3/rtl/wb_hostmem.v`, `tb/wb_hostmem_tb.v` | M2: a Wishbone master on a channel of the link (commands I, W, R, T), and its iverilog test |
| `boards/qa7/ddr3/rtl/qa7_ddr3_top.v`, `syn/qa7_ddr3.xdc`, `build_ddr3_test.tcl` | M2: the bring-up design (MIG + bridge + `wb_hostmem` + `wb_uart_mux`), its pins and the Vivado batch build |
| `tools/ddr3_test.py` | M2: the host tool (info, write, read, test, suite) |

The Xilinx testbench (clocks, reset, wire delays and the Micron DDR3 model) is example code of the generated MIG and is **not kept in the repository**: `mk_tb.py` patches it at run time.

## The bridge

A Wishbone slave (16-bit data, byte address, `sel[1:0]`) with a **direct-mapped write-back cache with lines of 16 bytes**, which is one DDR3 burst and one 128-bit word of the user interface, so the MIG is
only written and read with whole lines. Write allocate, one request at a time, one clock domain (`ui_clk`).

| Parameter | Meaning |
|-----------|---------|
| `ADDR_W` | bus address width in bytes (22) |
| `CACHE_AW` | log2 of the number of lines (9: 512 lines, 8 KB) |
| `PRELOAD_LINES`, `MEMF` | lines taken from an image (16-bit hex words) at configuration time, valid and dirty, so a test program needs no copy loop (**not tested yet**) |

The FSM: `IDLE` (capture the request, read the tag and the data arrays) - `LOOK` (compare; a hit is answered, a write hit merges the bytes into the line) - on a miss `EVICT` (write the old line back when it is dirty) - `FILLC`
(read command) - `FILLW` (wait for the line, write it to the array) - `FILLD` (the data array write is registered) - `RELOOK` - `LOOK` (now a hit) - `DONE` (acknowledge for one clock).
Nothing is accepted before `init_calib_complete`.

Timing from the simulation (100 MHz `ui_clk`): a **hit is acknowledged 3 clocks (30 ns) after the strobe**; the MIG needs about 300 ns from the read command to the data, so a **miss costs about 0.35 to 0.4 us**,
a dirty miss a little more. Rough estimate for a CPU: with a hit rate of 95 % the average access is about 50 ns. The hit rate for real programs is not measured.

Synthesis alone (Vivado 2023.2, `CACHE_AW` = 9, 100 MHz, out of context, no routing): **207 LUTs, 466 registers, 2 RAMB36 + 1 RAMB18** (the data array is one 128-bit wide RAM with byte write enables;
an earlier version with 16 byte-wide memories needed 17 RAMB18), worst slack +3.2 ns.

## Simulation in xsim

```sh
boards/qa7/ddr3/sim/run_xsim.sh <work dir> [CACHE_AW (default 5)] [random operations (default 300)]
TRACE=1 boards/qa7/ddr3/sim/run_xsim.sh <work dir> 5 0      # also prints the user interface transactions
```

The first call generates the MIG and its example design (about 3 minutes), then compiles the MIG (with its PHY), the Micron model and the bridge and simulates. `SIM_BYPASS_INIT_CAL = "FAST"` (the calibration
is done at 106 us of simulated time). The test master drives the bridge and compares every read of a written byte with a byte level reference model. Tests: sequential writes and reads (cold misses and hits), byte writes,
**conflict misses that go through the DDR3 and come back** (three lines of one index), 300 random reads and writes with random byte selects over 256 KB, and a read back of 8 KB. About 8 minutes of wall time per run on this machine.

| Run | Result |
|-----|--------|
| `CACHE_AW` = 5 (32 lines), 585 operations | PASSED: 150 hits, 435 misses, **145 evictions** through the real DDR3 model |
| `CACHE_AW` = 9 (512 lines), 585 operations | PASSED: 229 hits, 356 misses, 13 evictions |
| Mutants: wrong address of the write back, dirty bit never set, byte selects swapped, tag bit 0 not compared | **all four caught** (26, 28, 12 and 13 errors) |

What the simulation found on the way: the MIG of Vivado 2023.2 from the old project (a) has `calib_tap_*` ports only under `` `ifdef SKIP_CALIB ``, (b) keeps its debug ports when `Debug_En` is ON, and (c) the first version of the
bridge returned stale data after a line fill (the data array write is one clock later than the tag update): the test caught it at the first conflict miss, the trace of the user interface showed that the MIG and the DDR3 were right, and a wait state (`FILLD`) fixed it.

## M2: on the board (2026-12-19)

The design `qa7_ddr3_top`: 50 MHz oscillator, MMCM to 200 MHz (`qa7_pll200`) for the MIG, MIG 7-series, `wb_ddr3` with `ADDR_W` = 28 (the whole 256 MB) and an 8 KB cache, `wb_hostmem` on channel 0 of `wb_uart_mux`
(channel 1 is an echo), everything in `ui_clk` (100 MHz). LEDs: 0 calibrated, 1 command running, 2 MMCM locked, 3 heartbeat, 4 link framing error, 5 link activity.

```sh
# build (about 12 minutes), then program with the pgm script of any QA7 build
vivado -mode batch -source boards/qa7/ddr3/build_ddr3_test.tcl -tclargs <work dir> 9
#   -> <work dir>/prj/ddr3_test.runs/impl_1/qa7_ddr3_top.bit
.venv/bin/python tools/cpu11_mux.py run /dev/ttyUSB0 --channels 2 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid &
.venv/bin/python tools/ddr3_test.py info                    # calibrated: True
.venv/bin/python tools/ddr3_test.py suite [--full]          # the tests below
```

Build result (Vivado 2023.2, strategy `Performance_ExplorePostRoutePhysOpt`): WNS **+0.899 ns**, WHS +0.012 ns, 0 failing endpoints. Three **critical warnings** come from the MIG's own constraint file and do not matter here: it assigns
`sys_rst` to the pin B5 (in this design `sys_rst` is an internal signal) and adds a false path on a net inside the IP.

**The DDR3 calibrated on the first try**, and every test passed (`ddr3_test.py suite --full`):

| Test | Result |
|------|--------|
| spot checks: 8 words at 27 addresses, one per address bit (4 to 27) and the ends | OK, no aliasing over the 256 MB |
| sequential 1M words (2 MB), also at 128 MB | OK: **23.1 MB/s write, 23.5 MB/s read (85 to 87 ns per word)** |
| one word per cache line (stride 8 words): every access a miss | OK: 413 ns per write (dirty line written back and a line read), **337 ns per read** |
| stride of the cache size (8 KB): every access a conflict miss with a write back | OK: the same figures |
| **the whole memory, 128M words, written and read back** | **0 errors** (about 12 s per phase) |
| retention: 32 MB written, 10 s wait, read back | 0 errors |
| bridge counters at the end | 271.6M hits, 40.1M misses, 20.1M evictions |

So the cost of a **miss is about 0.34 us for a clean line and 0.41 us when the old line is dirty**; the hit costs 3 clocks (30 ns) plus the master's own cycle. The sequential rate is not the speed of the bridge but of the test master,
which needs about 5 clocks per word: a CPU will see the hit time of the bridge. The link tests (`wb_hostmem_tb`) are in iverilog; the host tool and the board were exercised together.

A bug the test caught on the way: the last word's error was lost (the reply was built in the same clock as the last compare); fixed with a wait state, `wb_hostmem_tb` checks it (50 of 50 differing words).

## Milestones

| | Content | State |
|---|---------|-------|
| M0 | MIG regenerated for Vivado 2023.2 from the QMTech configuration; the MIG example design simulated in xsim (calibration, `TEST PASSED`) | **done in simulation**; the QMTech example **on the board** is not done |
| M1 | the bridge and its simulation against the real MIG, DDR3 model | **done** (this document) |
| M2 | a board target without a CPU: MIG + bridge + a host master on the link (`wb_hostmem`, not the `wb_dbg` window), the 200 MHz MMCM, throughput and the memory test | **done on the board** |
| M3 | the vm3 with 1 to 4 MB through the bridge: `wb_soc` memory size and the I/O page at the top of the 4 MB, the clock domain crossing between the CPU clock and `ui_clk` (or the SoC at 100 MHz), the reset held until the calibration, cache counters on the panel, PI time against the BRAM version | not started |
| M4 | the f11 and the other CPUs | not started |

## Open points

- **Clock crossing.** The bridge runs in `ui_clk` (100 MHz at 400 MHz DDR3). The best clocks of the CPUs are 85 to 115 MHz (see [board-qa7.md](board-qa7.md)); either the SoC runs at `ui_clk` (works for the vm2, f11, vm1) or the bridge gets
  an asynchronous crossing (a few clocks more per miss, hidden by the cache).
- **DDR3 speed.** 400 MHz on a -1 speed grade device: the MIG 4.2 generated it without complaint, but check the limit in the data sheet; 333 MHz (period 3000 ps) gives `ui_clk` 83.3 MHz.
- **Cache policy.** Write-back as implemented; a write buffer or a larger cache can follow the first measurements.
- **I/O page.** The 4 MB of the 22-bit space include the I/O page at the top (8 KB); the bridge must not cover it (the interconnect decodes a power of two now).
- **Not simulated:** the preload of an image, long runs, refresh and temperature effects on the board.
