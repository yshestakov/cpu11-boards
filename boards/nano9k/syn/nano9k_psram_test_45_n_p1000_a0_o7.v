// SPDX-License-Identifier: MIT
// Macros of the target psram_test_45_n_p1000_a0_o7: 27 MHz * 5 / 3 = 45 MHz, VCO 720 MHz, CK of the PSRAM PSDA "1000" (x 22.5 degrees) after the clock, link divisor 48
`define NANO9K_SYS_CLOCK 45000000
`define NANO9K_LINK_BAUD 937500
`define NANO9K_PLL_IDIV 2
`define NANO9K_PLL_FBDIV 4
`define NANO9K_PLL_ODIV 16
`define NANO9K_PLL_PSDA "1000"
`define NANO9K_PS_PAIR 0
`define NANO9K_PS_NOGATE 1
