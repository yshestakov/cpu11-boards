//
// cpu_adapt_vm3 - adapts the cpu11 vm3 Wishbone master (vm3_wb) to the
// internal bus of the library (22-bit address, 16-bit data, vector interrupts)
// SKELETON: does not instantiate the CPU yet.
//
module cpu_adapt_vm3 #(
   parameter ADDR_W = 22
)(
   input                wb_clk_i,
   input                wb_rst_i,
   output [ADDR_W-1:0]  wbm_adr_o,
   output [15:0]        wbm_dat_o,
   input  [15:0]        wbm_dat_i,
   output               wbm_cyc_o,
   output               wbm_stb_o,
   output               wbm_we_o,
   output [1:0]         wbm_sel_o,
   input                wbm_ack_i,
   input                irq_i,           // interrupt request
   input  [8:0]         ivec_i           // interrupt vector
);
assign wbm_adr_o = {ADDR_W{1'b0}};
assign wbm_dat_o = 16'h0000;
assign wbm_cyc_o = 1'b0;
assign wbm_stb_o = 1'b0;
assign wbm_we_o  = 1'b0;
assign wbm_sel_o = 2'b00;
endmodule
