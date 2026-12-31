// SPDX-License-Identifier: MIT
// The clock of the DE0 targets with the SoC, the cache and the SDRAM controller on one clock F (de0_pll_sdram_f.v): 66.7 MHz = 50 MHz * 4 / 3.
// DE0_F_HALF: half a period in ps as a string (a string macro: Quartus takes it only from a source file), 7500 ps.
`define DE0_F_MUL  4
`define DE0_F_DIV  3
`define DE0_F_HALF "7500"
