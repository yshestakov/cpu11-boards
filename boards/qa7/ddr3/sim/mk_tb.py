#!/usr/bin/env python3
"""Make the xsim testbench of wb_ddr3 from the example design that MIG generated (create_mig.tcl ... ex).

  mk_tb.py <imports dir of the example> <output dir>

The DDR3 side of sim_tb_top.v (clocks, reset, wire delays, the Micron model) is Xilinx example code and is not kept in
this repository; it is taken from the generated example and patched here:
  - the module is renamed tb_wb_ddr3,
  - example_top (the traffic generator) is replaced by wb_ddr3_mig with a Wishbone master (wb_ddr3_test*.vh),
  - the end of test logic is replaced by the test of wb_ddr3_test.vh.
"""
import os
import re
import sys

src_dir, out_dir = sys.argv[1], sys.argv[2]
here = os.path.dirname(os.path.abspath(__file__))
s = open(os.path.join(src_dir, "sim_tb_top.v")).read()

s, n = re.subn(r"\bmodule\s+sim_tb_top\b", "module tb_wb_ddr3", s, count=1)
assert n == 1, "module sim_tb_top not found"

# declarations of the Wishbone master, after the parameters
m = re.search(r"^\s*localparam ERR_INSERT[^\n]*\n", s, re.M)
assert m, "localparam ERR_INSERT not found"
s = s[:m.end()] + '\n`include "wb_ddr3_test_decl.vh"\n' + s[m.end():]

# the DUT: example_top #( ... ) u_ip_top ( ... );
i = s.index("example_top #")
j = s.index(".sys_rst             (sys_rst)", i)
k = s.index(");", j) + 2
dut = """wb_ddr3_mig #(.ADDR_W(22), .CACHE_AW(`WB_DDR3_TB_CACHE_AW), .PRELOAD_LINES(`WB_DDR3_TB_PRELOAD), .ACK_HOLD(`WB_DDR3_TB_ACK_HOLD), .IMG_WIDE(`WB_DDR3_TB_WIDE), .MEMF("tb_img.mem")) u_ip_top
     (
     .ddr3_dq              (ddr3_dq_fpga),
     .ddr3_dqs_n           (ddr3_dqs_n_fpga),
     .ddr3_dqs_p           (ddr3_dqs_p_fpga),
     .ddr3_addr            (ddr3_addr_fpga),
     .ddr3_ba              (ddr3_ba_fpga),
     .ddr3_ras_n           (ddr3_ras_n_fpga),
     .ddr3_cas_n           (ddr3_cas_n_fpga),
     .ddr3_we_n            (ddr3_we_n_fpga),
     .ddr3_reset_n         (ddr3_reset_n),
     .ddr3_ck_p            (ddr3_ck_p_fpga),
     .ddr3_ck_n            (ddr3_ck_n_fpga),
     .ddr3_cke             (ddr3_cke_fpga),
     .ddr3_dm              (ddr3_dm_fpga),
     .ddr3_odt             (ddr3_odt_fpga),
     .sys_clk_i            (sys_clk_i),
     .sys_rst              (sys_rst),
     .ui_clk               (ui_clk),
     .ui_rst               (ui_rst),
     .init_calib_complete  (init_calib_complete),
     .wb_adr_i             (wb_adr),
     .wb_dat_i             (wb_dat_w),
     .wb_dat_o             (wb_dat_r),
     .wb_cyc_i             (wb_cyc),
     .wb_we_i              (wb_we),
     .wb_sel_i             (wb_sel),
     .wb_stb_i             (wb_stb),
     .wb_ack_o             (wb_ack),
     .cnt_hit              (cnt_hit),
     .cnt_miss             (cnt_miss),
     .cnt_evict            (cnt_evict)
     );"""
s = s[:i] + dut + s[k:]

# the end of test logic: from 'initial begin : Logging' to endmodule
m = re.search(r"\n\s*initial\s*\n\s*begin\s*:\s*Logging", s)
assert m, "Logging block not found"
e = s.rindex("endmodule")
s = s[:m.start()] + '\n`include "wb_ddr3_test.vh"\n\n' + s[e:]

os.makedirs(out_dir, exist_ok=True)
open(os.path.join(out_dir, "tb_wb_ddr3.sv"), "w").write(s)
print("wrote", os.path.join(out_dir, "tb_wb_ddr3.sv"))
