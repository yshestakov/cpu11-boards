//
// wb_intercon - 1-master to N-slave Wishbone address decoder/mux
// (SKELETON: one slave, no decoding yet)
//
module wb_intercon #(
   parameter ADDR_W = 22
)(
   input  [ADDR_W-1:0]  m_adr_i,
   input  [15:0]        m_dat_i,
   output [15:0]        m_dat_o,
   input                m_cyc_i,
   input                m_stb_i,
   input                m_we_i,
   input  [1:0]         m_sel_i,
   output               m_ack_o,
   output [ADDR_W-1:0]  s_adr_o,
   output [15:0]        s_dat_o,
   input  [15:0]        s_dat_i,
   output               s_cyc_o,
   output               s_stb_o,
   output               s_we_o,
   output [1:0]         s_sel_o,
   input                s_ack_i
);
assign s_adr_o = m_adr_i;
assign s_dat_o = m_dat_i;
assign s_cyc_o = m_cyc_i;
assign s_stb_o = m_stb_i;
assign s_we_o  = m_we_i;
assign s_sel_o = m_sel_i;
assign m_dat_o = s_dat_i;
assign m_ack_o = s_ack_i;
endmodule
