//
// wb_uart - Wishbone B4 classic slave (SKELETON, no function yet)
//
// UART with Wishbone interface (baud and clock as parameters)
//
module wb_uart #(
   parameter ADDR_W = 22             // internal bus address width (bytes)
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
   output               wb_ack_o
);
assign wb_dat_o = 16'h0000;
assign wb_ack_o = wb_cyc_i & wb_stb_i;
endmodule
