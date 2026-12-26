// SPDX-License-Identifier: MIT
//
// wb_uart_vc - virtual console channel, DL11-compatible registers, byte stream side
//
// Register interface, interrupts and flags follow wb_uart (wbc_uart of cpu11), the
// serial line is replaced by two byte streams, so the channel can be carried by
// wb_uart_mux:
//   tx_*  bytes written by the PDP-11 to XBUF, towards the host
//   rx_*  bytes from the host, towards the PDP-11 (RBUF)
//
// Registers (wb_adr_i[2:1]): 00 RCSR (177560)  01 RBUF (177562)
//                            10 XCSR (177564)  11 XBUF (177566)
//   RCSR: [7] done  [6] interrupt enable  [12] overrun  [15] parity error (always 0)
//         [0] break received (always 0)
//   XCSR: [7] ready [6] interrupt enable  [2] maintenance (loopback)  [0] break (stored)
//
// Pacing: with PACE = 1 a character takes CHAR_BITS bit times of BAUD at REFCLK in
// both directions (a byte is moved from XBUF to the stream, and accepted from the
// stream into RBUF, at most once per character time), so software that depends on the
// character timing of the real UART behaves as at the emulated speed. PACE = 0
// removes the delay (one byte per clock).
//
// Differences from wb_uart: no serial line, no cfg_* inputs, no parity or break
// reception, the break bit of XCSR is only stored.
//
module wb_uart_vc #(
   parameter REFCLK    = 100000000,   // system clock, Hz
   parameter BAUD      = 115200,      // emulated baud rate
   parameter CHAR_BITS = 10,          // bit times per character (start + data + stop)
   parameter PACE      = 1            // 1 - emulate the character time
)(
   input                wb_clk_i,   // system clock
   input                wb_rst_i,   // peripheral reset
                                    //
   input  [2:0]         wb_adr_i,   //
   input  [15:0]        wb_dat_i,   //
   output reg [15:0]    wb_dat_o,   //
   input                wb_cyc_i,   //
   input                wb_we_i,    //
   input                wb_stb_i,   //
   output reg           wb_ack_o,   //
                                    //
   output [7:0]         tx_data_o,  // byte to the host
   output               tx_valid_o, //
   input                tx_ready_i, //
                                    //
   input  [7:0]         rx_data_i,  // byte from the host
   input                rx_valid_i, //
   output               rx_ready_o, //
                                    //
   output reg           tx_irq_o,   // tx interrupt request
   input                tx_ack_i,   //
   output reg           rx_irq_o,   // rx interrupt request
   input                rx_ack_i,   //
                                    //
                                    // debug, read only: {tx request memory, rx_irq, tx_irq, rx flag, rx IE, tx flag, tx IE}
   output [6:0]         dbg_o
);
assign dbg_o = {tx_irq_edge[1], rx_irq_o, tx_irq_o, rx_csr_flg, rx_csr_ie, tx_csr_flg, tx_csr_ie};

localparam BIT_CLKS  = (REFCLK/BAUD) < 1 ? 1 : (REFCLK/BAUD);
localparam CHAR_CLKS = PACE ? BIT_CLKS*CHAR_BITS : 1;
localparam CW        = log2(CHAR_CLKS+1);

reg   [1:0]    tx_irq_edge, rx_irq_edge;
wire           rx_csr_wstb, rx_rbr_rstb;
wire           tx_csr_wstb, tx_thr_wstb;

wire  [15:0]   tx_csr, rx_csr;
reg            tx_csr_ie, tx_csr_flg, tx_csr_tst, tx_csr_brk;
reg   [7:0]    tx_thr;
reg   [CW-1:0] tx_cnt;                    // transmitter busy time left
reg   [7:0]    rx_rbr;
reg            rx_csr_ie, rx_csr_flg, rx_csr_ovf;
reg   [CW-1:0] rx_cnt;                    // receiver busy time left

wire           tx_start, rx_load;
wire           rx_take_busy;
wire  [7:0]    rx_byte;
wire           rx_take;

//______________________________________________________________________________
//
assign tx_csr = 16'o000000 | (tx_csr_flg<<7) | (tx_csr_ie<<6) | (tx_csr_brk<<0) | (tx_csr_tst<<2);
assign rx_csr = 16'o000000 | (rx_csr_flg<<7) | (rx_csr_ie<<6) | (rx_csr_ovf<<12);

assign rx_csr_wstb = wb_cyc_i & wb_stb_i &  wb_we_i &  wb_ack_o & (wb_adr_i[2:1] == 2'b00);
assign rx_rbr_rstb = wb_cyc_i & wb_stb_i & ~wb_we_i & ~wb_ack_o & (wb_adr_i[2:1] == 2'b01);
assign tx_csr_wstb = wb_cyc_i & wb_stb_i &  wb_we_i &  wb_ack_o & (wb_adr_i[2:1] == 2'b10);
assign tx_thr_wstb = wb_cyc_i & wb_stb_i &  wb_we_i &  wb_ack_o & (wb_adr_i[2:1] == 2'b11);

always @(posedge wb_clk_i or posedge wb_rst_i)
begin
   if (wb_rst_i)
      wb_dat_o <= 16'h0000;
   else
      if (wb_cyc_i & wb_stb_i & ~wb_ack_o)
         case(wb_adr_i[2:1])
            2'b00:   wb_dat_o <= rx_csr;  // 177560
            2'b01:   wb_dat_o <= {8'h00, rx_rbr}; // 177562
            2'b10:   wb_dat_o <= tx_csr;  // 177564
            default: wb_dat_o <= 16'o000000;
         endcase
end

always @(posedge wb_clk_i)
   wb_ack_o <= wb_cyc_i & wb_stb_i & ~wb_ack_o;

always @(posedge wb_clk_i or posedge wb_rst_i)
begin
   if (wb_rst_i)
   begin
      rx_csr_ie  <= 1'b0;
      tx_csr_ie  <= 1'b0;
      tx_csr_tst <= 1'b0;
      tx_csr_brk <= 1'b0;
   end
   else
   begin
      if (rx_csr_wstb)
         rx_csr_ie <= wb_dat_i[6];

      if (tx_csr_wstb)
      begin
         tx_csr_ie  <= wb_dat_i[6];
         tx_csr_tst <= wb_dat_i[2];
         tx_csr_brk <= wb_dat_i[0];
      end
   end
end

//______________________________________________________________________________
//
// Interrupts, as in wb_uart
//
always @(posedge wb_clk_i or posedge wb_rst_i)
begin
   if (wb_rst_i)
   begin
      rx_irq_edge <= 2'b00;
      tx_irq_edge <= 2'b00;
      tx_irq_o    <= 1'b0;
      rx_irq_o    <= 1'b0;
   end
   else
   begin
      rx_irq_edge[0] <= rx_csr_flg & rx_csr_ie;
      if (rx_csr_flg & rx_csr_ie & ~rx_irq_edge[0])
         rx_irq_edge[1] <= 1'b1;
      else
         if (rx_ack_i | rx_rbr_rstb)
            rx_irq_edge[1] <= 1'b0;

      tx_irq_edge[0] <= tx_csr_flg & tx_csr_ie;
      if (tx_csr_flg & tx_csr_ie & ~tx_irq_edge[0])
         tx_irq_edge[1] <= 1'b1;
      else
         if (tx_ack_i)
            tx_irq_edge[1] <= 1'b0;

      if (rx_ack_i)
         rx_irq_o <= 1'b0;
      else
         rx_irq_o <= rx_irq_edge[1] & rx_csr_flg & rx_csr_ie;

      if (tx_ack_i)
         tx_irq_o <= 1'b0;
      else
         tx_irq_o <= tx_irq_edge[1] & tx_csr_flg & tx_csr_ie;
   end
end

//______________________________________________________________________________
//
// Transmitter: XBUF -> stream (or the receiver in the maintenance mode)
//
// A byte written to XBUF waits until the previous character time is over, then is
// moved out; the ready flag is set again when it leaves XBUF (as in wb_uart).
//
assign tx_start   = ~tx_csr_flg & (tx_cnt == 0) & (tx_csr_tst ? ~rx_take_busy : tx_ready_i);
assign tx_valid_o = ~tx_csr_flg & (tx_cnt == 0) & ~tx_csr_tst;
assign tx_data_o  = tx_thr;

// maintenance mode: the byte goes to the receiver path, which must be free
assign rx_take_busy = (rx_cnt != 0);

always @(posedge wb_clk_i or posedge wb_rst_i)
begin
   if (wb_rst_i)
   begin
      tx_csr_flg <= 1'b1;
      tx_thr     <= 8'h00;
      tx_cnt     <= 0;
   end
   else
   begin
      if (tx_cnt != 0)
         tx_cnt <= tx_cnt - 1'b1;

      if (tx_thr_wstb)
      begin
         tx_csr_flg <= 1'b0;
         tx_thr     <= wb_dat_i[7:0];
      end
      else
         if (tx_start)
         begin
            tx_csr_flg <= 1'b1;
            tx_cnt     <= CHAR_CLKS[CW-1:0] - 1'b1;
         end
   end
end

//______________________________________________________________________________
//
// Receiver: stream (or the transmitter in the maintenance mode) -> RBUF
//
wire   tx_loop = tx_start & tx_csr_tst;
assign rx_byte = tx_loop ? tx_thr : rx_data_i;
assign rx_load = tx_loop | (rx_valid_i & rx_ready_o);
assign rx_ready_o = (rx_cnt == 0) & ~tx_csr_tst;
assign rx_take = rx_load;

always @(posedge wb_clk_i or posedge wb_rst_i)
begin
   if (wb_rst_i)
   begin
      rx_csr_flg <= 1'b0;
      rx_csr_ovf <= 1'b0;
      rx_rbr     <= 8'h00;
      rx_cnt     <= 0;
   end
   else
   begin
      if (rx_cnt != 0)
         rx_cnt <= rx_cnt - 1'b1;

      if (rx_load)
      begin
         rx_csr_flg <= 1'b1;
         rx_rbr     <= rx_byte;
         rx_csr_ovf <= rx_csr_flg;
         rx_cnt     <= CHAR_CLKS[CW-1:0] - 1'b1;
      end
      else
         if (rx_rbr_rstb)
         begin
            rx_csr_flg <= 1'b0;
            rx_csr_ovf <= 1'b0;
         end
   end
end

function integer log2(input integer value);
   for (log2=0; value>0; log2=log2+1)
      value = value >> 1;
endfunction
endmodule
