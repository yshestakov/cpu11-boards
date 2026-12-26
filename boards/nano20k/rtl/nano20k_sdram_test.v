// SPDX-License-Identifier: MIT
//______________________________________________________________________________
//
// nano20k_sdram - bring-up of the SDRAM in the package of the GW2AR-18 without a CPU
//
//   27 MHz -> rPLL (clk_wb, clk_wb / 2) -> wb_sdram (the OpenCores controller mc_top) <- wb_hostmem <- channel 0 of wb_uart_mux
//
// The host (tools/ddr3_test.py --id SD) reads, writes and self-tests the memory over the USB UART of the board (/dev/ttyUSB2 on samar, 921600 baud, channel 0
// of the multiplexer; channel 1 is an echo). The SDRAM pins have the names the Gowin tool knows for the embedded SDRAM (O_sdram_*, IO_sdram_dq) and need no
// location constraints. The memory is 2M x 32 (8 MB, 11 row bits, 8 column bits, 4 banks): WIDE = 1, the window of the SoC is 4 MB (ADDR_W = 22).
//
// LEDs (0 = lit): 0 SDRAM ready, 1 host command running, 2 PLL locked, 3 heartbeat, 4 framing error on the link (sticky), 5 link activity
// S1 (key[0], 1 = pressed) is the reset.
//
// Macros (the defs file of the target): NANO20K_SYS_CLOCK (Hz of clk_wb), NANO20K_LINK_BAUD, NANO20K_PLL_IDIV / FBDIV / ODIV; optional NANO20K_CACHE_AW (log2 of
// the cache lines, 0 = no cache) and NANO20K_BL. The I reply of the host tool then has the hits, misses and write-backs of the cache; `slow` counts the accesses of more than 62 clocks.
//______________________________________________________________________________
//
`ifndef NANO20K_CACHE_AW
`define NANO20K_CACHE_AW 0          // log2 of the lines of the write-back cache of wb_sdram, 0: none
`endif
`ifndef NANO20K_BL
`define NANO20K_BL 4                // burst length of the SDRAM = words per cache line (16 bytes with the 32-bit memory)
`endif

module nano20k_sdram
(
   input          clk27,
   input    [1:0] key,
   output   [5:0] led,
   output         uart_txd,
   input          uart_rxd,

   // the embedded SDRAM (names of the Gowin tool)
   output         O_sdram_clk,
   output         O_sdram_cke,
   output         O_sdram_cs_n,
   output         O_sdram_cas_n,
   output         O_sdram_ras_n,
   output         O_sdram_wen_n,
   output   [3:0] O_sdram_dqm,
   output  [10:0] O_sdram_addr,
   output   [1:0] O_sdram_ba,
   inout   [31:0] IO_sdram_dq
);

localparam SYSCLK = `NANO20K_SYS_CLOCK;
localparam ADDR_W = 22;

wire clk_wb, clk_mc, clk_ps, locked;
nano20k_sdram_pll pll (.clkin(clk27), .clk_wb(clk_wb), .clk_mc(clk_mc), .clk_ps(clk_ps), .locked(locked));

// reset: the PLL lock, the button S1, and a few clocks after the lock
reg [3:0] por = 4'd0;
reg       s1_a = 1'b0, s1_b = 1'b0;
always @(posedge clk_wb)
begin
   s1_a <= key[0]; s1_b <= s1_a;
   if (!locked || s1_b) por <= 4'd0;
   else if (por != 4'hF) por <= por + 1'b1;
end
wire rst = (por != 4'hF);

// ---- the memory
wire [ADDR_W-1:0] wb_adr;
wire [15:0]  wb_dat_w, wb_dat_r;
wire         wb_cyc, wb_stb, wb_we, wb_ack, ready;
wire [1:0]   wb_sel;
wire [15:0]  lat_max;
wire [31:0]  cnt_slow, cnt_hit, cnt_miss, cnt_evict;

`ifdef NANO20K_SDRC_GW
`ifndef NANO20K_SDRC_CLK
`define NANO20K_SDRC_CLK clk_ps        // the clock of the chip: clk_ps (CLKOUTP, NANO20K_PLL_PSDA), clk_wb or ~clk_wb
`endif
// the Gowin SDRAM controller IP with the cache (wb_sdram_gw); the chip gets clk_wb (no shift)
wb_sdram_gw #(.ADDR_W(ADDR_W), .CACHE_AW(`NANO20K_CACHE_AW), .BL(`NANO20K_BL), .SLOW_THR(62)) sdram
(
   .wb_clk_i(clk_wb), .sdram_clk_i(`NANO20K_SDRC_CLK), .rst_i(rst), .lock_i(1'b1),
   .adr_i(wb_adr), .dat_i(wb_dat_w), .dat_o(wb_dat_r), .cyc_i(wb_cyc), .stb_i(wb_stb), .we_i(wb_we), .sel_i(wb_sel), .ack_o(wb_ack),
   .ready_o(ready),
   .O_sdram_clk(O_sdram_clk), .O_sdram_cke(O_sdram_cke), .O_sdram_cs_n(O_sdram_cs_n), .O_sdram_cas_n(O_sdram_cas_n), .O_sdram_ras_n(O_sdram_ras_n),
   .O_sdram_wen_n(O_sdram_wen_n), .O_sdram_dqm(O_sdram_dqm), .O_sdram_addr(O_sdram_addr), .O_sdram_ba(O_sdram_ba), .IO_sdram_dq(IO_sdram_dq),
   .lat_max(lat_max), .cnt_slow(cnt_slow), .cnt_hit(cnt_hit), .cnt_miss(cnt_miss), .cnt_evict(cnt_evict)
);
`else
wire         sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n, sd_oe;
wire [3:0]   sd_dqm;
wire [12:0]  sd_a;
wire [1:0]   sd_ba;
wire [31:0]  sd_dq_o;

wb_sdram #(.ADDR_W(ADDR_W), .WIDE(1), .WB_HZ(SYSCLK), .CACHE_AW(`NANO20K_CACHE_AW), .BL(`NANO20K_BL), .SLOW_THR(62)) sdram
(
   .wb_clk_i(clk_wb), .mc_clk_i(clk_mc), .rst_i(rst),
   .adr_i(wb_adr), .dat_i(wb_dat_w), .dat_o(wb_dat_r), .cyc_i(wb_cyc), .stb_i(wb_stb), .we_i(wb_we), .sel_i(wb_sel), .ack_o(wb_ack),
   .ready_o(ready),
   .sd_cke(sd_cke), .sd_cs_n(sd_cs_n), .sd_ras_n(sd_ras_n), .sd_cas_n(sd_cas_n), .sd_we_n(sd_we_n), .sd_dqm(sd_dqm), .sd_a(sd_a), .sd_ba(sd_ba),
   .sd_dq_o(sd_dq_o), .sd_dq_oe(sd_oe), .sd_dq_i(IO_sdram_dq),
   .lat_max(lat_max), .cnt_slow(cnt_slow), .cnt_hit(cnt_hit), .cnt_miss(cnt_miss), .cnt_evict(cnt_evict)
);

assign O_sdram_clk   = clk_mc;
assign O_sdram_cke   = sd_cke;
assign O_sdram_cs_n  = sd_cs_n;
assign O_sdram_cas_n = sd_cas_n;
assign O_sdram_ras_n = sd_ras_n;
assign O_sdram_wen_n = sd_we_n;
assign O_sdram_dqm   = sd_dqm;
assign O_sdram_addr  = sd_a[10:0];
assign O_sdram_ba    = sd_ba;
assign IO_sdram_dq   = sd_oe ? sd_dq_o : 32'bz;
`endif

// ---- the link: channel 0 the host memory, channel 1 an echo
wire [15:0] mx_rx_data;
wire [1:0]  mx_rx_valid, mx_rx_ready, mx_tx_valid, mx_tx_ready;
wire [15:0] mx_tx_data;
wire        ferr;

wb_uart_mux #(.REFCLK(SYSCLK), .BAUD(`NANO20K_LINK_BAUD), .N_CH(2), .FIFO_AW(6)) mux
(
   .clk(clk_wb), .rst(rst),
   .rxd_i(uart_rxd), .txd_o(uart_txd),
   .rx_data_o(mx_rx_data), .rx_valid_o(mx_rx_valid), .rx_ready_i(mx_rx_ready),
   .tx_data_i(mx_tx_data), .tx_valid_i(mx_tx_valid), .tx_ready_o(mx_tx_ready),
   .rx_drops_o(), .tx_drops_o(), .ferr_o(ferr), .rst_req_o(), .pwr_req_o()
);

wire        hm_busy, hm_rx_ready, hm_tx_valid;
wire [7:0]  hm_tx_data;

wb_hostmem #(.ADDR_W(ADDR_W), .TX_GAP(SYSCLK / (`NANO20K_LINK_BAUD / 10) + 8), .ID("SD")) hostmem
(
   .clk(clk_wb), .rst(rst),
   .rx_data_i(mx_rx_data[7:0]), .rx_valid_i(mx_rx_valid[0]), .rx_ready_o(hm_rx_ready),
   .tx_data_o(hm_tx_data), .tx_valid_o(hm_tx_valid),
   .wb_adr_o(wb_adr), .wb_dat_o(wb_dat_w), .wb_dat_i(wb_dat_r), .wb_cyc_o(wb_cyc), .wb_stb_o(wb_stb),
   .wb_we_o(wb_we), .wb_sel_o(wb_sel), .wb_ack_i(wb_ack),
   .calib_i(ready), .hit_i(cnt_hit), .miss_i(cnt_miss), .evict_i(cnt_evict), .lat_max_i(lat_max), .slow_i(cnt_slow), .busy_o(hm_busy)
);

assign mx_tx_data  = {mx_rx_data[15:8], hm_tx_data};
assign mx_tx_valid = {mx_rx_valid[1], hm_tx_valid};
assign mx_rx_ready = {1'b1, hm_rx_ready};

// ---- LEDs
reg [26:0] hb;
reg        ferr_s;
reg [22:0] act;
always @(posedge clk_wb)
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
