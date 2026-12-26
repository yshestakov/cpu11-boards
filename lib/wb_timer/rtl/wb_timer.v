// SPDX-License-Identifier: MIT
//
// wb_timer - free-running 32-bit counters for measuring time (Wishbone B4 classic slave, 16-bit, answers in the same cycle)
//
// Registers (octal byte addresses; the word index = address[3:1]; a byte access to the odd address works as the word does):
//   0  CLK_L   read: bits 15:0 of the clock counter, and at the same moment bits 31:16 are latched into CLK_H
//              write (any value): clears both counters
//   2  CLK_H   read: bits 31:16 of the clock counter as latched by the last read of CLK_L (reading CLK_L then CLK_H is atomic)
//   4  BUS_L   read: bits 15:0 of the counter of the bus cycles of the CPU (a cycle = stb with ack), latches BUS_H
//   6  BUS_H   read: bits 31:16 as latched by the last read of BUS_L
//  010 KHZ     read: SYSCLK in kHz (50000 for 50 MHz), the unit of CLK: the time = CLK * 1000 / KHZ microseconds
// The clock counter wraps after 2**32 / SYSCLK seconds (86 s at 50 MHz). Both count from reset; the debug module's cycles count too.
//
module wb_timer #(
   parameter ADDR_W = 22,            // internal bus address width (bytes)
   parameter SYSCLK = 50000000       // Hz, only reported in KHZ
)(
   input                wb_clk_i,
   input                wb_rst_i,
   input  [ADDR_W-1:0]  wb_adr_i,
   input  [15:0]        wb_dat_i,
   output reg [15:0]    wb_dat_o,
   input                wb_cyc_i,
   input                wb_stb_i,
   input                wb_we_i,
   input  [1:0]         wb_sel_i,
   output               wb_ack_o,

   input                bus_cycle_i     // one clock pulse per bus cycle of the CPU
);
reg [31:0] clk_cnt, bus_cnt;
reg [15:0] clk_h, bus_h;

wire       sel  = wb_cyc_i & wb_stb_i;
wire [2:0] reg_n = wb_adr_i[3:1];
wire       rd   = sel & ~wb_we_i;
wire       clr  = sel & wb_we_i & (reg_n == 3'd0);

always @(posedge wb_clk_i)
begin
   if (wb_rst_i | clr)
   begin
      clk_cnt <= 32'd0;
      bus_cnt <= 32'd0;
   end
   else
   begin
      clk_cnt <= clk_cnt + 1'b1;
      if (bus_cycle_i) bus_cnt <= bus_cnt + 1'b1;
   end
   if (rd & (reg_n == 3'd0)) clk_h <= clk_cnt[31:16];
   if (rd & (reg_n == 3'd2)) bus_h <= bus_cnt[31:16];
end

always @*
   case (reg_n)
   3'd0:    wb_dat_o = clk_cnt[15:0];
   3'd1:    wb_dat_o = clk_h;
   3'd2:    wb_dat_o = bus_cnt[15:0];
   3'd3:    wb_dat_o = bus_h;
   3'd4:    wb_dat_o = SYSCLK / 1000;
   default: wb_dat_o = 16'h0000;
   endcase

assign wb_ack_o = sel;
endmodule
