//
// cpu_adapt_t11 - adapts the cpu11 t11 Wishbone master (t11_wb) to the
// internal bus of the library (22-bit flat address, 16-bit data, vector
// interrupts of wb_vic). Port list is common to all cpu_adapt_* modules.
// SKELETON: does not instantiate the CPU yet.
//
// start_i / boot_i: start_i[2:0]: BSEL pins, start address selector sampled at reset (000 140000, 001 100000, 010 040000,
//   011 020000, 100 010000, 101 000000, 110 173000, 111 172000); boot_i unused
//
module cpu_adapt_t11 #(
   parameter ADDR_W = 22
)(
   input                clk_p_i,       // processor clock, positive
   input                clk_n_i,       // processor clock, negative
   input                clk_slow_i,    // slow clock simulation mode
   input                clk_ena_i,     // slow clock strobe
                                       //
   output               init_o,        // peripheral reset
   input                dclo_i,        // processor reset
   input                aclo_i,        // power fail
   input                halt_i,        // halt request
   input                evnt_i,        // timer event
   input  [7:4]         irq_i,         // vectored interrupt requests (wb_vic)
   input  [15:0]        start_i,       // start address / configuration word
   input  [1:0]         boot_i,        // boot mode
                                       //
   output [ADDR_W-1:0]  wbm_adr_o,
   output [15:0]        wbm_dat_o,
   input  [15:0]        wbm_dat_i,
   output               wbm_cyc_o,
   output               wbm_we_o,
   output [1:0]         wbm_sel_o,
   output               wbm_stb_o,
   input                wbm_ack_i,
                                       //
   input  [15:0]        wbi_dat_i,     // interrupt vector (wb_vic)
   input                wbi_ack_i,
   output               wbi_stb_o,
   output               wbi_una_o,
                                       //
   input  [3:0]         wbs_adr_i,     // slave port: the CPU's own register block (17777700..17777717)
   input  [15:0]        wbs_dat_i,     //   used by vm1, tied off in the other adapters
   output [15:0]        wbs_dat_o,
   input                wbs_cyc_i,
   input                wbs_we_i,
   input                wbs_stb_i,
   output               wbs_ack_o
);
assign init_o    = 1'b0;
assign wbm_adr_o = {ADDR_W{1'b0}};
assign wbm_dat_o = 16'h0000;
assign wbm_cyc_o = 1'b0;
assign wbm_we_o  = 1'b0;
assign wbm_sel_o = 2'b00;
assign wbm_stb_o = 1'b0;
assign wbi_stb_o = 1'b0;
assign wbi_una_o = 1'b0;
assign wbs_dat_o = 16'h0000;
assign wbs_ack_o = 1'b0;
endmodule
