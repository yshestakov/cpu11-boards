// SPDX-License-Identifier: MIT
//
// wb_intercon - one Wishbone master, N slaves, address decoder and data mux
//
// Slave i is selected when (m_adr_i & SLV_MASK[i]) == SLV_BASE[i], where
// SLV_BASE and SLV_MASK are N concatenated ADDR_W-wide values, slave 0 in the
// lowest bits. The address, write data, cycle, direction and byte selects are
// shared, only the strobe is per slave. The master acknowledge is the OR of the
// slave acknowledges, the read data is the OR of the selected slave data (the
// slaves must output zero data when not selected, or the strobe masks it here).
// Unmapped addresses are not acknowledged, unless DEFAULT_ACK = 1: then a cycle that selects no
// slave is acknowledged at once and reads zero (for a CPU without a bus timeout, like the T-11).
//
module wb_intercon #(
   parameter N_SLAVES = 1,
   parameter ADDR_W   = 22,
   parameter DEFAULT_ACK = 0,
   parameter [N_SLAVES*ADDR_W-1:0] SLV_BASE = {N_SLAVES*ADDR_W{1'b0}},
   parameter [N_SLAVES*ADDR_W-1:0] SLV_MASK = {N_SLAVES*ADDR_W{1'b0}}
)(
   input  [ADDR_W-1:0]     m_adr_i,
   input  [15:0]           m_dat_i,
   output [15:0]           m_dat_o,
   input                   m_cyc_i,
   input                   m_stb_i,
   input                   m_we_i,
   input  [1:0]            m_sel_i,
   output                  m_ack_o,

   output [ADDR_W-1:0]     s_adr_o,
   output [15:0]           s_dat_o,
   input  [N_SLAVES*16-1:0] s_dat_i,
   output                  s_cyc_o,
   output                  s_we_o,
   output [1:0]            s_sel_o,
   output [N_SLAVES-1:0]   s_stb_o,
   input  [N_SLAVES-1:0]   s_ack_i
);
assign s_adr_o = m_adr_i;
assign s_dat_o = m_dat_i;
assign s_cyc_o = m_cyc_i;
assign s_we_o  = m_we_i;
assign s_sel_o = m_sel_i;

reg [15:0] mux;
integer i;

genvar g;
generate
   for (g = 0; g < N_SLAVES; g = g + 1)
   begin : dec
      assign s_stb_o[g] = m_stb_i & m_cyc_i
                        & ((m_adr_i & SLV_MASK[g*ADDR_W +: ADDR_W]) == SLV_BASE[g*ADDR_W +: ADDR_W]);
   end
endgenerate

always @(*)
begin
   mux = 16'h0000;
   for (i = 0; i < N_SLAVES; i = i + 1)
      if (s_stb_o[i])
         mux = mux | s_dat_i[i*16 +: 16];
end

assign m_dat_o = mux;
assign m_ack_o = (|s_ack_i) | (DEFAULT_ACK[0] & m_stb_i & m_cyc_i & ~(|s_stb_o));
endmodule
