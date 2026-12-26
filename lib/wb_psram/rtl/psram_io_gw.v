// SPDX-License-Identifier: MIT
//______________________________________________________________________________
//
// psram_io_gw: pins of the embedded PSRAM of the Gowin GW1NR-9 (Tang Nano 9K, GW1NR-9C, two x8 dies of 32 Mbit, W955D8MBYA) for psram_hb (lib/wb_psram).
// The pins are "virtual" ports with fixed names that the Gowin tool binds by name (no constraint file entries): O_psram_ck[1:0], O_psram_ck_n,
// O_psram_cs_n, O_psram_reset_n, IO_psram_rwds[1:0], IO_psram_dq[15:0]. Only the die 0 is used (DQ[7:0], RWDS[0], CK[0], CS#[0]): 4 MB, which is
// the whole physical address space of the PDP-11 (22 bits); the die 1 is kept deselected.
//
// DDR as the datasheet asks: the data (DQ, RWDS, CS#) change on the edges of clk (ODDR: first byte on the rising, second on the falling edge), the
// clock CK of the memory is an ODDR on clk_p, a copy of clk shifted by 90 degrees, so that its edges sit in the middle of the data (the pad value
// of a register appears one clock after it; ck_en is delayed by a clock here so that CK starts together with the first byte). CK# is its inverse.
// The read data are sampled by IDDRs on clk; the delay of the clock and of the data from the memory (1..5.5 ns tCKD, the pads) is not known, so the
// sampling point relative to CK is tuned with the phase of clk_p (the PLL of the top: PSDA_SEL, steps of 22.5 degrees) and the probe records the samples.
//______________________________________________________________________________
//
module psram_io_gw #(
   parameter PAIR = 1                        // 1: the first byte of a word is sampled on the falling edge of clk and the second on the next rising edge
                                             // (the first byte is q1 of a clock, the second q0 of the next), 0: q0 then q1 of the same clock
)(
   input        clk,
   input        clk_p,                       // clk, some 22.5 degree steps later (45 degrees)
   input        phy_reset_n,                 // RESET# of the memory
   // from the engine (fabric form)
   input        cs_n,
   input        ck_en,
   input  [7:0] dq_a,
   input  [7:0] dq_b,
   input        dq_oe,
   input        rwds_a,
   input        rwds_b,
   input        rwds_oe,
   // to the engine and the probe: the samples, registered on clk
   output [7:0] cap_a,
   output [7:0] cap_b,
   output [17:0] raw0,                       // {rwds q1, rwds q0, dq q1, dq q0} of the samples
   // the pads
   output [1:0]  O_psram_ck,
   output [1:0]  O_psram_ck_n,
   inout  [1:0]  IO_psram_rwds,
   inout  [15:0] IO_psram_dq,
   output [1:0]  O_psram_reset_n,
   output [1:0]  O_psram_cs_n
);

// ---- control -----------------------------------------------------------------------------------------------------------------------------
wire cs_q;
ODDR oddr_cs (.CLK(clk), .D0(cs_n), .D1(cs_n), .TX(1'b0), .Q0(cs_q), .Q1());
assign O_psram_cs_n    = {1'b1, cs_q};
assign O_psram_reset_n = {1'b1, phy_reset_n};

reg ck_e_p;                                  // ck_en one clock later: CK starts with the first byte
always @(posedge clk) ck_e_p <= ck_en;
wire ck_q, ckn_q;
ODDR oddr_ck  (.CLK(clk_p), .D0(ck_e_p),  .D1(1'b0), .TX(1'b0), .Q0(ck_q),  .Q1());
ODDR oddr_ckn (.CLK(clk_p), .D0(~ck_e_p), .D1(1'b1), .TX(1'b0), .Q0(ckn_q), .Q1());
assign O_psram_ck   = {1'b0, ck_q};
assign O_psram_ck_n = {1'b1, ckn_q};

// ---- RWDS (die 0) ---------------------------------------------------------------------------------------------------------------------------
wire rw_o, rw_z;
ODDR oddr_rwds (.CLK(clk), .D0(rwds_a), .D1(rwds_b), .TX(~rwds_oe), .Q0(rw_o), .Q1(rw_z));
assign IO_psram_rwds[0] = rw_z ? 1'bz : rw_o;
assign IO_psram_rwds[1] = 1'bz;

// ---- DQ[7:0] (die 0) ------------------------------------------------------------------------------------------------------------------------
wire [7:0] dq_o, dq_z;
genvar i;
generate
for (i = 0; i < 8; i = i + 1)
begin : g_dq
   ODDR oddr_dq (.CLK(clk), .D0(dq_a[i]), .D1(dq_b[i]), .TX(~dq_oe), .Q0(dq_o[i]), .Q1(dq_z[i]));
   assign IO_psram_dq[i] = dq_z[i] ? 1'bz : dq_o[i];
end
endgenerate
assign IO_psram_dq[15:8] = 8'bz;

// ---- the samples ---------------------------------------------------------------------------------------------------------------------------
// One IDDR per pin, on clk (the IOLOGIC of a pin holds one input and one output function and both need the same clock): it samples at the clk
// edges, which are (360 - phase of clk_p) degrees of CK before its edges (and 180 more); the samples go through a register on clk.
wire [7:0] s_q0, s_q1;
wire       r_q0, r_q1;
IDDR iddr_rwds (.CLK(clk), .D(IO_psram_rwds[0]), .Q0(r_q0), .Q1(r_q1));
generate
for (i = 0; i < 8; i = i + 1)
begin : g_in
   IDDR iddr_dq (.CLK(clk), .D(IO_psram_dq[i]), .Q0(s_q0[i]), .Q1(s_q1[i]));
end
endgenerate

reg [17:0] c0;
always @(posedge clk)
   c0 <= {r_q1, r_q0, s_q1, s_q0};
assign raw0  = c0;
reg [7:0] q1d;
always @(posedge clk) q1d <= c0[15:8];
assign cap_a = (PAIR == 1) ? q1d : c0[7:0];
assign cap_b = (PAIR == 1) ? c0[7:0] : c0[15:8];

endmodule
