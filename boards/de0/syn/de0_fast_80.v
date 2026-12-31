// SPDX-License-Identifier: MIT
// The clock of the DE0 targets with the SoC, the cache and the SDRAM controller on one clock F (de0_pll_sdram_f.v): 80 MHz = 50 MHz * 8 / 5 (VCO 400 MHz).
// DE0_F_HALF: half a period in ps as a string (a string macro: Quartus takes it only from a source file), 6250 ps.
`define DE0_F_MUL  8
`define DE0_F_DIV  5
`define DE0_F_HALF "6250"
