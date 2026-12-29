// SPDX-License-Identifier: MIT
//
// wb_arb - two Wishbone masters on one bus, fixed priority for master 0 (the CPU), used by wb_soc with DMA = 1 (the copy engine of wb_sdio, docs/wb-sdcopy.md)
//
// Master 1 (the engine) gets the bus in the clock after it sees m0_cyc = 0 (the CPU has no cycle open: a read-modify-write holds cyc with stb low between its
// two accesses, so the test is on cyc, not on stb), and keeps it until the acknowledge of its access, or until it drops cyc. Master 0 meanwhile waits (its cyc / stb stay high,
// m0_ack_o stays low; the bus timer of the CPU is held by m1_gnt_o in wb_soc). The grant is a flip-flop; master 1's address, data and controls go to the bus through a multiplexer.
// A master gets only the acknowledge of its own access. Master 1's two writes in a row (cyc high, stb high) are two cycles with a clock between them (the grant is released
// by the first acknowledge, and taken again only if the CPU has no cycle open).
//
module wb_arb #(
   parameter ADDR_W = 22
)(
   input                clk,
   input                rst,                 // asynchronous
   // master 0 (priority)
   input  [ADDR_W-1:0]  m0_adr_i,
   input  [15:0]        m0_dat_i,
   input                m0_cyc_i,
   input                m0_stb_i,
   input                m0_we_i,
   input  [1:0]         m0_sel_i,
   output               m0_ack_o,
   // master 1
   input  [ADDR_W-1:0]  m1_adr_i,
   input  [15:0]        m1_dat_i,
   input                m1_cyc_i,
   input                m1_stb_i,
   input                m1_we_i,
   input  [1:0]         m1_sel_i,
   output               m1_ack_o,
   output               m1_gnt_o,            // master 1 owns the bus
   // the bus
   output [ADDR_W-1:0]  bus_adr_o,
   output [15:0]        bus_dat_o,
   output               bus_cyc_o,
   output               bus_stb_o,
   output               bus_we_o,
   output [1:0]         bus_sel_o,
   input                bus_ack_i
);
reg own;
always @(posedge clk or posedge rst)
   if (rst)      own <= 1'b0;
   else if (own) own <= ~bus_ack_i & m1_cyc_i;               // released by the ack, or when the master drops its request (timeout)
   else          own <= m1_cyc_i & m1_stb_i & ~m0_cyc_i;     // only when master 0 has no cycle open

assign bus_adr_o = own ? m1_adr_i : m0_adr_i;
assign bus_dat_o = own ? m1_dat_i : m0_dat_i;
assign bus_cyc_o = own ? m1_cyc_i : m0_cyc_i;
assign bus_we_o  = own ? m1_we_i  : m0_we_i;
assign bus_sel_o = own ? m1_sel_i : m0_sel_i;
assign bus_stb_o = own ? m1_stb_i : m0_stb_i;
assign m0_ack_o  = bus_ack_i & ~own;
assign m1_ack_o  = bus_ack_i & own;
assign m1_gnt_o  = own;
endmodule
