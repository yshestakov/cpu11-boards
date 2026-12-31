// SPDX-License-Identifier: MIT
// The clock F of de0_pll_soc.v (DE0_SDRAM_CC): 105 MHz = 50 MHz * 21 / 10.
// DE0_F_HALF: half a period in ps as a string (a string macro: Quartus takes it only from a source file), 4762 ps.
`define DE0_F_MUL  21
`define DE0_F_DIV  10
`define DE0_F_HALF "4762"
