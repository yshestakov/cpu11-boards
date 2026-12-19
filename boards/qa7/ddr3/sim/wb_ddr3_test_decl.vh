// Included by the generated testbench (mk_tb.py): the signals of the Wishbone master that drives wb_ddr3_mig.
wire          ui_clk;
wire          ui_rst;
reg  [21:0]   wb_adr   = 22'd0;
reg  [15:0]   wb_dat_w = 16'd0;
wire [15:0]   wb_dat_r;
reg           wb_cyc   = 1'b0;
reg           wb_stb   = 1'b0;
reg           wb_we    = 1'b0;
reg  [1:0]    wb_sel   = 2'b00;
wire          wb_ack;
wire [31:0]   cnt_hit, cnt_miss, cnt_evict;
