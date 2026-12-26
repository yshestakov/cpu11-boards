// SPDX-License-Identifier: MIT
// Macros of the target gwsdram_test_cache_108: as gwsdram_test_cache_54 at 108 MHz (27 MHz * 4 / 1, VCO 864 MHz), link divisor 117 (923076 baud); the phase of the chip clock is swept
// by the board test (docs/mem_ctrl.md)
`define NANO20K_SDRC_GW 1
`define NANO20K_SYS_CLOCK 108000000
`define NANO20K_LINK_BAUD 923076
`define NANO20K_PLL_IDIV 0
`define NANO20K_PLL_FBDIV 3
`define NANO20K_PLL_ODIV 8
`define NANO20K_CACHE_AW 9
`define NANO20K_BL 4
`define NANO20K_PLL_PSDA "1111"
