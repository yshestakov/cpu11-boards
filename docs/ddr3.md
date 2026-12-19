# DDR3 for the QA7: MIG and the Wishbone bridge `wb_ddr3`

Goal: more RAM for the PDP-11 CPUs on the QMTech QA7 (`QM_XC7A35T_DDR3`), above all for the vm3 and f11 with their MMU (22-bit physical address, 4 MB),
where the block RAM allows only 16 to 32 KB. Plan and decisions: the milestones M0 to M4 below.

**Status (2026-12-19): M0 and M1 are done in simulation, nothing is on the board yet.** The bridge works against the real MIG, its PHY and the Micron DDR3 model in xsim.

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

## Milestones

| | Content | State |
|---|---------|-------|
| M0 | MIG regenerated for Vivado 2023.2 from the QMTech configuration; the MIG example design simulated in xsim (calibration, `TEST PASSED`) | **done in simulation**; the QMTech example **on the board** is not done |
| M1 | the bridge and its simulation against the real MIG, DDR3 model | **done** (this document) |
| M2 | a board target without a CPU: MIG + bridge + the link and the memory window of `wb_dbg` (host reads and writes the DDR3), the clock (50 to 200 MHz MMCM), the DDR3 pins and constraints (from the example's `example_top.xdc`), throughput and a long memory test | not started |
| M3 | the vm3 with 1 to 4 MB through the bridge: `wb_soc` memory size and the I/O page at the top of the 4 MB, the clock domain crossing between the CPU clock and `ui_clk` (or the SoC at 100 MHz), the reset held until the calibration, cache counters on the panel, PI time against the BRAM version | not started |
| M4 | the f11 and the other CPUs | not started |

## Open points

- **Clock crossing.** The bridge runs in `ui_clk` (100 MHz at 400 MHz DDR3). The best clocks of the CPUs are 85 to 115 MHz (see [board-qa7.md](board-qa7.md)); either the SoC runs at `ui_clk` (works for the vm2, f11, vm1) or the bridge gets
  an asynchronous crossing (a few clocks more per miss, hidden by the cache).
- **DDR3 speed.** 400 MHz on a -1 speed grade device: the MIG 4.2 generated it without complaint, but check the limit in the data sheet; 333 MHz (period 3000 ps) gives `ui_clk` 83.3 MHz.
- **Cache policy.** Write-back as implemented; a write buffer or a larger cache can follow the first measurements.
- **I/O page.** The 4 MB of the 22-bit space include the I/O page at the top (8 KB); the bridge must not cover it (the interconnect decodes a power of two now).
- **Not simulated:** the preload of an image, long runs, refresh and temperature effects on the board.
