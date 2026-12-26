// SPDX-License-Identifier: MIT
//
// Behavioural stand-in for the PLLs of de0_pll.v (altpll megafunctions that Icarus Verilog cannot simulate), for the
// simulation of de0_top.v only: a free running clock of the right frequency, its inverse as the 180 degrees phase
// shifted copy, and a lock after 1 us. It is not part of any synthesis target.
//
`timescale 1ns / 100ps

module de0_pll_model #(parameter HALF_NS = 5.0)
(
   input    inclk0,
   output   c0,
   output   c1,
   output   locked
);
reg clk = 1'b0;
reg lck = 1'b0;
always #(HALF_NS) clk = ~clk;
initial #1000 lck = 1'b1;
assign c0     = clk;
assign c1     = ~clk;
assign locked = lck;
endmodule

module de0_pll50  (input inclk0, output c0, output c1, output locked); de0_pll_model #(10.0)  m (inclk0, c0, c1, locked); endmodule
module de0_pll66  (input inclk0, output c0, output c1, output locked); de0_pll_model #(7.5)   m (inclk0, c0, c1, locked); endmodule
module de0_pll75  (input inclk0, output c0, output c1, output locked); de0_pll_model #(6.667) m (inclk0, c0, c1, locked); endmodule
module de0_pll100 (input inclk0, output c0, output c1, output locked); de0_pll_model #(5.0)   m (inclk0, c0, c1, locked); endmodule
