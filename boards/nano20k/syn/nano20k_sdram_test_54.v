// SPDX-License-Identifier: MIT
// Macros of the target sdram_test_54: clk_wb = 27 MHz * 2 / 1 = 54 MHz (VCO 864 MHz), the memory clock 27 MHz, link divisor 58 (931034 baud)
`define NANO20K_SYS_CLOCK 54000000
`define NANO20K_LINK_BAUD 930000
`define NANO20K_PLL_IDIV 0
`define NANO20K_PLL_FBDIV 1
`define NANO20K_PLL_ODIV 16
