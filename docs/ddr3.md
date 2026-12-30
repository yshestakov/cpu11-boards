# DDR3 for the QA7: MIG and the Wishbone bridge `wb_ddr3`

Goal: more RAM for the PDP-11 CPUs on the QMTech QA7 (`QM_XC7A35T_DDR3`), above all for the vm3 and f11 with their MMU (22-bit physical address, 4 MB),
where the block RAM allows only 16 to 32 KB. Plan and decisions: the milestones M0 to M4 below.

**Status (2026-12-19): M0 to M4 (f11) are done: the bridge works in xsim against the real MIG and DDR3 model, the whole 256 MB passes the tests on the QA7 board, and the vm3 and the f11 run from the DDR3 and test 2 MB of it through their 22-bit MMUs.** The vm2, the am4, the lsi, the vm1 and the t11 run from the DDR3 too (at 50 MHz, no MMU).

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

## The clocks, and how they relate

```
50 MHz oscillator
   |  qa7_pll200 (MMCM, xpll.v)                     200 MHz  = sys_clk_i of the MIG (also the reference clock of its IDELAYCTRL)
   |     |  MIG: its own MMCM, VCO = 200 x 4 = 800 MHz (qa7_ddr3_mig.prj: InputClkFreq 200, MMCM_VCO 800)
   |     |     VCO / 2 = 400 MHz   the DDR3 clock CK (TimePeriod 2500 ps)    -> 800 Mbit/s on every data pin (both edges), DDR3-800
   |     |     VCO / 8 = 100 MHz   ui_clk = CK / 4 (PHY ratio 4:1)           -> 128 bit per ui_clk = one burst of 8 x 16 bit
   |     |                 |  qa7_ui_pll (MMCM from ui_clk): 800 MHz VCO / DIV    -> the SoC clock sys_clk_p / sys_clk_n (QA7_DDR3_DIV)
   |     |                 |       DIV = 8: 100 MHz (f11),  DIV = 16: 50 MHz (vm3, vm2, am4)
   |     |                 |       with the cache in the SoC clock (QA7_DDR3_CDC = 1): VCO = 100 MHz x MULT10 / 10 (QA7_DDR3_MULT10), any clock, e.g. MULT10 95, DIV 10: 95 MHz
```

- **The DDR3 speed is fixed by the MIG, not by the SoC.** `TimePeriod` (2500 ps) and the 200 MHz input clock set the DDR3 clock, the burst timing and the refresh interval (the MIG computes the memory timings, tRFC, tREFI, CAS latency, as counts of its clocks
  for that period). The MIG accepts the 200 MHz input only for certain periods: 3000, 3125, 3200 and 3300 ps were refused ("setting to nearest possible input clock period"), and a mismatch would run the memory at a clock its refresh counts were not computed for.
  Other periods need another input clock (a different MMCM multiplier), not tried.
- **`ui_clk` is the DDR3 clock divided by 4.** One 128-bit word per `ui_clk` (16 bytes per 10 ns = 1.6 GB/s) is exactly the data rate of the 16-bit DDR3 at 800 Mbit/s, which is why the PHY ratio is 4:1. The bridge works in `ui_clk`.
- **The SoC clock is independent of the DDR3 speed.** With the bridge `wb_ddr3` it has to be related to `ui_clk` by a ratio that keeps the edges aligned (1 or 1/2 here, a ratio like 4/5 would leave 2.5 ns windows); with the cache in the SoC clock (`wb_ddr3_cc`, below) it can be any clock. It does not make the memory faster or slower. What it changes is
  how the fixed memory time looks to the CPU: a hit is 30 ns (3 `ui_clk`), a miss about 300 to 380 ns, the longest access 570 ns, in nanoseconds whatever the SoC clock is; counted in SoC clocks that is twice as many at 100 MHz as at 50 MHz,
  which matters for the bus timers of the CPUs (f11 and am4: 64 clocks, vm2: 51 clocks).
- **Constraints.** The MIG's own constraint file (generated with the IP) holds the pins and I/O standards of the DDR3 (SSTL15), the bank and delay-group settings of the PHY and the false paths inside it; it has no clock period of its own in the "No Buffer"
  mode. The clocks are not constrained by hand: the 50 MHz input has a `create_clock` in `qa7.xdc`, Vivado derives the 200 MHz, the MIG's clocks and the SoC clock through the MMCMs, and times the paths between `ui_clk` and the SoC clock as paths between
  related clocks (a 10 ns or 20 ns window), which is why the slack of the DDR3 builds is small (WNS +0.1 to +0.9 ns, WHS +0.01 to +0.04 ns): they are the MIG's own paths and the crossing.
- **Open:** the data sheet limit of the speed grade -1 for DDR3 (400 MHz is accepted by the MIG 4.2 and works on the board; the limit itself was not checked).

## What is in the repository

| File | Content |
|------|---------|
| `boards/qa7/ddr3/qa7_ddr3_mig.prj` | the MIG configuration: the QMTech file (the variant with the "No Buffer" system clock) with **one change, `Debug_En` OFF** (no ILA/VIO/debug ports) |
| `boards/qa7/ddr3/create_mig.tcl` | generates the MIG with Vivado 2023.2 (MIG 4.2) from that file, optionally its example design (`ex`) and simulates it (`sim`) |
| `lib/wb_ddr3/rtl/wb_ddr3.v`, `wb_ddr3.core` | the bridge (`yshestakov:wb:wb_ddr3`), no vendor primitives, lints with iverilog |
| `boards/qa7/ddr3/rtl/wb_ddr3_mig.v` | the MIG and the bridge together: DDR3 pins, `sys_clk_i` (200 MHz), Wishbone slave in the `ui_clk` domain |
| `boards/qa7/ddr3/sim/` | the xsim test: `run_xsim.sh`, `mk_tb.py`, `wb_ddr3_test.vh`, `wb_ddr3_test_decl.vh` |
| `lib/wb_hostmem/rtl/wb_hostmem.v`, `tb/wb_hostmem_tb.v` (moved from `boards/qa7/ddr3`, core `yshestakov:wb:wb_hostmem`, parameter `ID` is the first two bytes of the `I` reply) | M2: a Wishbone master on a channel of the link (commands I, W, R, T), and its iverilog test |
| `boards/qa7/ddr3/rtl/qa7_ddr3_top.v`, `syn/qa7_ddr3.xdc`, `build_ddr3_test.tcl` | M2: the bring-up design (MIG + bridge + `wb_hostmem` + `wb_uart_mux`), its pins and the Vivado batch build |
| `tools/ddr3_test.py` | M2: the host tool (info, write, read, test, suite) |
| `boards/qa7/ddr3/rtl/qa7_ui_pll.v`, `mig_ip.tcl`, `mem128.tcl` | M3: the 50 MHz SoC clock from `ui_clk`, the MIG IP in the FuseSoC project, the converter of the image to 128-bit lines |
| `boards/qa7/qa7.core`: targets `vm3_ddr3`, `vm3_ddr3_mmu` | M3: the vm3 with a 2 MB RAM window in the DDR3 (PI program / MMU memory test) |
| `lib/soc/rtl/wb_soc.v` (`MEM_EXT`), `boards/qa7/rtl/qa7_top.v` (`QA7_DDR3`) | M3: the RAM port of the SoC and the DDR3 variant of the board top |
| `lib/soc/tst/vm3_mmutest.s`, `.mem`, `mkmem.py` | M3: the MMU test program of the vm3 and the script that makes its image |
| `boards/qa7/qa7.core`: targets `f11_ddr3`, `f11_ddr3_mmu`, `f11_ddr3_mmu_50` | M4: the f11 with a 2 MB RAM window in the DDR3 at 100 MHz (PI program / MMU test), and the MMU test at 50 MHz |
| `boards/qa7/qa7.core`: targets `vm2_ddr3`, `vm2_ddr3_mem`; `lib/soc/tst/vm2_memtest.s`, `.mem` | M4: the vm2 with the RAM in the DDR3 at 50 MHz (PI program / memory test) |
| `boards/qa7/qa7.core`: targets `am4_ddr3`, `am4_ddr3_mem` | M4: the am4 with the RAM in the DDR3 at 50 MHz (PI program / the memory test of the vm2) |
| `boards/qa7/qa7.core`: targets `t11_ddr3`, `t11_ddr3_mem` | M4: the t11 with the RAM in the DDR3 at 50 MHz (the t11 test program / the memory test of the vm1) |
| `boards/qa7/qa7.core`: targets `vm1_ddr3`, `vm1_ddr3_mem`; `lib/soc/tst/vm1_memtest.s`, `.mem` | M4: the vm1 with the RAM in the DDR3 at 50 MHz (PI program / memory test) |
| `boards/qa7/qa7.core`: targets `lsi_ddr3`, `lsi_ddr3_mem` | M4: the lsi with the RAM in the DDR3 at 50 MHz (PI program / the memory test of the vm2) |

The Xilinx testbench (clocks, reset, wire delays and the Micron DDR3 model) is example code of the generated MIG and is **not kept in the repository**: `mk_tb.py` patches it at run time.

## The bridge

A Wishbone slave (16-bit data, byte address, `sel[1:0]`) with a **direct-mapped write-back cache with lines of 16 bytes**, which is one DDR3 burst and one 128-bit word of the user interface, so the MIG is
only written and read with whole lines. Write allocate, one request at a time, one clock domain (`ui_clk`).

| Parameter | Meaning |
|-----------|---------|
| `ADDR_W` | bus address width in bytes (22) |
| `CACHE_AW` | log2 of the number of lines (9: 512 lines, 8 KB) |
| `PRELOAD_LINES`, `MEMF` | lines taken from an image (16-bit hex words) at configuration time, valid and dirty, so a test program needs no copy loop (**not tested yet**) |

The FSM: `IDLE` (first the write of a parked victim; else capture the request and read the tag and data arrays) - `LOOK` (compare; a hit is answered, a write hit merges the bytes into the line; a miss parks a dirty old line in a
victim buffer and starts the read of the new line) - `FILLC` (the read command is taken) - `FILLW` (the line arrives: the CPU is **answered from the arriving line**, merged with a write, and the arrays get it) - `DONE` (acknowledge for `ACK_HOLD` clocks)
- later `VICW` (the victim is written to the DDR3 before the next request is taken: **write behind**, the CPU does not wait for it). Nothing is accepted before `init_calib_complete`. (The first version wrote the victim before the read and looked the line up again
after the fill: 414 / 336 ns per dirty / clean miss; the write behind and the answer from the arriving line gave 376 / 304 ns.)

**Latency monitor.** `lat_max` (the longest access in clocks from the capture to the acknowledge) and `cnt_slow` (accesses over `SLOW_THR` = 62 clocks) are in the `I` reply of `wb_hostmem`. Measured on the board over 64 million misses (half of
them with a dirty victim): **longest access 57 clocks (570 ns) with the new bridge (59 with the first version), none over 62**. The maximum is set by the refresh and ZQ calibration stalls of the DDR3 controller, not by the bridge.

Timing: a **hit is acknowledged 3 clocks (30 ns) after the strobe**; a **clean miss costs about 0.30 us, a dirty miss about 0.38 us** (the test master adds a few clocks per word); the longest access seen is 57 clocks. Rough estimate for a CPU: with a hit rate of 95 % the average access is
about 50 ns. The hit rate for real programs is not measured.

Synthesis alone (Vivado 2023.2, `CACHE_AW` = 9, 100 MHz, out of context, no routing): **207 LUTs, 466 registers, 2 RAMB36 + 1 RAMB18** (the data array is one 128-bit wide RAM with byte write enables;
an earlier version with 16 byte-wide memories needed 17 RAMB18), worst slack +3.2 ns.

## The cache in the SoC clock (`wb_ddr3_cc`, `QA7_DDR3_CDC = 1`)

The bridge `wb_ddr3` works in `ui_clk`, so the SoC clock had to be `ui_clk` or `ui_clk` / 2 (a vm2 at 94.1 MHz failed timing by 4.1 ns, see [board-qa7.md](board-qa7.md)). `wb_ddr3_cc` (`lib/wb_ddr3/rtl/wb_ddr3_cc.v`, same
MIG ports plus `ui_clk_i`, `ui_rst_i`) keeps the **cache arrays, the lookup, the FSM and the counters in `wb_clk_i`** (the SoC clock). Only a miss crosses into `ui_clk`, as **one request over a toggle handshake**:

- the SoC side holds the victim (address, data, valid) and the line address and toggles `req_t`; the `ui_clk` side sees it through a 2-flop synchronizer (`ASYNC_REG`), writes the dirty victim if there is one, reads the new line, latches the 128 bits and toggles `ack_t`;
  the SoC side sees `ack_t` through its own synchronizer and fills the line. The held values do not change while a request is open, so they need no synchronizers (the constraint below bounds them).
- `busy = req_t != ack_s[1]`: a new access is accepted only when not busy, so a reset of the SoC in the middle of a miss is harmless (the request completes, nothing is lost or doubled); `init_calib_complete` is synchronized in.
- A hit is acknowledged 3 clocks after the strobe as before; there is no `ACK_HOLD`. The victim write is no longer parked behind the answer: a miss waits for it (a few clocks more per miss, in `ui_clk` terms the same ~0.3 us).
- **Constraint** `boards/qa7/syn/qa7_ddr3_cdc.xdc` (fileset `ddr3_cdc`, read after `qa7.xdc` and before `qa7_sd_async.xdc`): `set_max_delay -datapath_only 8.0` in both directions between the SoC clock and `ui_clk`. The clocks are found with
  `get_clocks -of_objects [get_pins uipll/clk0_buf/O]` and `[get_nets ui_clk]`, so the constraint needs the clocks to exist (a missing clock gives "No clocks found" in the log: check it). The slack of the paths over the crossing was 2.5 and 4.5 ns against the 8 ns bound (vm3, 85 MHz).
- **Clock.** `qa7_ui_pll` gets `MULT10`: the VCO is 100 MHz x `MULT10` / 10 (600 to 1200 MHz), the SoC clock VCO / `DIV`, the SD clock (`ASYNC = 1`) VCO / `SD_DIV` = 50 MHz. Examples: 85 MHz = 850 / 10, `SD_DIV` 17; 90 = 900 / 10, 18; 95 = 950 / 10, 19; 115 = 1150 / 10, 23; 125 = 1000 / 8, 20.
  `QA7_LINK_BAUD` is chosen so that the divisor `SYSCLK / baud` rounds to a value near the 925000 of the host.
- **Reset** of the cache: `ddr3_rs`, a 2-flop synchronizer in `qa7_top.v` released by `sys_plock`.

Simulation: `fusesoc run --target=sim_cc yshestakov:wb:wb_ddr3 --WBP=<SoC clock period in ps>` (bench `lib/wb_ddr3/tb/wb_ddr3_cc_tb.v`: a model of the MIG interface with random `app_rdy` / `app_wdf_rdy` / read latency, a reference memory, random byte and word accesses,
random resets in the middle of a miss; it fails on any difference, on a read after an unfinished write, and if it is vacuous). PASS at 8.5, 9.1, 10, 7.692, 11.719, 13.333 and 20 ns, about 34500 accesses with 28000 misses and 13400 dirty evictions per run.
Four mutations (no victim write, no wait for the line, a corrupted fill line, no ack toggle) are caught.

Results on the board (RT-11 from the card, 6 resets each): vm3 85, lsi 85, am4 90, vm2 95, vm1 120 / 125 and f11 115 MHz, see [board-qa7.md](board-qa7.md).

**`lat_max` of `wb_ddr3_cc` on the board (2026-12-30)**, read with `cpu11_panel.py stats` after 3 resets with the RT-11 suite and `COPY *.* NL:` (about 1.9 M misses, 1.1 M write-backs, hit rate 99.8 to 99.9 % per run).
`lat_max` and `cnt_slow` (threshold `SLOW_THR` = 62) count **SoC clocks** here:

| CPU | SoC clock | longest access | in ns | over 62 clocks |
|-----|-----------|----------------|-------|----------------|
| vm3 | 85 MHz | 57 clocks | 671 ns | 0 |
| lsi | 85 MHz | 57 clocks | 671 ns | 0 |
| am4 | 90 MHz | 60 clocks | 667 ns | 0 |
| vm2 | 95 MHz | 63 clocks | 663 ns | 1022 |
| f11 | 115 MHz | 76 clocks | 661 ns | 15047 |
| vm1 | 120 MHz | 79 clocks | 658 ns | 15100 |
| vm1 | 125 MHz | 82 clocks | 656 ns | 20913 |

- **The longest access is 656 to 671 ns whatever the SoC clock** (the old bridge: 570 ns). The 90 to 100 ns more are the two crossings of a miss and the wait for the victim write; the maximum itself comes from the refresh and calibration stalls of the MIG.
- **The bus timers did not fire** although the f11 (76 clocks against 64), vm1 (79, 82) and vm2 (63 against 51) exceed their limits: the grant `MEM_GNT` stops the bus timer while the DDR3 answers (below), so the limit does not apply to DDR3 accesses.
- **The panel shows wrong nanoseconds for the `_cc` targets**: `qa7_top.v` reports `ui_clk` (100 MHz) as the memory clock (`QA7_MEM_10KHZ` 10000), so `cpu11_panel.py stats` prints `57 clocks = 570 ns` where it is 57 clocks of 85 MHz = 671 ns. Divide the clocks by the SoC clock yourself
  (the panel `info` shows it). Setting `QA7_MEM_10KHZ` to the SoC clock when `QA7_DDR3_CDC = 1` fixes it; not done yet (it changes the RTL, the `_cc` bitstreams above were measured without it).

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

So the cost of a **miss is about 0.34 us for a clean line and 0.41 us when the old line is dirty** (figures of the first bridge; the write behind of M4 brought them to 0.30 and 0.38 us); the hit costs 3 clocks (30 ns) plus the master's own cycle. The sequential rate is not the speed of the bridge but of the test master,
which needs about 5 clocks per word: a CPU will see the hit time of the bridge. The link tests (`wb_hostmem_tb`) are in iverilog; the host tool and the board were exercised together.

A bug the test caught on the way: the last word's error was lost (the reply was built in the same clock as the last compare); fixed with a wait state, `wb_hostmem_tb` checks it (50 of 50 differing words).

## M3: the vm3 runs from the DDR3 (2026-12-19)

**Structure.** `wb_soc` got a parameter `MEM_EXT` and a Wishbone master port `mem_*` for its RAM window; with `MEM_EXT = 1` the block RAM `wb_mem` is not built. The board top `qa7_top` has a DDR3 variant (`QA7_DDR3`): the MIG
and the bridge as in M2, and the SoC clock is **`ui_clk` / 2 = 50 MHz** from an MMCM (`qa7_ui_pll`) fed by `ui_clk`. The clocks are related, so static timing analysis checks the crossing and no synchronizers are needed; a 50 MHz master
sees a one clock acknowledge of the 100 MHz bridge only by chance, so the bridge holds it for two clocks (`ACK_HOLD = 2`). The CPU stays in reset until the DDR3 is calibrated (`ext_ready`). The window is 2 MB (`QA7_MEM_AW = 20`),
a power of two below the I/O page; the cache has 2048 lines of 16 bytes (32 KB) and is **preloaded with the test image** (`QA7_DDR3_IMG_LINES`), so the CPU finds its program at reset.

**Why 50 MHz.** The DDR3 clock is fixed by the 200 MHz input of the MIG: the MIG accepts that input only for 400 MHz (`ui_clk` 100 MHz); the periods 3000, 3125, 3200 and 3300 ps were tried and the generator replaced the 200 MHz by another
input frequency, which would run the memory at a clock its timing counts (the refresh interval too) were not computed for. The vm3's best clock is 85 MHz and the vm3 cannot do 100 MHz, so a divisor of 2 is the simple choice.
A faster SoC clock needs a real clock domain crossing (a few more clocks per miss, hidden by the cache); not done.

```sh
fusesoc --config fusesoc.conf run --build-root <dir> --target=vm3_ddr3 yshestakov:boards:qa7        # the PI program; --target=vm3_ddr3_mmu: the MMU test
.venv/bin/python tools/cpu11_mux.py run /dev/ttyUSB0 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid &
.venv/bin/python tools/board_link_test.py --pidfile /tmp/cpu11.pid                                    # vm3_ddr3
```

Build: WNS **+0.906 ns**, WHS +0.014 ns, 0 failing endpoints.

**What went wrong first, and why a simulation did not show it.** The first bitstream printed nothing. The panel (`cpu11_panel.py show`) showed the CPU out of reset, and the initial contents of the cache RAM in the routed design
(`INIT_00` of the RAMB36, read from the checkpoint) were **all zero**: Vivado does not turn an `initial` block that copies a second array into a RAM into initial contents, only a `$readmemh` straight into the RAM array. The CPU found zeros in the
vectors and halted. The fix: `IMG_WIDE = 1`, the image is a file with one 128-bit line per cache line (`test128.mem`, made from `test.mem` by `mem128.tcl` in the project flow) and is read into the array directly; the INIT values are checked
in the routed design. The xsim test has the same option (`WIDE=1 PRELOAD=1 HALF=1`: wide image, preload, master at half the clock): the preloaded lines read back from the cache with no miss, the dirty preloaded lines are written back to
the DDR3 on eviction and come back intact.

**On the board** (`board_link_test.py`, `vm3_ddr3`): the banner, the PI calculation (30 digits, also 300 and 600), warm and power reset: all checks pass. The test program reports its time in system ticks (50 Hz):

| PI, 600 digits | Ticks (20 ms) | Seconds | Scaled to 50 MHz |
|----------------|---------------|---------|------------------|
| vm3, DDR3 RAM, 50 MHz (`vm3_ddr3`) | 96 | 1.92 | 96 |
| vm3, block RAM, 80 MHz (`vm3_mux_80`) | 62 | 1.24 | 99 |

**At the same clock the vm3 with the DDR3 is as fast as with the block RAM** on this program (it fits the cache: almost every access is a hit, and a hit takes 3 `ui_clk` cycles = 30 ns, which is two clocks of the SoC, as the block RAM).
This says nothing yet about programs larger than the cache.

**The MMU test** (`vm3_ddr3_mmu`, `lib/soc/tst/vm3_mmutest.s`): the vm3 maps the pages 0 to 6 onto themselves and page 7 onto the I/O page, switches the 22-bit mapping on (SR3 bit 4) and the MMU (SR0), then slides kernel page 5 as a window
over the physical memory from 64 KB to 2 MB: 248 windows of 8 KB, writes a pattern (it differs per window) and verifies it. The console prints `M`, `W` (written), `V` (verified), `OK` or `ERR` and the PAR of the first bad window, then `@`.
**On the board: `MWVOK`**, 1,015,808 words, the write pass takes 0.79 s (779 ns per word) and the verify pass 0.99 s (971 ns per word); that is the speed of the vm3's four-instruction loop at 50 MHz more than of the memory (one word in eight misses
the cache, about 0.4 us each). The program was first run in the iverilog simulation of the vm3 SoC (`sim_vm3`, RAM window of 2 MB, one 64-word window): `MWVOK@`. Not done: a failing run (a deliberately wrong mapping) to see `ERR`.

## M4: the f11 (2026-12-19)

The f11 has the same structure as the vm3 (`f11_ddr3`: 2 MB RAM window, 32 KB cache preloaded with the test image, CPU held in reset until the calibration), but its SoC clock is **`ui_clk` itself, 100 MHz**
(`QA7_DDR3_DIV=8`, `QA7_DDR3_ACK_HOLD=1`; the MMCM of `qa7_ui_pll` only makes the two phases), the clock of `f11_mux`. A direct comparison with the block RAM at the same clock is therefore possible.

| PI, 600 digits | Ticks (20 ms) | Scaled to 100 MHz |
|----------------|---------------|-------------------|
| f11, DDR3 RAM, 100 MHz (`f11_ddr3`) | 114 | 114 |
| f11, block RAM, 115 MHz (`f11_mux_115`) | 98 | 113 |

**At the same clock the f11 with the DDR3 is as fast as with the block RAM** (within 1 %), as the vm3 was; the board test (`board_link_test.py`) passes.

**The MMU memory test** (`f11_ddr3_mmu`, the same program as for the vm3: the F-11 has the same 22-bit MMU registers): the **first version halted after 0.3 s** (`M`, then the ODT of the f11: `000002` and `@`). The simulation of the f11 SoC
passed (it has a block RAM and no wait states), and the same program with a few `putc` markers passed on the board, so the cause was timing, found with the console ODT of the f11: R4 showed the window (84 of 248), the stack the saved PC and PSW of the
trap (the PC of the instruction after an `inc r0`, N set). Reading the f11 wrapper (`f11_wb.v`, "Bus transaction timer"): **the f11 gives every bus cycle 64 of its clocks and then takes a bus timeout** (`qt_cnt` reaches 63, `qt_req`).
That is **640 ns at 100 MHz** and 1.28 us at 50 MHz. A dirty miss of the first bridge (about 414 ns) plus a refresh or calibration stall of the DDR3 and a few clocks of the adapter was sometimes over it; at 50 MHz the same program passed (`f11_ddr3_mmu_50`, 4 of 4).
The latency monitor measured the worst access of the first bridge as 59 clocks, right at the limit. With the write behind and the answer from the arriving line (57 clocks at the longest, 304 / 376 ns per miss) the f11 passes the MMU test at 100 MHz
(31 of 31 runs, about 250,000 misses each).

**The margin is small.** The longest access seen (57 clocks) plus the clocks of the CPU adapter and interconnect (a few) is close to the 64 clocks the f11 allows. A program that makes the refresh and a dirty miss coincide in an unlucky way could still get a bus error.
The robust choice for a bus-timer sensitive CPU is a slower SoC clock: `f11_ddr3_mmu_50` (50 MHz, 1.28 us) has twice the margin; other ways are fewer misses (a bigger cache), refreshes at chosen moments (`app_ref_req`) or a clock domain crossing at an
independent CPU clock that does not shorten the 64 clocks. Build: WNS +0.139 ns (+0.666 ns for the vm3), WHS +0.037 ns (+0.022 ns).

With the new bridge the vm3 was re-verified: `vm3_ddr3` all checks, 96 ticks for 600 digits (as before); `vm3_ddr3_mmu` `MWVOK` (write pass 0.78 s, verify pass 0.98 s). The xsim variants (plain, 512 lines, wide preload with the half-rate master) pass with identical counters, and the four new
mutants (no victim write, no merge into the arriving line, wrong victim address, a missing dirty flag) are caught (13, 37, 39 and 9 errors).

### The vm2

`vm2_ddr3` (the PI program) and `vm2_ddr3_mem` (a memory test). The vm2 has **no MMU**, a 16-bit address space, so at most 56 KB of RAM: the DDR3 gives it no capacity, this is about the integration and the bus behaviour.
**The SoC runs at 50 MHz** (`QA7_DDR3_DIV=16`, `ACK_HOLD=2`): the vm2 wrapper has a Q-bus timer too, which aborts a bus cycle when its counter (`qtim`, bits 0, 1, 4 and 5) reaches 51 clocks, **510 ns at 100 MHz**, below the longest
access of the bridge (570 ns); at 50 MHz it is 1.02 us. (This is read from `vm2_wb.v`; the vm2 was not run at 100 MHz.) Window 64 KB (`QA7_MEM_AW = 15`; the part above 56 KB is hidden by the I/O page), image 16 KB (1024 lines).

| PI, 600 digits | Ticks (20 ms) | Scaled to 50 MHz |
|----------------|---------------|------------------|
| vm2, DDR3 RAM, 50 MHz (`vm2_ddr3`) | 83 | 83 |
| vm2, block RAM, 95 MHz (`vm2_mux`) | 47 | 89 |

As for the others the DDR3 costs nothing on this program (within a few percent). `vm2_ddr3` passes the link test. **The memory test** (`lib/soc/tst/vm2_memtest.s`, target `vm2_ddr3_mem`) writes a pattern over 8 KB .. 56 KB (above the
image and the stack, 24,576 words) and verifies it: **`MWVOK` on the board, 4 runs of 4**; first simulated in the vm2 SoC (a 1 KB range). Build WNS +0.906 ns, WHS +0.019 ns.

### The am4

`am4_ddr3` and `am4_ddr3_mem`. The am4 (a replica of the LSI-11M, microcoded) has no MMU, and the **same 64 clock bus timer as the f11**; its best clock is 90 MHz (95 MHz does not close timing), so the SoC runs at **50 MHz** (timer 1.28 us).
Window 64 KB, image 16 KB. PI, 600 digits: **102 ticks** at 50 MHz with the DDR3, **62 ticks at 90 MHz with the block RAM (112 scaled to 50 MHz)**: no slower (the speed of these CPUs does not scale exactly with the clock). The link test passes, and
the memory test of the vm2 (`vm2_memtest.s`, it works on any CPU without an MMU: it starts through 0/2 and 024/026) prints **`MWVOK` on 4 runs of 4**, after a simulation in the am4 SoC. Build WNS +0.906 ns, WHS +0.015 ns.

### The lsi

`lsi_ddr3` and `lsi_ddr3_mem`. The lsi (the LSI-11 chip set, a PDP-11/03) has no MMU and a bus timer of 64 clocks as well (`qtim` reaching 63 in `lsi_wb.v`); its best clock is 85 MHz, so the SoC runs at **50 MHz** (timer 1.28 us), window 64 KB,
image 16 KB. PI, 600 digits: **194 ticks** at 50 MHz with the DDR3, 120 ticks at 85 MHz with the block RAM (204 scaled to 50 MHz): no slower. The link test passes and the memory test (`vm2_memtest.s`) prints **`MWVOK` on 4 runs of 4**, after a
simulation in the lsi SoC. Build WNS +0.758 ns, WHS +0.008 ns (the smallest hold slack of the DDR3 builds, still met).

### The vm1

`vm1_ddr3` and `vm1_ddr3_mem`. The vm1 has no MMU; its bus timer counts 56 to 63 clocks (`bus_timer` in `vm1_wb.v`), so the SoC runs at **50 MHz** (timer at least 1.12 us). It needs `QA7_CPU_REGS=1` (register 177716). The vm1 executes at
address 0 after the reset, so the memory test has its own start (`lib/soc/tst/vm1_memtest.s`: `jmp @#start` at 0, otherwise the program of the vm2). PI, 600 digits: **394 ticks** at 50 MHz with the DDR3, 167 ticks at 125 MHz with the block RAM
(418 scaled to 50 MHz): no slower. The link test passes, the memory test prints **`MWVOK` on 4 runs of 4** (simulated in the vm1 SoC first). Build WNS +0.906 ns, WHS +0.017 ns.

### The t11

`t11_ddr3` (the t11 test program) and `t11_ddr3_mem` (the memory test of the vm1: the T-11 starts at address 0 as well, `QA7_START=5`, and the test program of the vm1 starts there with `jmp @#start`). The t11 has **no bus timer**, so a slow access only waits for
READY, and no clock limit comes from the DDR3 latency; the SoC still runs at **50 MHz** (`ui_clk / 2`, the same clocking as the others). The case to watch was the **interrupt acknowledge cycle, which cannot be stalled**: its vector comes from the VIC
through `wbi_dat_i`, not from the memory, and the CPU then fetches PC and PSW from the RAM in ordinary cycles that may wait, so the DDR3 latency does not reach the unstallable cycle.
Result: the memory test prints **`MWVOK` on 4 runs of 4** (simulated in the t11 SoC first); the link test of the t11 program (`tools/board_link_test.py --program t11`: echo, warm and power reset, the interrupt test banner, the echo of all 256 values
through the console) passes **5 runs of 5**, each with two CPU restarts. (Run it with `--program t11`: the default expects the PI banner.) There is no PI program for the t11, so no speed comparison with block RAM was made.
Build WNS +0.906 ns, WHS +0.008 ns.

## The grant: stopping the bus timer (`MEM_GNT`)

The bus timers of the vm1, vm2, vm3, lsi, f11 and am4 (51 to 64 CPU clocks) count only while the CPU's request is granted (`wbm_stb_o & wbm_gnt_i`); the t11 has no timer. `wb_soc` has the parameter `MEM_GNT` (with `MEM_EXT = 1`): the grant is
withdrawn while a request to the external RAM is outstanding (`mem_cyc_o & mem_stb_o & ~mem_ack_i`), so the timer stands still for as long as the RAM needs, while the I/O page and the registers keep their timeout. It came with the SDRAM controller of the
Nano 20K; the QA7 takes it with `QA7_MEM_GNT=1` (off by default, so the targets above are as they were tested). **The limits of the sections above that come from the bus timers (vm2 at 50 MHz, the thin f11 margin at 100 MHz) are the limits without the grant.**

Targets with the grant: `f11_ddr3_gnt`, `vm1_ddr3_100`, `vm2_ddr3_100` (and `vm2_ddr3_100n`, the NetDelay_low strategy), the vm2 memory test `vm2_ddr3_100_mem` and its control `vm2_ddr3_100_mem_nogrant`. The vm1 and vm2 run at `ui_clk` (100 MHz) instead of 50;
the vm3, lsi, am4 and t11 stay at 50 MHz (their best clocks, 85, 85, 90 and 75 MHz, are not a ratio of `ui_clk` that the unsynchronised crossing allows).

| Target | Timing (WNS) | Link test | PI, 600 digits |
|--------|--------------|-----------|----------------|
| `vm2_ddr3_100` (100 MHz) | +0.019 ns (the default strategy closes it) | pass | **45 ticks** (83 at 50 MHz, 47 for the block RAM vm2 at 95 MHz) |
| `vm2_ddr3_100n` | +0.078 ns | pass | 45 ticks |
| `vm1_ddr3_100` | +0.690 ns | pass | **209 ticks** (394 at 50 MHz, 167 for the block RAM vm1 at 125 MHz) |
| `f11_ddr3_gnt` | +0.191 ns | pass | 114 ticks |

**The control.** The PI programs never miss in the cache (see below), so they do not need the grant. The vm2 memory test (48 KB through the 32 KB cache) does miss, and the longest access, 51 clocks = 510 ns, is exactly the vm2 timer
(51 clocks at 100 MHz). Results on the board, 100 MHz, the same sources, only `QA7_MEM_GNT` differs:

| Target | Result |
|--------|--------|
| `vm2_ddr3_100_mem` (`QA7_MEM_GNT=1`) | **`MWVOK`, 7 runs of 7**; 438 M hits, 34,017 misses, 17,061 write-backs, longest access 510 ns, 0 slow |
| `vm2_ddr3_100_mem_nogrant` (`QA7_MEM_GNT=0`) | **no output in 60 s, 7 runs of 7**; the panel shows 8,439 misses and then only hits (the CPU loops in the cache), so it stopped making progress after the first misses; the cause was not examined (a bus error on a slow access is the expected one: the longest access is 510 ns, the timer 510 ns) |

So at 100 MHz the vm2 needs the grant: without it the memory test fails (very probably by a bus error on a slow access), with it the same design passes. (WNS +0.019 ns with, +0.005 ns without; both met.)

**The cache is large for the 16-bit CPUs.** 32 KB (`QA7_DDR3_CACHE_AW=11`, 2048 lines) is half of the 64 KB address space of the vm1, vm2, lsi, am4 and t11, and the cache is preloaded from the image: the PI programs run entirely from it (0 misses on the panel, longest access 2 clocks), so
those targets hardly exercise the DDR3. The size suits the 2 MB window of the vm3 and the f11. A small cache (2 KB, `QA7_DDR3_CACHE_AW=7`, 128 lines) for the 16-bit CPUs would make the DDR3 really work for them, and a PI run would measure what the latency costs; not built.

## The counters on the panel

The counters of the bridge (`cnt_hit`, `cnt_miss`, `cnt_evict`, `cnt_slow`, `lat_max`) are readable while a CPU runs from the DDR3, over the panel channel of the link: `tools/cpu11_panel.py stats [--watch N]`, the WebUI line, the WebSocket
message; the protocol is the statistics record of [panel.md](panel.md). The counters run from the configuration of the FPGA (a CPU reset does not clear them), so take differences. `lat_max` is in clocks of `ui_clk` (10 ns) and is a maximum since the configuration.

Measured on the board (the bitstreams with the statistics record, 2026-12-19):

| Program | Per run | Longest access |
|---------|---------|----------------|
| `f11_ddr3`, the PI test program at 100 MHz | 9.74 M accesses/s, 0 misses, 0 write-backs (image, stack and data all stay in the 32 KB preloaded cache), 0 slow | 2 clocks = 20 ns |
| `f11_ddr3_mmu`, the MMU memory test (about 2 MB written and verified), 1.43 s | **261,154 misses, 129,908 write-backs**, 17.15 M hits (99.4 % hit rate), 0 slow | 51 clocks = 510 ns |
| `vm3_ddr3_mmu`, the same test at 50 MHz, 1.80 s | **261,217 misses, 129,908 write-backs**, 17.7 M hits, 0 slow | 50 clocks = 500 ns |

The numbers are what the test must produce: about 2 misses per 16-byte line (the write pass allocates the line, the verify pass reads it back after it was evicted) and one write-back per line of the 2 MB (129,908 lines); the two runs measured of each
target gave identical misses and write-backs. The longest access of a CPU run (510 ns, 51 clocks) is a little below the 57 clocks the host memory tester saw (the refresh and the back-to-back misses of that test), and below the 64-clock bus timer of the f11 at 100 MHz.

## Milestones

| | Content | State |
|---|---------|-------|
| M0 | MIG regenerated for Vivado 2023.2 from the QMTech configuration; the MIG example design simulated in xsim (calibration, `TEST PASSED`) | **done in simulation**; the QMTech example **on the board** is not done |
| M1 | the bridge and its simulation against the real MIG, DDR3 model | **done** (this document) |
| M2 | a board target without a CPU: MIG + bridge + a host master on the link (`wb_hostmem`, not the `wb_dbg` window), the 200 MHz MMCM, throughput and the memory test | **done on the board** |
| M3 | the vm3 with 2 MB through the bridge: `wb_soc` memory port, SoC clock `ui_clk` / 2, the reset held until the calibration, PI time against the block RAM, the MMU memory test | **done on the board** (a window up to 4 MB: not done; the cache counters on the panel: done, see "The counters on the panel") |
| M4 | the f11 (done on the board, with the bus timer caveat above), the vm2, the am4, the lsi, the vm1 and the t11 (done at 50 MHz) | **all seven CPUs done** |

## Open points

- **Clock crossing.** The bridge runs in `ui_clk` (100 MHz at 400 MHz DDR3). The best clocks of the CPUs are 85 to 115 MHz (see [board-qa7.md](board-qa7.md)); the vm3 uses `ui_clk` / 2 (M3), the vm2, f11 and vm1 could run at `ui_clk`;
  anything else needs an asynchronous crossing in the bridge: **done** as `wb_ddr3_cc` (section "The cache in the SoC clock").
- **The boot loader** (solved by the boot ROM, [bootrom.md](bootrom.md): `f11_ddr3_rom` loads the PI program into the empty DDR3 from an `.lda` tape; the text below is the problem as it was posed).
- **The boot loader, as it was posed.** The bootstrap loader of [bootloader.md](bootloader.md) modifies its own code, so it cannot be in a ROM; it works in the DDR3 window (the cache preload gives a RAM that is initialised at reset, the image can be the loader). A CPU that
  should start with its low 56 KB mapped to the DDR3 and nothing preloaded needs a loader in a ROM at high addresses that does not modify itself (the DEC absolute loader for `.lda` tapes fits), or a few words of RAM in the I/O page for a
  self-modifying one. Not designed yet.
- **DDR3 speed.** 400 MHz on a -1 speed grade device: the MIG 4.2 generated it without complaint, but check the limit in the data sheet; 333 MHz (period 3000 ps) gives `ui_clk` 83.3 MHz.
- **Cache policy.** Write-back as implemented; a write buffer or a larger cache can follow the first measurements.
- **I/O page.** The 4 MB of the 22-bit space include the I/O page at the top (8 KB); the bridge must not cover it (the interconnect decodes a power of two now).
- **Not simulated:** the preload of an image, long runs, refresh and temperature effects on the board.
