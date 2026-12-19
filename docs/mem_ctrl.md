# Adapting `freecores/mem_ctrl` and giving it FuseSoC metadata

Written 2026-12-19 as hand-over notes: the work is to be done on another machine. It records what was **looked at** (the repository was cloned and its file layout, ports, defines and Makefile read),
and what is **not verified** (nothing was simulated, no tool but `git` and a text viewer touched it). Items marked **(check)** need verification.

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
