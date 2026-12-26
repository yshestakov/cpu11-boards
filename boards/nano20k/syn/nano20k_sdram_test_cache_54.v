// SPDX-License-Identifier: MIT
// Macros of the target sdram_test_cache_54: as sdram_test_54 (clk_wb 54 MHz, memory clock 27 MHz, link divisor 58) and the write-back cache of wb_sdram:
// 512 lines of 4 words of 32 bits (16 bytes) = 8 KB
`define NANO20K_SYS_CLOCK 54000000
`define NANO20K_LINK_BAUD 930000
`define NANO20K_PLL_IDIV 0
`define NANO20K_PLL_FBDIV 1
`define NANO20K_PLL_ODIV 16
`define NANO20K_CACHE_AW 9
`define NANO20K_BL 4
