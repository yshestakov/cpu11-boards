// SPDX-License-Identifier: MIT
// The clock F of de0_pll_soc.v (DE0_SDRAM_CC): 85 MHz = 50 MHz * 17 / 10 (VCO 850 MHz).
// DE0_F_HALF: half a period in ps as a string (a string macro: Quartus takes it only from a source file), 5882 ps.
`define DE0_F_MUL  17
`define DE0_F_DIV  10
`define DE0_F_HALF "5882"
