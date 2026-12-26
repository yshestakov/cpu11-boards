// SPDX-License-Identifier: MIT
// Macros of the target gwsdram_test_cache_54: as sdram_test_cache_54 with the Gowin SDRAM controller IP (wb_sdram_gw): clk_wb 54 MHz, link divisor 58,
// 512 lines of 4 words of 32 bits (16 bytes) = 8 KB
`define NANO20K_SDRC_GW 1
`define NANO20K_SYS_CLOCK 54000000
`define NANO20K_LINK_BAUD 930000
`define NANO20K_PLL_IDIV 0
`define NANO20K_PLL_FBDIV 1
`define NANO20K_PLL_ODIV 16
`define NANO20K_CACHE_AW 9
`define NANO20K_BL 4
`define NANO20K_PLL_PSDA "1101"           // the chip clock 292.5 degrees (-67.5): the spot checks pass from 247.5 to 337.5 degrees, fail at 225 and at 22.5
