// SPDX-License-Identifier: MIT
//
// SDRAM_controller_top_SIP (model) - a behavioural stand-in, with the module name and the ports of the IP, for the user interface of the Gowin SDRAM controller for the embedded SDRAM of the GW2AR-18
// (SDRAM_controller_top_SIP, Gowin IP: encrypted, not part of this repository), for simulation. It copies the behaviour that was observed on a
// gate-level simulation of the controller (at the cycle of the command = cycle 0) against a Micron 2M x 32 SDRAM model:
//
//   - a command is a one clock low pulse of I_sdrc_wr_n or I_sdrc_rd_n while O_sdrc_busy_n is high; I_sdrc_addr = {bank[1:0], row[10:0], column[7:0]} (a word of 32 bit),
//     I_sdrc_data_len = the number of words - 1
//   (the clock n is the clock whose rising edge samples a signal: "in clock n" means "seen by the master at the rising edge n")
//   - O_sdrc_busy_n stays high for 3 more clocks, O_sdrc_wrd_ack is high in clock 3 and O_sdrc_busy_n low from clock 4. A new command may be issued only after that
//     and when O_sdrc_busy_n is high again (after the command: wait for the pulse, then for busy_n)
//   - write: the data words come in the clocks 0, 1 .. len (one word per clock, the first in the clock of the command)
//   - read:  O_sdrc_rd_valid is high in the clocks 13 .. 13 + len with the words on O_sdrc_data; O_sdrc_busy_n is high again in clock 14 + len
//   - write: O_sdrc_busy_n is high again in clock 16 + len
//   - O_sdrc_init_done after INIT_CLKS clocks
// It has no refresh and no timing violations; the real controller takes time for the refresh now and then and its latency depends on the row and bank of the access
// (not modelled). Only the lower 2**ADDR_BITS words are stored (the window of the SoC).
//
module SDRAM_controller_top_SIP #(
   parameter INIT_CLKS = 500,
   parameter ADDR_BITS = 20
)(
   // the SDRAM side (the names of the Gowin tool for the embedded SDRAM); not modelled, driven to idle values
   output        O_sdram_clk,
   output        O_sdram_cke,
   output        O_sdram_cs_n,
   output        O_sdram_cas_n,
   output        O_sdram_ras_n,
   output        O_sdram_wen_n,
   output [3:0]  O_sdram_dqm,
   output [10:0] O_sdram_addr,
   output [1:0]  O_sdram_ba,
   inout  [31:0] IO_sdram_dq,
   // the user side
   input         I_sdrc_rst_n,
   input         I_sdrc_clk,
   input         I_sdram_clk,
   input         I_sdrc_selfrefresh,
   input         I_sdrc_power_down,
   input         I_sdrc_wr_n,
   input         I_sdrc_rd_n,
   input  [20:0] I_sdrc_addr,
   input  [7:0]  I_sdrc_data_len,
   input  [3:0]  I_sdrc_dqm,
   input  [31:0] I_sdrc_data,
   output reg [31:0] O_sdrc_data,
   output reg    O_sdrc_init_done,
   output reg    O_sdrc_busy_n,
   output reg    O_sdrc_rd_valid,
   output reg    O_sdrc_wrd_ack
);
assign O_sdram_clk   = I_sdram_clk;
assign O_sdram_cke   = 1'b1;
assign O_sdram_cs_n  = 1'b1;
assign O_sdram_cas_n = 1'b1;
assign O_sdram_ras_n = 1'b1;
assign O_sdram_wen_n = 1'b1;
assign O_sdram_dqm   = 4'd0;
assign O_sdram_addr  = 11'd0;
assign O_sdram_ba    = 2'd0;
assign IO_sdram_dq   = 32'bz;

reg [31:0] mem [0:(1 << ADDR_BITS) - 1];
integer    i;
initial for (i = 0; i < (1 << ADDR_BITS); i = i + 1) mem[i] = 32'hxxxxxxxx;

integer    init_cnt;
integer    t;                       // clocks since the command, -1: none
reg        is_wr;
reg [20:0] a;
integer    len;
integer    wcount;

always @(posedge I_sdrc_clk or negedge I_sdrc_rst_n)
begin
   if (!I_sdrc_rst_n)
   begin
      O_sdrc_init_done <= 1'b0; O_sdrc_busy_n <= 1'b1; O_sdrc_rd_valid <= 1'b0; O_sdrc_wrd_ack <= 1'b0; O_sdrc_data <= 32'hxxxxxxxx;
      init_cnt = 0; t = -1; is_wr = 1'b0; a = 0; len = 0;
   end
   else
   begin
      O_sdrc_rd_valid <= 1'b0;
      O_sdrc_wrd_ack  <= 1'b0;
      if (!O_sdrc_init_done)
      begin
         init_cnt = init_cnt + 1;
         if (init_cnt >= INIT_CLKS) O_sdrc_init_done <= 1'b1;
      end
      else if (t >= 0)
      begin
         // the clock t of a command: the command was sampled in clock 0
         t = t + 1;
         if (is_wr)
         begin
            if (t <= len)                                     // the data of the clocks 1 .. len (the clock 0 was taken with the command)
            begin
               if (a[ADDR_BITS-1:0] + t < (1 << ADDR_BITS)) mem[a[ADDR_BITS-1:0] + t] = merge(mem[a[ADDR_BITS-1:0] + t], I_sdrc_data, I_sdrc_dqm);
            end
            if (t == 2) O_sdrc_wrd_ack <= 1'b1;
            if (t == 3) O_sdrc_busy_n <= 1'b0;
            if (t == 15 + len) begin O_sdrc_busy_n <= 1'b1; t = -1; end
         end
         else
         begin
            if (t == 2) O_sdrc_wrd_ack <= 1'b1;
            if (t == 3) O_sdrc_busy_n <= 1'b0;
            if (t >= 12 && t <= 12 + len) begin O_sdrc_rd_valid <= 1'b1; O_sdrc_data <= mem[a[ADDR_BITS-1:0] + (t - 12)]; end
            if (t == 13 + len) begin O_sdrc_busy_n <= 1'b1; t = -1; end
         end
      end
      if (O_sdrc_init_done && t < 0 && O_sdrc_busy_n && (!I_sdrc_wr_n || !I_sdrc_rd_n))
      begin
         t = 0; is_wr = !I_sdrc_wr_n; a = I_sdrc_addr; len = I_sdrc_data_len;
         if (!I_sdrc_wr_n && a[ADDR_BITS-1:0] < (1 << ADDR_BITS)) mem[a[ADDR_BITS-1:0]] = merge(mem[a[ADDR_BITS-1:0]], I_sdrc_data, I_sdrc_dqm);
      end
   end
end

// a byte of the word is not written when its mask bit (I_sdrc_dqm) is 1 (assumed: the mask works as the DQM of the chip)
function [31:0] merge(input [31:0] old, input [31:0] new_, input [3:0] m);
begin
   merge = { m[3] ? old[31:24] : new_[31:24], m[2] ? old[23:16] : new_[23:16], m[1] ? old[15:8] : new_[15:8], m[0] ? old[7:0] : new_[7:0] };
end
endfunction

endmodule
