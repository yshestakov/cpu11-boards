// SPDX-License-Identifier: MIT
//
// qa7_ddr3_top - bring-up of the DDR3 of the QMTech QA7 without a CPU
//
//   50 MHz -> MMCM (200 MHz) -> MIG 7-series DDR3 (ui_clk 100 MHz) -> wb_ddr3 (cache) <- wb_hostmem <- channel 0 of wb_uart_mux
//
// The host (tools/ddr3_test.py) reads, writes and self-tests the whole 256 MB over the USB-UART link (925000 baud, channel 0 of the
// multiplexer; channel 1 is an echo to test the link). Everything runs in ui_clk.
//
// LEDs: 0 DDR3 calibration done, 1 host command running, 2 MMCM locked, 3 heartbeat, 4 framing error on the link (sticky), 5 link activity
//
module qa7_ddr3_top #(
   parameter CACHE_AW = 9,
   parameter LINK_BAUD = 925000
)(
   input          qa7_clock_50,
   input          qa7_reset_n,          // push button SW2 of the core board
   output [5:0]   qa7_led,
   output         qa7_uart_txd,
   input          qa7_uart_rxd,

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
   output [0:0]   ddr3_odt
);

// ---- the 200 MHz clock of the MIG
wire clk200, pll_locked;
qa7_pll200 pll (.inclk0(qa7_clock_50), .c0(clk200), .c1(), .locked(pll_locked));

wire sys_rst_n = qa7_reset_n & pll_locked;      // the MIG resets with a low level

// ---- the DDR3 and the bridge
localparam ADDR_W = 28;                         // 256 MB

wire          ui_clk, ui_rst, calib;
wire [ADDR_W-1:0] wb_adr;
wire [15:0]   wb_dat_w, wb_dat_r;
wire          wb_cyc, wb_stb, wb_we, wb_ack;
wire [1:0]    wb_sel;
wire [31:0]   cnt_hit, cnt_miss, cnt_evict, cnt_slow;
wire [15:0]   lat_max;

wb_ddr3_mig #(.ADDR_W(ADDR_W), .CACHE_AW(CACHE_AW)) ddr3
(
   .ddr3_dq(ddr3_dq), .ddr3_dqs_n(ddr3_dqs_n), .ddr3_dqs_p(ddr3_dqs_p), .ddr3_addr(ddr3_addr), .ddr3_ba(ddr3_ba),
   .ddr3_ras_n(ddr3_ras_n), .ddr3_cas_n(ddr3_cas_n), .ddr3_we_n(ddr3_we_n), .ddr3_reset_n(ddr3_reset_n),
   .ddr3_ck_p(ddr3_ck_p), .ddr3_ck_n(ddr3_ck_n), .ddr3_cke(ddr3_cke), .ddr3_dm(ddr3_dm), .ddr3_odt(ddr3_odt),
   .sys_clk_i(clk200), .sys_rst(sys_rst_n),
   .ui_clk(ui_clk), .ui_rst(ui_rst), .init_calib_complete(calib),
   .wb_adr_i(wb_adr), .wb_dat_i(wb_dat_w), .wb_dat_o(wb_dat_r), .wb_cyc_i(wb_cyc), .wb_we_i(wb_we),
   .wb_sel_i(wb_sel), .wb_stb_i(wb_stb), .wb_ack_o(wb_ack),
   .cnt_hit(cnt_hit), .cnt_miss(cnt_miss), .cnt_evict(cnt_evict), .lat_max(lat_max), .cnt_slow(cnt_slow)
);

// ---- the link: channel 0 the host memory, channel 1 an echo
wire [15:0] mx_rx_data;
wire [1:0]  mx_rx_valid, mx_rx_ready, mx_tx_valid, mx_tx_ready;
wire [15:0] mx_tx_data;
wire        ferr;

wb_uart_mux #(.REFCLK(100000000), .BAUD(LINK_BAUD), .N_CH(2), .FIFO_AW(6)) mux
(
   .clk(ui_clk), .rst(ui_rst),
   .rxd_i(qa7_uart_rxd), .txd_o(qa7_uart_txd),
   .rx_data_o(mx_rx_data), .rx_valid_o(mx_rx_valid), .rx_ready_i(mx_rx_ready),
   .tx_data_i(mx_tx_data), .tx_valid_i(mx_tx_valid), .tx_ready_o(mx_tx_ready),
   .rx_drops_o(), .tx_drops_o(), .ferr_o(ferr), .rst_req_o(), .pwr_req_o()
);

wire hm_busy;
wire hm_rx_ready;
wire [7:0] hm_tx_data;
wire       hm_tx_valid;

wb_hostmem #(.ADDR_W(ADDR_W), .TX_GAP(1200)) hostmem
(
   .clk(ui_clk), .rst(ui_rst),
   .rx_data_i(mx_rx_data[7:0]), .rx_valid_i(mx_rx_valid[0]), .rx_ready_o(hm_rx_ready),
   .tx_data_o(hm_tx_data), .tx_valid_o(hm_tx_valid),
   .wb_adr_o(wb_adr), .wb_dat_o(wb_dat_w), .wb_dat_i(wb_dat_r), .wb_cyc_o(wb_cyc), .wb_stb_o(wb_stb),
   .wb_we_o(wb_we), .wb_sel_o(wb_sel), .wb_ack_i(wb_ack),
   .calib_i(calib), .hit_i(cnt_hit), .miss_i(cnt_miss), .evict_i(cnt_evict), .lat_max_i(lat_max), .slow_i(cnt_slow), .busy_o(hm_busy)
);

// channel 1: echo
assign mx_tx_data  = {mx_rx_data[15:8], hm_tx_data};
assign mx_tx_valid = {mx_rx_valid[1], hm_tx_valid};
assign mx_rx_ready = {1'b1, hm_rx_ready};

// ---- LEDs
reg [26:0] hb;
reg        ferr_s;
reg [22:0] act;
always @(posedge ui_clk)
begin
   hb <= hb + 27'd1;
   if (ui_rst) begin ferr_s <= 1'b0; act <= 23'd0; end
   else
   begin
      if (ferr) ferr_s <= 1'b1;
      if (mx_rx_valid != 2'b00) act <= 23'h7FFFFF; else if (act != 23'd0) act <= act - 23'd1;
   end
end
assign qa7_led = {act != 23'd0, ferr_s, hb[26], pll_locked, hm_busy, calib};

endmodule
