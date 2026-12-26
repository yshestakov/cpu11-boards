// SPDX-License-Identifier: MIT
//
// wb_gpio - two 16-bit output registers (the display registers of wbc_<cpu>)
//
// Behaviour of the register block of the old SoCs (xen/lib/wbc_vm2.v):
//  - a write with adr[SEL_BIT] = 0 loads reg0, with adr[SEL_BIT] = 1 loads reg1 (SEL_BIT = 0 by default) (both
//    take the whole write data bus, so reg1 is only reachable by byte-odd writes)
//  - reads return zero, the access is acknowledged at once (combinationally)
//  - wb_rst_i clears both registers
//  - SNOOP = 1: the block sits in an address range that another slave (the CPU registers of vm1)
//    acknowledges; this one only latches the writes and returns zero data without acknowledging
//
module wb_gpio #(
   parameter ADDR_W = 22,
   parameter SNOOP  = 0,              // 1 - only watch the writes, never acknowledge (the CPU answers)
   parameter SEL_BIT = 0              // address bit that selects register 1 (0: odd byte address, 1: vm3)
)(
   input                wb_clk_i,
   input                wb_rst_i,
   input  [ADDR_W-1:0]  wb_adr_i,
   input  [15:0]        wb_dat_i,
   output [15:0]        wb_dat_o,
   input                wb_cyc_i,
   input                wb_stb_i,
   input                wb_we_i,
   input  [1:0]         wb_sel_i,
   output               wb_ack_o,

   output reg [15:0]    gpio0_o,
   output reg [15:0]    gpio1_o
);
always @(posedge wb_clk_i)
begin
   if (wb_rst_i)
   begin
      gpio0_o <= 16'o000000;
      gpio1_o <= 16'o000000;
   end
   else
   begin
      if (wb_stb_i & ~wb_adr_i[SEL_BIT] & wb_we_i) gpio0_o <= wb_dat_i;
      if (wb_stb_i &  wb_adr_i[SEL_BIT] & wb_we_i) gpio1_o <= wb_dat_i;
   end
end

assign wb_dat_o = 16'o000000;
assign wb_ack_o = wb_stb_i & ~SNOOP[0];
endmodule
