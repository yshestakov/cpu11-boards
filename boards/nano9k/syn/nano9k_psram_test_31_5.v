// SPDX-License-Identifier: MIT
// Macros of the target psram_test_31_5: 27 MHz * 7 / 6 = 31.5 MHz, VCO 1008 MHz, CK of the PSRAM PSDA "0100" (x 22.5 degrees) after the clock, link divisor 34
`define NANO9K_SYS_CLOCK 31500000
`define NANO9K_LINK_BAUD 926470
`define NANO9K_PLL_IDIV 5
`define NANO9K_PLL_FBDIV 6
`define NANO9K_PLL_ODIV 32
`define NANO9K_PLL_PSDA "0100"
