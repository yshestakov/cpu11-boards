// SPDX-License-Identifier: MIT
// The clock F of de0_pll_soc.v (DE0_SDRAM_CC): 100 MHz = 50 MHz * 2 / 1.
// DE0_F_HALF: half a period in ps as a string (a string macro: Quartus takes it only from a source file), 5000 ps.
`define DE0_F_MUL  2
`define DE0_F_DIV  1
`define DE0_F_HALF "5000"
