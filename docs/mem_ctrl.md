# Adapting `freecores/mem_ctrl` and giving it FuseSoC metadata

The notes began on 2026-12-19 as a hand-over (what was looked at, what was not verified). **Status (2026-12-19, later): the controller has a FuseSoC core, simulates in Icarus, the Wishbone wrapper
`lib/wb_sdram` (with an optional write-back cache) passes its testbench against the Micron SDRAM models (one 16-bit chip and a 32-bit chip), and the SDRAM in the package of the Tang Nano 20K passes the memory suite on the board, without and with the cache (a vm2 runs its memory test from it with the bus grant; the DE0 is not tried).** What was done and found is in section 6; sections 1 to 5 are the original plan and
are kept where they still apply (the items marked **(check)** that section 6 answers are marked **(answered in 6)**).

## 1. What it is, and what it is not for

`https://github.com/freecores/mem_ctrl` (OpenCores "WISHBONE Advanced Memory Controller", Rudolf Usselmann). One commit visible in a shallow clone, dated 2002-03-06. `doc/STATUS.txt` itself says
"There might be still many bugs ! Only little testing has been done !" and asks for outside verification; the last release listed there is 2001-11-29.

- **SDR memories only**: SDRAM, synchronous SRAM, asynchronous SRAM/ROM/flash (`MC_MEM_TYPE_SDRAM / SRAM / ACS / SCS` in `mc_defines.v`), eight chip selects, 8/16/32-bit data. **No DDR3**, no DDR2, no DDR: it cannot drive the QA7's DDR3.
  For the QA7 the Xilinx MIG plus `lib/wb_ddr3` (this repository, [ddr3.md](ddr3.md)) is the answer.
- **Where it could be useful here**: boards with a plain SDR SDRAM chip, i.e. the Terasic DE0 / DE1 / DE2-115 (SDRAM on the board) and possibly the Sipeed Nano 20K (SDRAM in the package) **(check the chips, sizes and bus widths in each board's manual)**.
  Those boards are the reason to adapt it. Their existing cpu11 SoCs (`xen/de0`...) use block RAM only.
- **Alternatives to weigh first** **(check)**: other open SDR SDRAM controllers (for example the ones shipped with LiteX, ZipCPU's `wbsdram`/`sdramdev`, or a vendor IP such as Altera's SDRAM controller for the Cyclone III) are small, actively
  maintained, and already Wishbone or Avalon. `mem_ctrl` is general (many memory types, bus-error/suspend/power-on-configuration logic), which makes it big and slow to bring up for what a PDP-11 SoC needs, one 16-bit SDRAM.
  Decide this before investing: the FuseSoC work below is small, the verification is not.
- **Licence**: the file headers carry a permissive BSD-like notice ("may be used and distributed without restriction provided that this copyright statement is not removed ... any derivative work contains the original copyright notice and
  the associated disclaimer"). Keep the headers; set `license:` in the core to something honest (the closest SPDX id is probably `BSD-3-Clause`-like, but it is not one of them; say "see file headers" in the description or use a `LicenseRef-` string) **(check)**.

## 2. What is in the repository

```
doc/             README.txt, STATUS.txt, mc_doc.pdf (the specification: read it before touching anything)
rtl/verilog/     14 files, about 5800 lines:
                 mc_top.v (top), mc_wb_if.v (Wishbone slave), mc_rf.v / mc_cs_rf.v (configuration registers, per chip select),
                 mc_adr_sel.v, mc_dp.v (datapath), mc_rd_fifo.v, mc_refresh.v, mc_obct.v / mc_obct_top.v (open bank tracker),
                 mc_timing.v, mc_mem_if.v (the pins), mc_incn_r.v, mc_defines.v (all macros)
bench/verilog/   test_bench_top.v, tests.v, test_lib.v, wb_mast_model.v, wb_model_defines.v, sync_cs_dev.v,
                 sdram_models/<size>/ (Micron-style models: 2Mx32, 4Mx16, 8Mx16, 16Mx16 ...), sram_models/, 160b3ver/ (flash model)
sim/rtl_sim/bin/Makefile   the only simulation flow: Cadence NC-Verilog (NCVLOG/NCELAB/NCSIM) and a plain `verilog` (`simxl`) target
syn/bin          synthesis scripts (not looked at)
```

Top level `mc_top` (ports as of the file): `clk_i, rst_i`; Wishbone slave `wb_data_i/o[31:0], wb_addr_i[31:0], wb_sel_i[3:0], wb_we_i, wb_cyc_i, wb_stb_i, wb_ack_o, wb_err_o`;
`susp_req_i, resume_req_i, suspended_o, poc_o[31:0]`; the memory side `mc_clk_i`, `mc_addr_pad_o[23:0]`, `mc_data_pad_i/o[31:0]`, `mc_dp_pad_*[3:0]`, `mc_doe_pad_doe_o`, `mc_dqm_pad_o[3:0]`,
`mc_ras/cas/we/oe/cke_pad_o_`, `mc_cs_pad_o_[7:0]`, `mc_adsc/adv/zz/...`, `mc_br_pad_i / mc_bg_pad_o` (bus request/grant), `mc_ack_pad_i`, `mc_sts_pad_i`, `mc_rp_pad_o_`, `mc_vpen_pad_o`.
All memory pins are split into input / output / output-enable (no tristate inside), which suits FPGA wrappers. The Wishbone side is **32 bits wide, a classic cycle, `wb_err_o`**; the cpu11 SoC bus is 16 bits wide
(`wbm_*` of the CPU adapters, see [architecture.md](architecture.md)), so a width adapter (two 16-bit accesses per 32-bit one, byte selects) is needed, unless the controller is run in 16-bit mode **(check what the register `BW` field does on the Wishbone side)**.
The behaviour is configured at run time through the **register file in the controller's own address space** (timing, bank sizes, memory type per chip select, refresh): `mc_rf.v` / `mc_cs_rf.v`, reset values chosen by the
**power-on-configuration word `poc_o` / `MC_POC`** (see `mc_defines.v`, `MC_DEF_SEL`). So the SoC needs either an initialisation sequence (a small state machine writing the registers after reset, before releasing the CPU) or
the defaults tuned to the board's chip.

## 3. Plan, in order

1. **Fork** into a repository of your own (the notes assume `yshestakov/mem_ctrl`, branch `fusesoc`), keep upstream history, and add the FuseSoC files and fixes as separate commits so the diff to upstream stays readable.
   Layout choice: the repository root becomes the core root (`mem_ctrl.core` at the top, next to `rtl/`, `bench/`, `doc/`); FuseSoC wants the core file at the root of the directory it describes.
2. **Make it simulate with Icarus first**, before any FuseSoC. The shipped flow is Cadence only, and the code is 2001 style Verilog **(check)** for: implicit nets, `defparam`, `$display` formats, `inout`-less buses,
   tasks in the models, `timescale` in each file, delays in assignments. Try `iverilog -g2005` (also `-g2001`) on the files of the Makefile list (`_TARGETS_`, `_TB_`) with `-I rtl/verilog -I bench/verilog`, and note every error.
   The memory models (`sdram_models/*`) are the likely trouble spot; the testbench top is `test` (`_TOP_=test`, while the file is `test_bench_top.v`: check the module name). Expect to fix: missing/duplicated declarations, `$time` formats,
   non-ANSI ports used before declaration, assumptions on event ordering in the models. Keep each fix minimal and listed in the commit message. Do not "modernise" the RTL.
3. **Get the baseline** of the testbench (`tests.v`; the Makefile's NC flow lists the expected log) and write down which tests pass in Icarus. `STATUS.txt` says the core is little tested, so some failures may be the core's, not the tool's:
   separate the two by running the same test under another simulator if one is available (Verilator is a poor fit for the models; ModelSim/Questa or xsim, which is installed here with Vivado, are good second opinions).
4. **FuseSoC metadata** (CAPI=2). Names follow the conventions of this project ([fusesoc.md in cpu11](https://github.com/yshestakov/cpu11) `docs/fusesoc.md`): VLNV `yshestakov:ip:mem_ctrl:0.1.0` (or `opencores:...` if it is going to be offered upstream) **(decide)**.
   Sketch (not tested):

   ```yaml
   CAPI=2:
   name: yshestakov:ip:mem_ctrl:0.1.0
   description: OpenCores WISHBONE advanced memory controller (SDRAM, SRAM, flash), FuseSoC wrapper
   filesets:
     rtl:
       files:
         - rtl/verilog/mc_defines.v: {is_include_file: true}
         - rtl/verilog/mc_top.v
         - rtl/verilog/mc_wb_if.v
         - rtl/verilog/mc_cs_rf.v
         - rtl/verilog/mc_rf.v
         - rtl/verilog/mc_adr_sel.v
         - rtl/verilog/mc_dp.v
         - rtl/verilog/mc_rd_fifo.v
         - rtl/verilog/mc_refresh.v
         - rtl/verilog/mc_obct.v
         - rtl/verilog/mc_obct_top.v
         - rtl/verilog/mc_timing.v
         - rtl/verilog/mc_mem_if.v
         - rtl/verilog/mc_incn_r.v
       file_type: verilogSource
     tb:
       files:
         - bench/verilog/wb_model_defines.v: {is_include_file: true}
         - bench/verilog/test_bench_top.v
         - bench/verilog/sync_cs_dev.v
         - bench/verilog/wb_mast_model.v
         - bench/verilog/sdram_models/2Mx32/mt48lc2m32b2.v     # the model that matches the testbench: take the list from sim/rtl_sim/bin/Makefile
       file_type: verilogSource
   targets:
     default: {filesets: [rtl]}
     sim: {default_tool: icarus, filesets: [rtl, tb], toplevel: test, tools: {icarus: {iverilog_options: [-g2005]}}}
     lint: {default_tool: verilator, filesets: [rtl], toplevel: mc_top, tools: {verilator: {mode: lint-only}}}
   ```

   Points to settle: `include_path` for `mc_defines.v` (it is included by name from each file, so list it with `is_include_file: true` and its directory as `include_path`); the configuration macros of `mc_defines.v`
   (`MC_HAVE_CS1..7`, `MC_DEF_SEL`, ...) as `paramtype: vlogdefine` parameters, as the CPU cores do with `config.v`; **file order** is taken from the Makefile (keep it, as AGENTS.md of cpu11 says for ModelSim).
   Separate filesets: `rtl` (no models, no testbench), `tb`. `fusesoc --cores-root . core show` and `run --target=sim --setup` must work; compare the generated Icarus command file with the Makefile's file list.
5. **A wrapper for cpu11** (`lib/wb_sdram` in cpu11-boards, own core, not in the fork): the 16-bit `mem_*` master port of `wb_soc` (`MEM_EXT=1`, the same one the DDR3 bridge uses, see [ddr3.md](ddr3.md))
   to the 32-bit slave of `mc_top` (data width, `wb_sel`, address bits, `wb_ack_o` / `wb_err_o`), the register-initialisation state machine, the board-side pads (I/O buffers for `mc_data_pad`, the SDRAM clock output; the DE0's SDRAM clock needs
   a PLL output with a phase shift, see the board manual **(check)**), and `ext_ready` held low until the controller has run its power-up sequence and the SDRAM mode register is loaded (as the DDR3 builds hold the CPU until `init_calib_complete`).
   First test it against the SDRAM model with the testbench of cpu11 (`wb_hostmem`-style host, or `wb_soc_tb` with `MEM_EXT`), then on a board.
6. **Targets in the board cores** (`boards/de0`, ...): one `<cpu>_sdram` target per CPU, mirroring the `*_ddr3` targets of `boards/qa7/qa7.core`. The latency of the controller matters in the same way: the bus timers of the CPUs
   (f11 and am4 and lsi: 64 clocks, vm2: 51, vm1: 56..63; **the t11 has none**) must be longer than the worst access including a refresh that arrives in the middle of it. Measure it with the latency monitor idea of `lib/wb_ddr3` (maximum clocks per access, count of accesses above a threshold).

## 4. Risks, honestly

- The core is old and lightly verified by its own author's account. Expect to find bugs, and budget for debugging the controller, not only wiring it. If the first week shows more than a handful of failures in its own testbench,
  fall back to a smaller SDR SDRAM controller **(check the alternatives above)**.
- 32-bit Wishbone, run-time configuration registers, eight chip selects and bus-request/grant are more than needed; the width adapter and the register initialisation are new logic with their own bugs.
- SDRAM timing on the board (clock phase, input capture) is the usual place for a design that simulates and does not work: the board bring-up of the DDR3 took the whole of M2. Plan the same for the SDRAM: a standalone test design with a
  host-driven memory tester (as `boards/qa7/ddr3` with `wb_hostmem` and `tools/ddr3_test.py`; `wb_hostmem` is a Wishbone master, but its `I` reply carries the bridge counters of `wb_ddr3`, so it needs a small change **(check)**) before any CPU runs from it.
- Quartus (DE0) was never run on this project's DE0 target ([de0-notes.md](de0-notes.md)); an SDRAM controller on a board that has not yet compiled once is a second unknown. Bring the DE0 up on block RAM first.

## 5. Suggested first hour on the other machine

```sh
git clone https://github.com/freecores/mem_ctrl.git && cd mem_ctrl
sed -n 30,60p sim/rtl_sim/bin/Makefile              # the file lists of the design and of the testbench
iverilog -g2005 -I rtl/verilog -I bench/verilog -o /tmp/mc.vvp <the _TARGETS_ and _TB_ of the Makefile> 2>&1 | head -50
evince doc/mc_doc.pdf                               # the specification
```

## 6. What was done (2026-12-19) and what was found

**Where things are.** The controller is the user's fork `yshestakov/mem_ctrl` (local clone `~/work/mem_ctrl`), branch `fusesoc` (not pushed): the only change to the repository is the file `mem_ctrl.core` at its root
(`yshestakov:ip:mem_ctrl:0.1.0`; the RTL is unchanged). The wrapper is `lib/wb_sdram` of this repository (`yshestakov:wb:wb_sdram`), the library entry `mem_ctrl` is in `fusesoc.conf` (location `deps/mem_ctrl`,
`deps/` is not tracked: clone the fork there, or link the working copy).

| What | Result |
|------|--------|
| `fusesoc --cores-root ~/work/mem_ctrl run --target=sim yshestakov:ip:mem_ctrl` | sets up with the file order of the author's Makefile; compiles with `iverilog -g2005` **without a single change to the RTL**. The testbench instantiates `mt48lc16m16a2`, which the Makefile does not list: the core lists it (`bench/verilog/sdram_models/16Mx16`) |
| the author's testbench in Icarus | runs; **the first SDRAM test (`sdram_rd1`, size, delay and mode, 10 modes) finishes with 0 errors** after about 7 minutes of simulation. The short regression is hours long in Icarus (not run to the end); the first test of the short regression, the flash boot test (`boot`), fails in the Icarus runs (the flash model has its image files in the working directory, the core copies them; the cause was not studied): not an SDRAM test, and the SDRAM tests do not depend on it (they were run with the flash left out) |
| `target=lint` | elaborates `mc_top` alone with Icarus (no Verilator on this machine) |
| `lib/wb_sdram` testbench (`fusesoc --config fusesoc.conf run --target=sim yshestakov:wb:wb_sdram`) | **PASS** for both widths: ready after 424 SoC clocks (the initialisation is mostly the controller's own power-on delay and the mode register load), the image (32 words) is read back, 400 random 16-bit accesses (word writes, byte writes of both bytes, reads) over the whole 4 MB window match a model, 20000 SoC clocks of pause (several refresh intervals) and the image again, no acknowledge before `ready_o`. Latency per access (SoC clocks): mean 9.7, **maximum 44**, 13 of 864 over 30 |

**Facts about the controller that the wrapper depends on** (from `doc/mc_doc.pdf` and the sources):
- **The memory clock is the Wishbone clock divided by two, phase-aligned** (mc_doc 2.9, Appendix E): the SoC cannot run on the same clock as the memory. `wb_sdram` has `wb_clk_i` (2x) and `soc_clk_i` (= the memory clock = the clock of the SoC, `mc_clk_i`).
  On a board that means a PLL with a 2x output, the 1x output aligned to it, and a third, phase shifted 1x clock for the pin of the SDRAM chip. The wrapper holds the acknowledge until the SoC has dropped its request (the two clocks are related, as in `wb_ddr3`).
- **The registers** live at `0x6000_0000` (`wb_addr[31:29] = 011`); memory is `wb_addr[31:29] = 0`. The wrapper writes `BA_MASK` (0xF0), `CSC0`, `TMS0` (this also loads the SDRAM mode register) and `CSR` (the refresh) after the reset, then copies the image.
  `CSC0` = keep row open (KRO, bit 10), 64 Mbit (MS 0), `BW` = the width of **one device** (1 for a 16-bit chip, 2 for a 32-bit device; the total bus is always 32 bits), EN. `TMS0` fields are `delay / memory clock period - 2`; burst length 8 and CL 2 as in the author's tests.
  `CSR`: the refresh prescaler is the number of Wishbone clocks in 488 ns minus 1, `REF_INT` 4 is 15.6 us.
- **One 16-bit chip (the DE0)** is the `WIDE = 0` mode: a 16-bit word of the SoC is a whole 32-bit word of the controller (address = word number x 4, the upper 16 bits unused, data pins 31:16 left open), which wastes half of the bus and nothing of the 8 MB of the chip.
  The controller's own organisation table (2 chips of 16 bits = 32 bits) is for two chips; one chip works because the controller cannot tell.
- **A 32-bit memory (the Nano 20K)** is `WIDE = 1`: two words of the SoC share one 32-bit word (address bit 1 selects the half, the byte selects follow). The embedded SDRAM of the GW2AR-18 is 32 bits wide, 2 bank bits, 11 row bits, 8 column bits (2M x 32 = 8 MB), see below.
- The power-on configuration word is read from the data bus during the reset; the wrapper supplies a constant (`0x8`), the registers are programmed anyway.
- **Latency** (in the testbench, with the clocks of the master included): 9.7 SoC clocks on average, the worst access 44 SoC clocks (which accesses these are was not analysed: a row change or an access that meets a refresh are the candidates). The bus timers of the CPUs are 51 (vm2), 56 to 63 (vm1) and 64 (f11, lsi, am4) clocks, so the margin is small and **the latency has to be measured in the SoC** (`lat_max`, `cnt_slow` of the wrapper)
  before a CPU runs from it; the t11 has no bus timer. A smaller burst length (BL 1) and the keep-row-open setting are the things to try if 44 is too close.

**The boards** (to be done):
- **DE0:** one SDRAM chip, 8 MB, 16 bits, 4 banks, the pins are `de0_dram_*` in `deps/cpu11/xen/de0/syn/de0.qsf` (addr[12:0], ba[1:0], dq[15:0], ldqm, udqm, cs_n, ras_n, cas_n, we_n, cke, clk). The chip clock needs a phase shifted PLL output (the altpll has the outputs).
- **Tang Nano 20K:** the SDRAM is in the package of the GW2AR-18 and is reached through ports named `O_sdram_clk`, `O_sdram_cke`, `O_sdram_cs_n`, `O_sdram_ras_n`, `O_sdram_cas_n`, `O_sdram_wen_n`, `O_sdram_dqm[3:0]`, `O_sdram_addr[10:0]`, `O_sdram_ba[1:0]`, `IO_sdram_dq[31:0]`
  that must be kept at the top level with these names and need **no pin constraints** (IPUG279 3.2 and 6.2). The reference design `/opt/gowin/IDE/doc/ENG/SDRC_2AR18K.rar` (an evaluation board, GW2AR-18 LQFP144) uses a PLL whose `CLKOUT` (165.6 MHz from 50 MHz) is the controller clock and `CLKOUTP`,
  shifted by 45 degrees (`PSDA_SEL = "0001"`), the clock of the chip, both at the same frequency. The Gowin controller of that design is encrypted; ours replaces it.
  It is not yet known whether the tool places the `O_sdram_*` ports without the vendor IP, and whether `IO_sdram_dq` needs the vendor's I/O primitives: try with a small design first.

**First board result: the embedded SDRAM of the Tang Nano 20K works (2026-12-19).** Target `sdram_test_54` of `boards/nano20k` (`rtl/nano20k_sdram_test.v`, `rtl/nano20k_sdram_pll.v`): one rPLL gives `clk_wb` = 54 MHz and, from the same divider chain,
`clk_mc` = 27 MHz (aligned, the controller's rule) which is also the clock of the chip, **unshifted**; `wb_sdram` with `WIDE = 1`, `wb_hostmem` (id `SD`) and the link on the USB UART. The Gowin tool takes the ports `O_sdram_*` and `IO_sdram_dq` without any constraint (they are not
placed on package pins: the I/O bank report counts only the 10 ordinary pins) and the controller works with the chip on the first try. 3341 LUT, Fmax of `clk_wb` 78.8 MHz against 54 MHz. On the board (`tools/ddr3_test.py --id SD --clock 54 --mem-bytes 0x400000`):
`info` shows ready, a write of 4 words reads back, **`suite` ALL OK**: 21 spot checks (8 words at every address bit, up to the top of the 4 MB window), a sequential test of 1M words (2 MB) and at the top of the window, a stride-8 test (one access per 16-byte line) and a stride-4096 test (8 KB), all with 0 errors.
Rates measured by the self test (the window of the SoC is 16 bit, one word per access, no cache): write **182 ns per word (11.0 MB/s)**, read **404 ns per word (4.9 MB/s)**; the longest access of the whole suite was **91 clocks of `clk_wb`** (1.7 us), 61504 accesses took more than 80 clocks.
So a CPU on this memory, without a cache, sees about 10 clocks of `clk_wb` per write and 22 per read, and an occasional 91: for the bus timers of the CPUs (51 to 64 clocks, counted in the clock of the CPU, which here is `clk_wb`) the worst case is too close or over; this is what the cache is for (the next step).

**The write-back cache of `wb_sdram` (2026-12-19, simulated and on the Nano 20K, see after the table).** Parameters `CACHE_AW` (log2 of the lines, 0 = none) and `BL` (burst length of the SDRAM mode register = words of the controller per line: 2, 4 or 8).
Direct mapped, write-back, write-allocate; a line is one burst of the controller (`BL` words of the controller: `2 * BL` bytes with one 16-bit chip, `4 * BL` bytes with a 32-bit memory). Three things were learned from the controller on the way:
- **Reads are a burst only if `cyc` is held**: the controller treats the beats of a Wishbone cycle (`cyc` high, `stb` per beat) as a burst and serves the words after the first from its read FIFO; with `cyc` dropped between the words every word paid the full latency (about 18 clocks per word). The line fill holds `cyc`: sequential reads dropped from 20 to 6..9 clocks per word.
- **Writes are single cycles** (from reading `mc_wb_if.v`: a write beat after an acknowledge within the same cycle, `cyc` held, is taken for a read-modify-write, `rmw_en`; **not tried in simulation**: the one experiment with `cyc` held for the write-back was run without its image file and proves nothing), so the write-back is `BL` single writes (about 9 clocks each).
- **An aborted request must not be answered later**: a CPU whose bus timer expires drops `cyc`/`stb` without an acknowledge and then runs its trap handler, which makes a new request; a fill that finishes for the old request must not acknowledge the new one with the old data (found with a testbench that dropped a request). `abort_r` makes the cache discard the answer, and a dropped write is not done.
To keep the first answer fast, as `wb_ddr3` does: a dirty victim is copied into a buffer first, the new line is read **and the request is answered when its word arrives** (a write is merged into that word), the buffer is written back in the background while the SoC goes on with hits; the next miss waits until the buffer is in the SDRAM.
Testbench (Icarus, `lib/wb_sdram/tb`): seven units, 0 errors: no cache (both widths, the master in either clock), and the cache with a 16-bit chip BL 8 / 16 lines, a 32-bit memory BL 4 / 16 lines and BL 8 / 32 lines (random accesses over the 4 MB window, aborted reads and writes, the write-behind). Clocks of the master per word:

| | sequential reads (2048) | hit loop (64 words) | sequential writes (2048) |
|---|---|---|---|
| no cache | 20 | 20 | 9 |
| cache, 16-bit chip, BL 8 | 9 | 4 | 14 |
| cache, 32-bit memory, BL 4 | 7 | 4 | 8 |
| cache, 32-bit memory, BL 8 | 6 | 4 | 7 |

Isolated misses, clocks of `wb_clk` from the request to the answer: first word of the line 23 to 27; last word 32 (32-bit, BL 4) to 48 (16-bit chip, BL 8) with a clean victim, 42 (32-bit, BL 4), 46 (32-bit, BL 8), 54 (16-bit, BL 8) with a dirty victim. The bus timers of the CPUs are 51 (vm2), 56 to 63 (vm1), 64 (f11, lsi, am4):
**BL 4 with a 32-bit memory is within the vm2's timer; a 16-bit chip needs BL 4 as well (8-byte lines) to stay under it.** A miss behind a running write-back waits for it (up to `BL * 9` clocks more), a case the random test shows (maximum 216 clocks) and the CPU load has to be checked for.
The target `sdram_test_cache_54` of `boards/nano20k` has the cache (512 lines of 16 bytes = 8 KB, 3898 LUT, 10 % of the BSRAM, Fmax 78.7 MHz against 54); the hits, misses and write-backs are in the `info` of `tools/ddr3_test.py`.

**The cache on the board (Tang Nano 20K, `sdram_test_cache_54`, 2026-12-19): the suite passes, ALL OK** (21 spot checks over the window, 1M words sequential, stride 8 and 4096, the top of the window; 0 errors). Rates of the self test (one 16-bit word per access, `clk_wb` 54 MHz):

| pattern | no cache: write / read | cache 8 KB, lines of 16 bytes: write / read |
|---|---|---|
| sequential 1M words | 182 / 404 ns per word | 205 / **166** ns per word (12.1 MB/s read) |
| stride 8 words (a line per word: a miss every time) | 183 / 405 | 1640 / 606 |
| stride 4096 words (8 KB: every access a conflict) | 321 / 521 | 1642 / 757 |

Sequential reads, what a CPU fetching code does, are 2.4 times faster; the hit loop of the simulation (3 to 4 clocks) is not in the table. The cost is the patterns without any locality: a write that misses allocates a line (fill, and later the write-back of the victim), 1.6 us per word
instead of 0.18 us, and sequential writes are 12 % slower. The counters of the run: 3.67 M hits, 1.18 M misses, 0.59 M write-backs; the longest access was 154 clocks (the queue of a miss behind a write-back), 389401 accesses took more than 62 clocks (of about 4.8 M).
A CPU program has locality, but how a real load fares against the bus timers (51 to 64 clocks) is only known by running a CPU from it.

**A PDP-11 CPU running from the SDRAM (Tang Nano 20K, 2026-12-19).** `nano20k_top.v` with the macro `NANO20K_SDRAM`: `wb_soc` with `MEM_EXT = 1`, `wb_sdram` (cache 8 KB, lines of 16 bytes) as the RAM, `ext_ready` held low until the SDRAM is initialised and the program image (`IMG_WORDS` words of `test.mem`) has been copied into it, panel LED8 to LED11
(an access of more than 40 clocks, the longest access over 50 and over 63 clocks of the SoC, SDRAM ready). Generated targets `<cpu>_sdram_27` (`gen_targets.py`): the controller at 54 MHz, the memory clock and the SoC at 27 MHz (`NANO20K_SOC_HALF`), link divisor 29.
- **vm2, the SoC on the clock of the controller (49.5 MHz), no grant: the console is silent** (the panel shows an access of over 50 clocks; the bus timer of the vm2 is 51 clocks and a miss behind a write-back takes more).
- **vm2, the SoC on the memory clock (27 MHz), no grant:** the PI program passes the link test 9/9, the memory test (`lib/soc/tst/vm2_memtest.s`) prints `M` and stops (a bus timeout in the write pass, the longest access over 50 clocks again).
- **The grant of the CPUs (`wbm_gnt_i`) is the right fix** (the author of `cpu11` pointed to it): vm1, vm2, vm3, lsi, f11 and am4 count their bus timer only while `wbm_stb_o & wbm_gnt_i` (the interrupt vector cycle is not gated); the t11 has no bus timer. The adapters of this repository tied it to 1; they now have a port `bus_gnt_i`
  and `wb_soc` has a parameter `MEM_GNT` (with `MEM_EXT = 1`): the grant is low while a request to the external RAM is outstanding (`mem_cyc_o & mem_stb_o & ~mem_ack_i`), so the timer of the CPU stands still while the SDRAM is busy, whatever the latency (the I/O page and the registers keep their bus timeout). **With it the vm2 memory test passes from the SDRAM, 4 runs of 4 (`MWVOK`).**
  A CPU can then run at any clock, the SoC no longer has to be slower than the controller for the sake of its bus timer.
- **Not tested on the board:** the other nine targets (`vm2_sdram_27` PI again with the grant, `vm3`, `f11`, `vm1`, `lsi`, `am4`, `t11` PI programs and the `vm3` and `f11` MMU memory tests over a 2 MB window) were built with the grant (all meet timing, Fmax of the 54 MHz clock 63 to 86 MHz) but not loaded.
`tools/board_console_check.py` resets the CPU over the link and checks the console text (`--expect MWVOK`).

**The embedded PSRAM of the Tang Nano 9K** has its own controller, `lib/wb_psram`, written from the datasheet (the Gowin IP is unusable here): see [psram.md](psram.md).

**The Gowin SDRAM controller IP with the cache (`wb_sdram_gw`, 2026-12-19).** The OpenCores controller was put aside for the Nano 20K: Gowin's own IP (`SDRAM_controller_top_SIP`, IPUG279, `ipcore/SDRC_EMB`) takes a start address
and a burst length and moves whole bursts (write: one word per clock from the clock of the command; read: the words come 12 clocks after the command), with no 2:1 clock rule. The IP is encrypted (IEEE 1735) and licensed, so it stays
in the Gowin installation: the core `yshestakov:ip:gowin_sdrc` holds only `rtl/sdrc_defines.v` (the two macros the generator writes: `MODULE_NAME`, `GW2AR18`) and the marker `rtl/sdrc_emb.gowinip`, which `boards/nano20k/gw_project.py`
expands to the files of `$GOWIN_IDE/ipcore/SDRC_EMB/data/GENERAL` (default `/opt/gowin/IDE`) in the order of the generator, with that directory on the include path. With the flag `sdrc_model` the core is `tb/sdrc_model.v`, a
behavioural model of the user interface with the same module name, written from a gate level simulation of the netlist of Gowin's reference design (`SDRC_2AR18K.rar`) against a Micron 2M x 32 model. The embedded SDRAM ports `O_sdram_*`
and `IO_sdram_dq` need no pin constraints. Interface in short: a command is a one clock low pulse of `I_sdrc_wr_n` / `I_sdrc_rd_n` while `O_sdrc_busy_n` is high, `I_sdrc_addr` = {bank 2, row 11, column 8} (a 32-bit word), `I_sdrc_data_len` = words - 1;
`O_sdrc_wrd_ack` pulses 3 clocks after the command and `O_sdrc_busy_n` falls in clock 4 (the next command only after it is high again); a write is busy until clock 16 + len, a read delivers `O_sdrc_rd_valid` words in the clocks 13 .. 13 + len.
`lib/wb_sdram_gw` (core `yshestakov:wb:wb_sdram_gw`) is the cache of `wb_sdram` (direct mapped, write-back, write-allocate, a line is one burst, victim buffer written in the background, early answer when the word arrives) over this interface;
same ports and statistics as `wb_sdram`, parameters `ADDR_W`, `CACHE_AW`, `BL`, `ACK_HOLD`. Its testbench (`fusesoc run --target=sim yshestakov:wb:wb_sdram_gw`) passes with the model and, with `-DGW_REAL`, with the gate level netlist of the reference
design and the Micron model; it includes back-to-back requests (no gap between the acknowledge and the next request), which found a bug: the acknowledge must not outlive the request (`ACK_HOLD` clocks, 1 for a SoC on the controller clock,
2 for a SoC on half of it); `wb_sdram` (OpenCores) has the same hold-until-released acknowledge and was not changed.
**The phase of the chip clock decides.** The IP gets `I_sdram_clk` separately; the reference design shifts it by about 45 degrees at 165 MHz. On the Nano 20K at 54 MHz the host suite (`tools/ddr3_test.py --id SD`) was run with the rPLL output CLKOUTP at
every second step of `PSDA_SEL` (22.5 degrees): the spot checks pass from 247.5 to 337.5 degrees and fail at 0, 22.5, 45 .. 225 degrees (at 0 degrees the read data of the byte lanes come from different beats, at 180 degrees the whole burst is one word late).
The targets at 54 MHz use 292.5 degrees (`NANO20K_PLL_PSDA "1101"`, the middle of the window, about 3.5 ns ahead of the controller clock). At 108 MHz (`gwsdram_test_cache_108`, all 16 steps, spot checks) the window is 180 to 337.5 degrees
(pass) against 0 to 157.5 (fail): the same time shift is another angle, the targets use 270 degrees (`"1100"`).
**On the board** (`gwsdram_test_cache_54`: host suite, cache 8 KB of 16-byte lines, 54 MHz): ALL OK (21 spot checks, 1M words sequential at the bottom and the top, stride 8 and 4096; the longest access 61 clocks).
The vm2 memory test from the SDRAM: `vm2_gwsdram_mem_27` (controller 54 MHz, SoC 27 MHz) and `vm2_gwsdram_mem_54` (the SoC on the controller clock, 54 MHz): `MWVOK` in 4 of 4 runs (`board_console_check.py`); the panel shows
`memory SDRAM 8 MB, window 64 KB, clock 54 MHz` and `cache 8 KB, 512 lines of 16 bytes, BL 4`. `vm2_gwsdram_mem_108` (the controller at 108 MHz, the SoC at 54 MHz, phase 270 degrees): `MWVOK` 4 of 4, panel `clock 108 MHz`, 0 slow accesses, the longest 44 clocks = 407 ns. The host suite was not run at 108 MHz (spot checks only).

**All CPUs on the Gowin controller (Tang Nano 20K, 2026-12-19).** Cache 8 KB (512 lines of 16 bytes, BL 4), the bus grant on; the controller clock is the clock the build is constrained to (Fmax is the one of that clock),
the SoC runs at half of it except `vm2_gwsdram_54`. Board tests: `board_test.sh link` (`board_link_test.py --chunk 32`: echo, warm and power reset, PI digits; the t11 with `--program t11`) for the PI targets,
`board_console_check.py --expect MWVOK --runs 4` for the memory tests (`panel stats` after it).

| Target | CPU | Controller / SoC (MHz) | Fmax (MHz) | LUT | Test | Result |
|---|---|---|---|---|---|---|
| `vm2_gwsdram_27` | vm2 | 54 / 27 | 127.9 | 4081 | link, PI | all checks passed |
| `vm2_gwsdram_54` | vm2 | 54 / 54 | 56.6 | 4077 | link, PI | all checks passed |
| `vm2_gwsdram_mem_27` | vm2 | 54 / 27 | - | - | memory test | MWVOK 4/4 |
| `vm2_gwsdram_mem_54` | vm2 | 54 / 54 | 56.7 | - | memory test | MWVOK 4/4 |
| `vm2_gwsdram_mem_108` | vm2 | 108 / 54 | 116.6 | - | memory test | MWVOK 4/4, 0 slow, longest 44 clocks |
| `vm2_gwsdram_108` | vm2 | 108 / 54 | 118.6 | 4043 | link, PI | all checks passed |
| `vm3_gwsdram_108` | vm3 | 108 / 54 | 108.4 | 5601 | link, PI | all checks passed |
| `f11_gwsdram_108` | f11 | 108 / 54 | 114.6 | 5270 | link, PI | all checks passed |
| `vm1_gwsdram_108` | vm1 | 108 / 54 | 119.8 | 3799 | link, PI | all checks passed |
| `lsi_gwsdram_108` | lsi | 108 / 54 | 114.1 | 3711 | link, PI | all checks passed |
| `am4_gwsdram_108` | am4 | 108 / 54 | 132.4 | 2957 | link, PI | all checks passed |
| `t11_gwsdram_108` | t11 | 108 / 54 | 110.4 | 3609 | link, t11 program | all checks passed |
| `vm3_gwsdram_mmu_108` | vm3 | 108 / 54 | 112.7 | 5657 | 22-bit MMU memory test, 2 MB window | MWVOK 4/4, hit rate 98.8 %, 0 slow, longest 59 clocks |
| `f11_gwsdram_mmu_108` | f11 | 108 / 54 | 118.3 | 5521 | 22-bit MMU memory test, 2 MB window | MWVOK 4/4, hit rate 98.5 %, 0 slow, longest 43 clocks |

The vm3 build is the tightest (Fmax 108.4 against 108 MHz). Not run: the host suite at 108 MHz (spot checks only), a longer soak, the phase window of the chip clock on another board or temperature.

**The DE0 with `sdram_controller` (2026-12-20, simulated, built and run on the board: `vm2_sdram` passes the link test).** The primary controller for the SDRAM chip of the DE0 (4M x 16, IS42S16400, 8 MB) is `sdram_ctrl` of `github.com/yshestakov/sdram_controller` (core `yshestakov:ip:sdram_controller`, library `sdram_controller` of
`fusesoc.conf`, branch `fusesoc`): a SystemVerilog controller that keeps the rows of the four banks open, takes a request with a burst of 1, 2, 4 or 8 words and has two clocks, `i_sys_clk` (the user side, the read data are taken with it) and `i_dram_clk` (the controller and the chip).
It was **ported** to what Quartus II 13.0 and Icarus 12 accept (localparams in the body, packed vectors instead of the array ports, no assignment patterns, enums and unsized literals: the behaviour is the same) and **fixed**: the AUTO REFRESH was issued with rows open and the all-bank precharge came after it (the Micron model reports it),
now: precharge all, tRP, refresh, tRFC. `o_accept` was added: a request that comes in the clock of a due refresh is not taken, the user holds the request until `o_accept`. Its self-checking test (`fusesoc run --target=sim yshestakov:ip:sdram_controller`: random bursts of 4 and 8 words against the Micron model, with refreshes) passes; the data are right
when `i_dram_clk` comes 0 to 4 ns after `i_sys_clk` (2 ns in the middle, simulation without pad delays); this is the one parameter that depends on the board.
`lib/wb_sdram_sdc` (core `yshestakov:wb:wb_sdram_sdc`) is the cache of `wb_sdram_gw` with 16-bit words over this controller: a line is one burst (BL 8: 16 bytes), the same ports and statistics as `wb_sdram`, `ACK_HOLD` for a SoC on half of the clock; the address of a request is on the input a clock before the request (a two clock path for TimeQuest,
`boards/de0/syn/de0_sdram.sdc`). Its testbench (`--target=sim yshestakov:wb:wb_sdram_sdc`) passes: random accesses, back-to-back accesses, 4 cache units (BL 4 and 8, the SoC on the clock and on half of it), 0 errors. `wb_sdram_sdc_cc` (same file list, `--target=sim_cc`) is the same cache with the cache side in the clock of the SoC, any frequency, and a line at a time across to the controller clock (the DE0 counterpart of `wb_ddr3_cc`; [board-de0.md](board-de0.md)).
Target `vm2_sdram` of `boards/de0` (macro `DE0_SDRAM`): the PLL `de0_pll_sdram` gives the cache and the controller 100 MHz (c0), the chip and the controller clock c1 with the phase `DE0_SDRAM_PHASE` (a string macro in `syn/de0_sdram_phase.v`, found on the board: 0 ps), the SoC 50 MHz (c2 and c3 for the two phases);
the pins are those of Table 4.15 of the DE0 User Manual (`syn/de0_sdram_pins.tcl`); the panel shows the memory, the clocks, the cache and its counters. Quartus II 13.0sp1: 5008 LEs (33 %), 205 Kbit of memory (40 %), setup slack +2.86 ns (85 C model), hold +0.31 ns; the SDRAM pins are not timed (`de0_sdram.sdc`: the phase of c1 has to be found on the board, as on the Nano 20K).
**On the board (2026-12-20).** `tools/board_link_test.py --pi-digits 100`: all 9 checks pass (echo of 20000 random bytes, warm and power reset, the PDP-11 calculates 100 digits of PI from the SDRAM); `cpu11_panel.py info`: `memory SDRAM 8 MB, window 64 KB, clock 100 MHz`, `cache 8 KB, 512 lines of 16 bytes, BL 8`; `stats`: 140 misses, longest access 34 clocks = 340 ns.
Two things were found on the way. (1) The pins of the buses `de0_dram_addr[*]` and `de0_dram_dq[*]` were **not assigned**: edalize escapes the brackets itself, my own escape in `de0_sdram_pins.tcl` ended up as `\\[0\\]` in the `.qsf`, the fitter placed the pins at random on 2.5 V (the pin report of the fitter shows it: always read it after the first build with new pins). The data was then a word of the
bus repeated 8 times. (2) With the pins right and the debug module (`vm2_sdram_dbg`: the same with the module on channel 4) the memory returned the data one word late for 5000 and 7000 ps; the phase sweep with the link test (builds of 0..9750 ps, each loaded and tested):
pass: 9750, 0, 250, 500, 750 ps; fail: 9000, 9500, 1000, 2000, 3000, 4000 (garbage), 5000 and 7000 (one word late), 6000, 8000 ps. The window is about 1.5 ns wide, the middle is about 250 ps, but TimeQuest closes the crossing of the cache and the chip clocks only with a shift of 0 (setup +2.9 ns; with 250 ps the path of one direction has a few hundred ps: -4.1 ns), and 0 is inside the window, so `DE0_SDRAM_PHASE` is 0.
The window was measured on one fit; check the margin again after a change that moves the I/O cells.
**All seven CPUs on the DE0 SDRAM (2026-12-20).** Targets `<cpu>_sdram_rom` of `boards/de0` (`vm1 vm2 vm3 lsi t11 f11 am4`): the SoC at 50 MHz, the cache and the controller at 100 MHz, `DE0_BOOT_ROM=1` (the boot ROM of [bootrom.md](bootrom.md), the CPU starts from it) and the reader with a read-ahead FIFO (`DE0_READER=1`, `DE0_READER_FIFO_AW=5`);
the SDRAM is empty after the configuration and **the program is the tape** (`lib/soc/tst/pi_<cpu>.lda`, for the t11 `t11.lda`), loaded by the absolute loader through channel 1 of the link. The window is 64 KB (`DE0_MEM_AW=15`), 2 MB for the vm3 and the f11 (`DE0_MEM_AW=20`). The phase is 0 for all.
The tape was served to the bridge of the board (started without `--lda`) by a small script that answers the tokens on `/tmp/cpu11/ch1` as `cpu11_mux.py --lda` does (with `--lda FILE` on the bridge it is the same); `tools/board_rom_pi_test.py --pi-digits 30` (warm, power, warm reset: the tape is loaded again, the banner, `0`, the digits of PI compared) and for the t11 `--program t11` (echo of all 256 byte values):

| CPU | LEs (of 15,408) | setup / hold slack (85 C) | 3 loads | misses, write-backs (3 loads + PI) | longest access |
|-----|-----------------|---------------------------|---------|------------------------------------|----------------|
| vm1 | 5,456 (35 %) | +3.09 / +0.14 ns | pass, banner 0.3 to 0.5 s | 1476 / 958 | 510 ns |
| vm2 | 5,528 (36 %) | +2.52 / +0.15 ns | pass, 0.3 to 0.4 s | 1250 / 738 | 590 ns |
| vm3 | 7,335 (48 %) | +2.68 / +0.12 ns | pass, 0.3 to 0.4 s | 1255 / 741 | 590 ns |
| lsi | 5,184 (34 %) | +3.06 / +0.13 ns | pass, 0.3 to 0.4 s | 1251 / 739 | 570 ns |
| t11 | 4,957 (32 %) | +2.73 / +0.14 ns | pass, 0.5 s, echo 256 of 256 | 3148 / 2636 | 440 ns |
| f11 | 7,317 (47 %) | +2.80 / +0.15 ns | pass, 0.3 to 0.4 s | 1261 / 745 | 490 ns |
| am4 | 4,930 (32 %) | +2.51 / +0.13 ns | pass, 0.3 to 0.4 s | 1260 / 746 | 530 ns |

**Memory soak (2026-12-20).** `lib/soc/tst/memsoak.s` (tape `memsoak.lda`, start 01000, made with `pdp11-aout-as`, `mkmem.py`, `mem2lda.py --start 01000`): 48 KB (020000 .. 0157776, six times the cache) are written as address + seed, verified forward and backward, the seed changes after every pass; the console gets one character per pass, `P` all right, `E` a bad word.
The same tape runs on all seven CPUs (loaded by the boot ROM; the console is channel 0 of the link). Every pass is full of line fills and write-backs, the refresh runs all the time. Result with phase 0:

| CPU | time | passes | with errors | misses / write-backs |
|-----|------|--------|-------------|----------------------|
| vm1 | 120 s | 1024 | 0 | 9.0 M / 3.2 M |
| vm2 | **1200 s** | **17,897** | 0 | 156.6 M / 56.5 M |
| vm3 | 120 s | 1414 | 0 | 12.4 M / 4.5 M |
| lsi | 120 s | 1134 | 0 | 9.9 M / 3.6 M |
| t11 | 120 s | 724 | 0 | 6.3 M / 2.3 M |
| f11 | 120 s | 1051 | 0 | 9.2 M / 3.3 M |
| am4 | 120 s | 1263 | 0 | 11.1 M / 4.0 M |

What this covers: the 64 KB window of the CPU is `ctrl_addr` words 0 .. 32767, that is all four banks and 32 rows of the chip, not the whole 8 MB; the vm3 and f11 have a 2 MB window but the program does not turn on their MMU, so the rest was not touched on the board (the controller is tested over its whole range in the simulation).
The room temperature of one session, one board; the margin over temperature was not measured.
Not yet done: the upper 7.9 MB of the chip on the board (the vm3 and f11 with the MMU on), the margin over temperature.

**Decisions taken** (against the open questions of section 3): the VLNV is `yshestakov:ip:mem_ctrl`; the repository root is the core root; the licence is left as in the file headers (the core file says so, the field was not set to an SPDX id); the alternatives of section 1 were not evaluated, because the controller works.
