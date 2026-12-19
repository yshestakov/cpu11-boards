# Adapting `freecores/mem_ctrl` and giving it FuseSoC metadata

The notes began on 2026-12-19 as a hand-over (what was looked at, what was not verified). **Status (2026-12-19, later): the controller has a FuseSoC core, simulates in Icarus, the Wishbone wrapper
`lib/wb_sdram` passes its testbench against the Micron SDRAM models (one 16-bit chip and a 32-bit chip), and the SDRAM in the package of the Tang Nano 20K passes the memory suite on the board (no cache yet, no CPU yet; the DE0 is not tried).** What was done and found is in section 6; sections 1 to 5 are the original plan and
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

**Decisions taken** (against the open questions of section 3): the VLNV is `yshestakov:ip:mem_ctrl`; the repository root is the core root; the licence is left as in the file headers (the core file says so, the field was not set to an SPDX id); the alternatives of section 1 were not evaluated, because the controller works.
