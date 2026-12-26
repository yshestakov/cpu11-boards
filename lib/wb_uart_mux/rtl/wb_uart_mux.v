// SPDX-License-Identifier: MIT
//
// wb_uart_mux - carries N_CH byte-stream channels over one serial link (8N1)
//
// Frame format (both directions), ESC is a parameter (default 0x10, DLE):
//   data byte        any byte except ESC, belongs to the current channel
//   ESC ESC          a data byte equal to ESC
//   ESC 0x80+n       select the channel n (n < N_CH) for the following data
//   ESC 0xFF         resync: the current channel becomes 0
//   ESC 0xFE         warm reset request:  rst_req_o is high for PULSE_CLKS clocks
//   ESC 0xFD         power reset request: pwr_req_o is high for PULSE_CLKS clocks
//   ESC 0xFC         asks the multiplexer to resync its own direction: it sends ESC 0xFF
//                    (when idle) and continues with channel 0
//   ESC <other>      ignored
// The commands do not change the current channel (except the resync), so they may be
// sent in the middle of any data stream. rst_req_o / pwr_req_o are for the reset
// controller (wb_rst sup_rst_i / sup_pwr_i) instead of the physical buttons.
// After reset the current channel is 0 in both directions. The multiplexer sends
// ESC 0xFF first after reset, so the host knows the link has just been (re)started.
// ESC must be below 0x80.
//
// Channel side (n = channel number, bits [8n+7:8n]):
//   rx_*  bytes from the host, to the channel;    valid/ready handshake
//   tx_*  bytes from the channel, to the host;    tx_ready_o is always 1: a byte
//         that does not fit into the per-channel FIFO is dropped and counted
// A byte from the host for a channel with a full FIFO is dropped and counted too.
// The counters (saturate at 255, cleared by reset) are outputs for the supervisor.
//
// Directions toward the host are served round robin, a channel keeps the link for up to
// 16 bytes in a row, a switch costs two bytes (ESC, 0x80+n).
//
module wb_uart_mux #(
   parameter REFCLK  = 100000000,   // system clock, Hz
   parameter BAUD    = 921600,      // link baud rate
   parameter ESC     = 8'h10,       // escape byte, < 0x80
   parameter N_CH    = 3,           // number of channels
   parameter FIFO_AW = 6,           // FIFO size per channel and direction: 2**FIFO_AW bytes
   parameter PULSE_CLKS = 16        // width of the reset request pulses, clocks (1..255)
)(
   input                   clk,
   input                   rst,

   input                   rxd_i,      // serial link
   output                  txd_o,

   output [8*N_CH-1:0]     rx_data_o,  // to the channels
   output [N_CH-1:0]       rx_valid_o,
   input  [N_CH-1:0]       rx_ready_i,

   input  [8*N_CH-1:0]     tx_data_i,  // from the channels
   input  [N_CH-1:0]       tx_valid_i,
   output [N_CH-1:0]       tx_ready_o,

   output [8*N_CH-1:0]     rx_drops_o, // dropped host->channel bytes per channel
   output [8*N_CH-1:0]     tx_drops_o, // dropped channel->host bytes per channel
   output reg              ferr_o,     // framing error on the link (1 clock pulse)

   output                  rst_req_o,  // warm reset request (ESC 0xFE)
   output                  pwr_req_o   // power reset request (ESC 0xFD)
);
localparam BIT_CLKS = (REFCLK/BAUD) < 4 ? 4 : (REFCLK/BAUD);
localparam CHW      = log2(N_CH);

//______________________________________________________________________________
//
// Link
//
wire [7:0]  urx_data;
wire        urx_valid, urx_ferr;
reg  [7:0]  utx_data;
reg         utx_go;
wire        utx_busy;

wb_ser_rx #(.BIT_CLKS(BIT_CLKS)) srx
   (.clk(clk), .rst(rst), .rxd_i(rxd_i), .data_o(urx_data), .valid_o(urx_valid), .ferr_o(urx_ferr));
wb_ser_tx #(.BIT_CLKS(BIT_CLKS)) stx
   (.clk(clk), .rst(rst), .data_i(utx_data), .start_i(utx_go), .busy_o(utx_busy), .txd_o(txd_o));

always @(posedge clk) ferr_o <= urx_ferr;

//______________________________________________________________________________
//
// Host -> channels: decoder
//
reg  [CHW-1:0] rx_ch;
reg            st_esc;
wire           do_push = urx_valid & (st_esc ? (urx_data == ESC) : (urx_data != ESC));

wire           cmd_ok  = urx_valid & st_esc;
wire           cmd_rst = cmd_ok & (urx_data == 8'hFE);
wire           cmd_pwr = cmd_ok & (urx_data == 8'hFD);
wire           cmd_syn = cmd_ok & (urx_data == 8'hFC);
reg  [7:0]     rst_cnt, pwr_cnt;
reg            syn_req;
wire           syn_ack;

assign rst_req_o = (rst_cnt != 0);
assign pwr_req_o = (pwr_cnt != 0);

always @(posedge clk)
begin
   if (rst)
   begin
      rst_cnt <= 0;
      pwr_cnt <= 0;
      syn_req <= 1'b0;
   end
   else
   begin
      if (cmd_rst) rst_cnt <= PULSE_CLKS; else if (rst_cnt != 0) rst_cnt <= rst_cnt - 1'b1;
      if (cmd_pwr) pwr_cnt <= PULSE_CLKS; else if (pwr_cnt != 0) pwr_cnt <= pwr_cnt - 1'b1;
      if (cmd_syn) syn_req <= 1'b1; else if (syn_ack) syn_req <= 1'b0;
   end
end

always @(posedge clk)
begin
   if (rst)
   begin
      rx_ch  <= 0;
      st_esc <= 1'b0;
   end
   else
      if (urx_valid)
         if (st_esc)
         begin
            st_esc <= 1'b0;
            if (urx_data == 8'hFF)
               rx_ch <= 0;
            else
               if (urx_data[7] && urx_data[6:0] < N_CH)
                  rx_ch <= urx_data[CHW-1:0];
         end
         else
            if (urx_data == ESC)
               st_esc <= 1'b1;
end

wire [N_CH-1:0] rf_full, rf_empty;
reg  [7:0]      rdrop [0:N_CH-1];
reg  [7:0]      tdrop [0:N_CH-1];
wire [7:0]      rf_dout [0:N_CH-1];
wire [7:0]      tf_dout [0:N_CH-1];
wire [N_CH-1:0] tf_full, tf_empty;
wire [N_CH-1:0] tf_rd;

genvar g;
generate
   for (g = 0; g < N_CH; g = g + 1)
   begin : ch
      wire wr = do_push & (rx_ch == g) & ~rf_full[g];
      wb_byte_fifo #(.AW(FIFO_AW)) rf
         (.clk(clk), .rst(rst), .din(urx_data), .wr(wr), .full(rf_full[g]),
          .dout(rf_dout[g]), .rd(rx_valid_o[g] & rx_ready_i[g]), .empty(rf_empty[g]));
      assign rx_valid_o[g]          = ~rf_empty[g];
      assign rx_data_o[8*g +: 8]    = rf_dout[g];
      assign rx_drops_o[8*g +: 8]   = rdrop[g];

      always @(posedge clk)
         if (rst) rdrop[g] <= 8'h00;
         else if (do_push & (rx_ch == g) & rf_full[g] & (rdrop[g] != 8'hFF))
            rdrop[g] <= rdrop[g] + 1'b1;

      //
      // channel -> host FIFO
      //
      wire twr = tx_valid_i[g] & ~tf_full[g];
      wb_byte_fifo #(.AW(FIFO_AW)) tf
         (.clk(clk), .rst(rst), .din(tx_data_i[8*g +: 8]), .wr(twr), .full(tf_full[g]),
          .dout(tf_dout[g]), .rd(tf_rd[g]), .empty(tf_empty[g]));
      assign tx_ready_o[g]          = 1'b1;
      assign tx_drops_o[8*g +: 8]   = tdrop[g];

      always @(posedge clk)
         if (rst) tdrop[g] <= 8'h00;
         else if (tx_valid_i[g] & tf_full[g] & (tdrop[g] != 8'hFF))
            tdrop[g] <= tdrop[g] + 1'b1;
   end
endgenerate

//______________________________________________________________________________
//
// Channels -> host: arbiter and encoder
//
localparam [2:0] S_ESC0 = 0, S_FF = 1, S_IDLE = 2, S_SELE = 3, S_SELC = 4, S_DATA = 5, S_DATA2 = 6;

reg  [2:0]     st;
reg  [CHW-1:0] tx_ch;         // channel the host currently expects
reg  [CHW-1:0] cur;           // channel being served
reg  [4:0]     burst;
reg            found;
reg  [CHW-1:0] pick;
reg  [7:0]     held;
integer        k;
reg  [CHW:0]   idx;

// next channel having data: start at the current one while the burst lasts
always @*
begin
   found = 1'b0;
   pick  = tx_ch;
   for (k = 0; k < N_CH; k = k + 1)
   begin
      idx = (burst < 16 ? tx_ch : tx_ch + 1'b1) + k;
      if (idx >= N_CH) idx = idx - N_CH;
      if (!found && !tf_empty[idx[CHW-1:0]])
      begin
         found = 1'b1;
         pick  = idx[CHW-1:0];
      end
   end
end

wire can_send = ~utx_busy & ~utx_go;
assign syn_ack = (st == S_IDLE) & syn_req;
// the byte is popped at the same clock edge as it is taken, so the next arbitration sees the new state
assign tf_rd = ((st == S_DATA) & can_send) ? ({{(N_CH-1){1'b0}}, 1'b1} << cur) : {N_CH{1'b0}};

always @(posedge clk)
begin
   utx_go <= 1'b0;
   if (rst)
   begin
      st    <= S_ESC0;
      tx_ch <= 0;
      cur   <= 0;
      burst <= 0;
   end
   else
      case (st)
      S_ESC0:
         if (can_send) begin utx_data <= ESC; utx_go <= 1'b1; st <= S_FF; end
      S_FF:
         if (can_send) begin utx_data <= 8'hFF; utx_go <= 1'b1; st <= S_IDLE; end
      S_IDLE:
         if (syn_req)
         begin
            tx_ch <= 0;                       // ESC 0xFF follows, the host continues with channel 0
            burst <= 0;
            st    <= S_ESC0;
         end
         else
         if (found)
         begin
            cur <= pick;
            if (pick != tx_ch) begin st <= S_SELE; burst <= 0; end
            else st <= S_DATA;
         end
      S_SELE:
         if (can_send) begin utx_data <= ESC; utx_go <= 1'b1; st <= S_SELC; end
      S_SELC:
         if (can_send)
         begin
            utx_data <= {1'b1, {(7-CHW){1'b0}}, cur};
            utx_go   <= 1'b1;
            tx_ch    <= cur;
            st       <= S_DATA;
         end
      S_DATA:
         if (can_send)
         begin
            utx_data     <= tf_dout[cur];
            utx_go       <= 1'b1;
            held         <= tf_dout[cur];
            if (burst != 5'd31) burst <= burst + 1'b1;
            st <= (tf_dout[cur] == ESC) ? S_DATA2 : S_IDLE;
         end
      S_DATA2:
         if (can_send) begin utx_data <= held; utx_go <= 1'b1; st <= S_IDLE; end
      default: st <= S_ESC0;
      endcase
end

function integer log2(input integer value);
   begin
      value = value - 1;
      for (log2=0; value>0; log2=log2+1)
         value = value >> 1;
      if (log2 == 0) log2 = 1;
   end
endfunction
endmodule
