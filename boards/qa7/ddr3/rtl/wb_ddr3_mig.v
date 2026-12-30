// SPDX-License-Identifier: MIT
//
// wb_ddr3_mig - the DDR3 of the QMTech QA7: Xilinx MIG 7-series (boards/qa7/ddr3/create_mig.tcl, 256 MB, 16 bit, DDR3-800,
// user interface clock 100 MHz) and the Wishbone bridge wb_ddr3 (lib/wb_ddr3) in the clock of the user interface.
//
// sys_clk_i is the 200 MHz clock of the MIG (reference clock too, "No Buffer" in the MIG configuration), from an MMCM
// of the board. sys_rst is active low (the MIG is configured so). The Wishbone slave is in the ui_clk domain; the
// SoC either runs from ui_clk or crosses into it.
//
module wb_ddr3_mig #(
   parameter ADDR_W        = 22,
   parameter CACHE_AW      = 9,
   parameter PRELOAD_LINES = 0,
   parameter ACK_HOLD      = 1,
   parameter IMG_WIDE      = 0,
   parameter MEMF          = "",
   parameter CDC           = 0         // 1: the cache in wb_clk_i (any clock), only whole lines cross into ui_clk (wb_ddr3_cc); 0: the bridge in ui_clk
)(
   // DDR3 pins
   inout  [15:0]  ddr3_dq,
   inout  [1:0]   ddr3_dqs_n,
   inout  [1:0]   ddr3_dqs_p,
   output [13:0]  ddr3_addr,
   output [2:0]   ddr3_ba,
   output         ddr3_ras_n,
   output         ddr3_cas_n,
   output         ddr3_we_n,
   output         ddr3_reset_n,
   output [0:0]   ddr3_ck_p,
   output [0:0]   ddr3_ck_n,
   output [0:0]   ddr3_cke,
   output [1:0]   ddr3_dm,
   output [0:0]   ddr3_odt,

   input          sys_clk_i,            // 200 MHz
   input          sys_rst,              // active low

   output         ui_clk,
   output         ui_rst,               // synchronous, active high
   output         init_calib_complete,

   // Wishbone slave: ui_clk (CDC = 0), or wb_clk_i / wb_rst_i (CDC = 1; unused otherwise)
   input          wb_clk_i,
   input          wb_rst_i,
   input  [ADDR_W-1:0] wb_adr_i,
   input  [15:0]  wb_dat_i,
   output [15:0]  wb_dat_o,
   input          wb_cyc_i,
   input          wb_we_i,
   input  [1:0]   wb_sel_i,
   input          wb_stb_i,
   output         wb_ack_o,

   output [31:0]  cnt_hit,
   output [31:0]  cnt_miss,
   output [31:0]  cnt_evict,
   output [15:0]  lat_max,
   output [31:0]  cnt_slow
);

wire [27:0]  app_addr;
wire [2:0]   app_cmd;
wire         app_en, app_rdy;
wire [127:0] app_wdf_data, app_rd_data;
wire [15:0]  app_wdf_mask;
wire         app_wdf_wren, app_wdf_end, app_wdf_rdy;
wire         app_rd_data_valid, app_rd_data_end;
wire         app_sr_active, app_ref_ack, app_zq_ack;
wire [11:0]  device_temp;

mig_7series_0 u_mig
(
   .ddr3_dq             (ddr3_dq),
   .ddr3_dqs_n          (ddr3_dqs_n),
   .ddr3_dqs_p          (ddr3_dqs_p),
   .ddr3_addr           (ddr3_addr),
   .ddr3_ba             (ddr3_ba),
   .ddr3_ras_n          (ddr3_ras_n),
   .ddr3_cas_n          (ddr3_cas_n),
   .ddr3_we_n           (ddr3_we_n),
   .ddr3_reset_n        (ddr3_reset_n),
   .ddr3_ck_p           (ddr3_ck_p),
   .ddr3_ck_n           (ddr3_ck_n),
   .ddr3_cke            (ddr3_cke),
   .ddr3_dm             (ddr3_dm),
   .ddr3_odt            (ddr3_odt),
   .sys_clk_i           (sys_clk_i),
   .app_addr            (app_addr),
   .app_cmd             (app_cmd),
   .app_en              (app_en),
   .app_wdf_data        (app_wdf_data),
   .app_wdf_end         (app_wdf_end),
   .app_wdf_mask        (app_wdf_mask),
   .app_wdf_wren        (app_wdf_wren),
   .app_rd_data         (app_rd_data),
   .app_rd_data_end     (app_rd_data_end),
   .app_rd_data_valid   (app_rd_data_valid),
   .app_rdy             (app_rdy),
   .app_wdf_rdy         (app_wdf_rdy),
   .app_sr_req          (1'b0),
   .app_ref_req         (1'b0),
   .app_zq_req          (1'b0),
   .app_sr_active       (app_sr_active),
   .app_ref_ack         (app_ref_ack),
   .app_zq_ack          (app_zq_ack),
   .ui_clk              (ui_clk),
   .ui_clk_sync_rst     (ui_rst),
   .init_calib_complete (init_calib_complete),
   .device_temp         (device_temp),
   .sys_rst             (sys_rst)
);

generate if (CDC) begin : g_cc
wb_ddr3_cc #(.ADDR_W(ADDR_W), .CACHE_AW(CACHE_AW), .PRELOAD_LINES(PRELOAD_LINES), .IMG_WIDE(IMG_WIDE), .MEMF(MEMF)) bridge_cc
(
   .wb_clk_i            (wb_clk_i),
   .wb_rst_i            (wb_rst_i),
   .ui_clk_i            (ui_clk),
   .ui_rst_i            (ui_rst),
   .wb_adr_i            (wb_adr_i),
   .wb_dat_i            (wb_dat_i),
   .wb_dat_o            (wb_dat_o),
   .wb_cyc_i            (wb_cyc_i),
   .wb_we_i             (wb_we_i),
   .wb_sel_i            (wb_sel_i),
   .wb_stb_i            (wb_stb_i),
   .wb_ack_o            (wb_ack_o),
   .init_calib_complete (init_calib_complete),
   .app_addr            (app_addr),
   .app_cmd             (app_cmd),
   .app_en              (app_en),
   .app_rdy             (app_rdy),
   .app_wdf_data        (app_wdf_data),
   .app_wdf_mask        (app_wdf_mask),
   .app_wdf_wren        (app_wdf_wren),
   .app_wdf_end         (app_wdf_end),
   .app_wdf_rdy         (app_wdf_rdy),
   .app_rd_data         (app_rd_data),
   .app_rd_data_valid   (app_rd_data_valid),
   .cnt_hit             (cnt_hit),
   .cnt_miss            (cnt_miss),
   .cnt_evict           (cnt_evict),
   .lat_max             (lat_max),
   .cnt_slow            (cnt_slow)
);
end else begin : g_ui
wb_ddr3 #(.ADDR_W(ADDR_W), .CACHE_AW(CACHE_AW), .PRELOAD_LINES(PRELOAD_LINES), .ACK_HOLD(ACK_HOLD), .IMG_WIDE(IMG_WIDE), .MEMF(MEMF)) bridge
(
   .wb_clk_i            (ui_clk),
   .wb_rst_i            (ui_rst),
   .wb_adr_i            (wb_adr_i),
   .wb_dat_i            (wb_dat_i),
   .wb_dat_o            (wb_dat_o),
   .wb_cyc_i            (wb_cyc_i),
   .wb_we_i             (wb_we_i),
   .wb_sel_i            (wb_sel_i),
   .wb_stb_i            (wb_stb_i),
   .wb_ack_o            (wb_ack_o),
   .init_calib_complete (init_calib_complete),
   .app_addr            (app_addr),
   .app_cmd             (app_cmd),
   .app_en              (app_en),
   .app_rdy             (app_rdy),
   .app_wdf_data        (app_wdf_data),
   .app_wdf_mask        (app_wdf_mask),
   .app_wdf_wren        (app_wdf_wren),
   .app_wdf_end         (app_wdf_end),
   .app_wdf_rdy         (app_wdf_rdy),
   .app_rd_data         (app_rd_data),
   .app_rd_data_valid   (app_rd_data_valid),
   .cnt_hit             (cnt_hit),
   .cnt_miss            (cnt_miss),
   .cnt_evict           (cnt_evict),
   .lat_max             (lat_max),
   .cnt_slow            (cnt_slow)
);
end endgenerate

endmodule
