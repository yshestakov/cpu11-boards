// SPDX-License-Identifier: MIT
// Macros of the target psram_test_36: 27 MHz * 4 / 3 = 36 MHz, VCO 1152 MHz, CK of the PSRAM PSDA "0100" (x 22.5 degrees) after the clock, link divisor 39
`define NANO9K_SYS_CLOCK 36000000
`define NANO9K_LINK_BAUD 923076
`define NANO9K_PLL_IDIV 2
`define NANO9K_PLL_FBDIV 3
`define NANO9K_PLL_ODIV 32
`define NANO9K_PLL_PSDA "0100"
