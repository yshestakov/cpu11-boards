// SPDX-License-Identifier: MIT
// Macros of the target vm2_mux_30: 27 MHz * 10 / 9 = 30 MHz, VCO 960 MHz, link divisor 32 (937500 baud, +1.73 % from 921600)
`define NANO9K_SYS_CLOCK 30000000
`define NANO9K_LINK_BAUD 937500
`define NANO9K_CPU_ID 2
`define NANO9K_PLL_IDIV 8
`define NANO9K_PLL_FBDIV 9
`define NANO9K_PLL_ODIV 32
`define NANO9K_BTN_HIGH 0
