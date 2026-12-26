// SPDX-License-Identifier: MIT
//______________________________________________________________________________
//
// nano9k_psram - bring-up of the embedded PSRAM of the Tang Nano 9K without a CPU
//
//   27 MHz -> rPLL (clk, clk_ps = clk + 90 degrees) -> wb_psram (cache + HyperBus engine) + psram_io_gw (DDR pins) <- wb_hostmem <- channel 0 of wb_uart_mux
//
// The host (tools/ddr3_test.py --id PS --clock 31.5 --mem-bytes 0x400000) reads, writes and self-tests the memory over the USB UART of the board (/dev/ttyUSB1,
// 921600 baud, channel 0 of the multiplexer; channel 1 is an echo). The PSRAM pins have the names the Gowin tool knows for the embedded PSRAM (O_psram_*,
// IO_psram_*) and need no location constraints. One die of 4 MB is used (ADDR_W = 22). The calib flag of the I reply is: ready and the ID0 register of the memory is 'h005F.
//
// LEDs (0 = lit): 0 memory ready, 1 host command running, 2 PLL locked, 3 heartbeat, 4 framing error on the link (sticky), 5 link activity
// S1 (key[0], reads 0 when pressed) is the reset.
//
// Macros (the defs file of the target): NANO9K_SYS_CLOCK (Hz of clk), NANO9K_LINK_BAUD, NANO9K_PLL_IDIV / FBDIV / ODIV / PSDA; optional NANO9K_CACHE_AW (log2 of
// the cache lines, default 7). The I reply of the host tool has the hits, misses and write-backs of the cache; `slow` counts the accesses of more than 62 clocks.
//______________________________________________________________________________
//
`ifndef NANO9K_PS_RDOFF
`define NANO9K_PS_RDOFF 7             // read capture offset of psram_hb (clocks), measured at 31.5 MHz
`endif
`ifndef NANO9K_PS_PAIR
`define NANO9K_PS_PAIR 1              // pairing of the IDDR samples of psram_io_gw
`endif
`ifndef NANO9K_CACHE_AW
`define NANO9K_CACHE_AW 7
`endif

module nano9k_psram
(
   input          clk27,
   input    [1:0] key,
   output   [5:0] led,
   output         uart_txd,
   input          uart_rxd,

   // the embedded PSRAM (names of the Gowin tool)
   output   [1:0] O_psram_ck,
   output   [1:0] O_psram_ck_n,
   inout    [1:0] IO_psram_rwds,
   inout   [15:0] IO_psram_dq,
   output   [1:0] O_psram_reset_n,
   output   [1:0] O_psram_cs_n
);

localparam SYSCLK = `NANO9K_SYS_CLOCK;
localparam ADDR_W = 22;

wire clk, clk_n, clk_ps, locked;
nano9k_pll pll (.clkin(clk27), .clk_p(clk), .clk_n(clk_n), .clk_ps(clk_ps), .locked(locked));

// reset: the PLL lock, the button S1, and a few clocks after the lock
reg [3:0] por = 4'd0;
reg       s1_a = 1'b0, s1_b = 1'b0;
always @(posedge clk)
begin
   s1_a <= ~key[0]; s1_b <= s1_a;
   if (!locked || s1_b) por <= 4'd0;
   else if (por != 4'hF) por <= por + 1'b1;
end
wire rst = (por != 4'hF);

// ---- the memory
wire [ADDR_W-1:0] wb_adr;
wire [15:0]  wb_dat_w, wb_dat_r;
wire         wb_cyc, wb_stb, wb_we, wb_ack, ready;
wire [1:0]   wb_sel;
wire [15:0]  lat_max, id;
wire [31:0]  cnt_slow, cnt_hit, cnt_miss, cnt_evict;

wire        phy_reset_n, cs_n, ck_en, dq_oe, rwds_a, rwds_b, rwds_oe;
wire [7:0]  dq_a, dq_b, cap_a, cap_b;

wb_psram #(.ADDR_W(ADDR_W), .CACHE_AW(`NANO9K_CACHE_AW), .SLOW_THR(62), .CLK_MHZ((SYSCLK + 999999) / 1000000), .RD_OFF(`NANO9K_PS_RDOFF)) psram
(
   .wb_clk_i(clk), .rst_i(rst), .lock_i(locked),
   .adr_i(wb_adr), .dat_i(wb_dat_w), .dat_o(wb_dat_r), .cyc_i(wb_cyc), .stb_i(wb_stb), .we_i(wb_we), .sel_i(wb_sel), .ack_o(wb_ack), .ready_o(ready),
   .phy_reset_n(phy_reset_n), .cs_n(cs_n), .ck_en(ck_en), .dq_a(dq_a), .dq_b(dq_b), .dq_oe(dq_oe), .rwds_a(rwds_a), .rwds_b(rwds_b), .rwds_oe(rwds_oe),
   .cap_a(cap_a), .cap_b(cap_b), .id_o(id),
   .lat_max(lat_max), .cnt_slow(cnt_slow), .cnt_hit(cnt_hit), .cnt_miss(cnt_miss), .cnt_evict(cnt_evict)
);

psram_io_gw #(.PAIR(`NANO9K_PS_PAIR)) io
(
   .clk(clk), .clk_p(clk_ps), .phy_reset_n(phy_reset_n),
   .cs_n(cs_n), .ck_en(ck_en), .dq_a(dq_a), .dq_b(dq_b), .dq_oe(dq_oe), .rwds_a(rwds_a), .rwds_b(rwds_b), .rwds_oe(rwds_oe),
   .cap_a(cap_a), .cap_b(cap_b), .raw0(),
   .O_psram_ck(O_psram_ck), .O_psram_ck_n(O_psram_ck_n), .IO_psram_rwds(IO_psram_rwds), .IO_psram_dq(IO_psram_dq),
   .O_psram_reset_n(O_psram_reset_n), .O_psram_cs_n(O_psram_cs_n)
);

// ---- the link: channel 0 the host memory, channel 1 an echo
wire [15:0] mx_rx_data;
wire [1:0]  mx_rx_valid, mx_rx_ready, mx_tx_valid, mx_tx_ready;
wire [15:0] mx_tx_data;
wire        ferr;

wb_uart_mux #(.REFCLK(SYSCLK), .BAUD(`NANO9K_LINK_BAUD), .N_CH(2), .FIFO_AW(6)) mux
(
   .clk(clk), .rst(rst),
   .rxd_i(uart_rxd), .txd_o(uart_txd),
   .rx_data_o(mx_rx_data), .rx_valid_o(mx_rx_valid), .rx_ready_i(mx_rx_ready),
   .tx_data_i(mx_tx_data), .tx_valid_i(mx_tx_valid), .tx_ready_o(mx_tx_ready),
   .rx_drops_o(), .tx_drops_o(), .ferr_o(ferr), .rst_req_o(), .pwr_req_o()
);

wire        hm_busy, hm_rx_ready, hm_tx_valid;
wire [7:0]  hm_tx_data;

wb_hostmem #(.ADDR_W(ADDR_W), .TX_GAP(SYSCLK / (`NANO9K_LINK_BAUD / 10) + 8), .ID("PS")) hostmem
(
   .clk(clk), .rst(rst),
   .rx_data_i(mx_rx_data[7:0]), .rx_valid_i(mx_rx_valid[0]), .rx_ready_o(hm_rx_ready),
   .tx_data_o(hm_tx_data), .tx_valid_o(hm_tx_valid),
   .wb_adr_o(wb_adr), .wb_dat_o(wb_dat_w), .wb_dat_i(wb_dat_r), .wb_cyc_o(wb_cyc), .wb_stb_o(wb_stb),
   .wb_we_o(wb_we), .wb_sel_o(wb_sel), .wb_ack_i(wb_ack),
`ifdef NANO9K_PS_NOGATE
   .calib_i(ready),                          // diagnostics: the array test is not blocked by a wrong ID0 read
`else
   .calib_i(ready & (id == 16'h005F)),
`endif
   .hit_i(cnt_hit), .miss_i(cnt_miss), .evict_i(cnt_evict), .lat_max_i(lat_max), .slow_i(cnt_slow), .busy_o(hm_busy)
);

assign mx_tx_data  = {mx_rx_data[15:8], hm_tx_data};
assign mx_tx_valid = {mx_rx_valid[1], hm_tx_valid};
assign mx_rx_ready = {1'b1, hm_rx_ready};

// ---- LEDs
reg [26:0] hb;
reg        ferr_s;
reg [22:0] act;
always @(posedge clk)
begin
   hb <= hb + 27'd1;
   if (rst) begin ferr_s <= 1'b0; act <= 23'd0; end
   else
   begin
      if (ferr) ferr_s <= 1'b1;
      if (mx_rx_valid != 2'b00) act <= 23'h7FFFFF; else if (act != 23'd0) act <= act - 23'd1;
   end
end
assign led = ~{act != 23'd0, ferr_s, hb[26], locked, hm_busy, ready};

endmodule
