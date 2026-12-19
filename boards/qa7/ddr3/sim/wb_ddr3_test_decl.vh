// Included by the generated testbench (mk_tb.py): the signals of the Wishbone master that drives wb_ddr3_mig.
`ifndef WB_DDR3_TB_ACK_HOLD
`define WB_DDR3_TB_ACK_HOLD 1
`endif
`ifndef WB_DDR3_TB_WIDE
`define WB_DDR3_TB_WIDE 0                // 1: the image has 128-bit lines (the form of the board)
`endif
`ifndef WB_DDR3_TB_PRELOAD
`define WB_DDR3_TB_PRELOAD 0            // lines preloaded from tb_img.mem
`endif
wire          ui_clk;
// the clock of the Wishbone master: ui_clk, or with WB_DDR3_TB_HALF half of it (the SoC at 50 MHz, ui_clk 100 MHz)
`ifdef WB_DDR3_TB_HALF
reg           mclk = 1'b0;
always @(posedge ui_clk) mclk <= ~mclk;
`else
wire          mclk = ui_clk;
`endif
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
