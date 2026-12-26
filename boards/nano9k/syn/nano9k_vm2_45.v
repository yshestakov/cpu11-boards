// SPDX-License-Identifier: MIT
// Macros of the target vm2_mux_45: 27 MHz * 5 / 3 = 45 MHz, VCO 720 MHz, link divisor 48 (937500 baud, +1.73 % from 921600)
`define NANO9K_SYS_CLOCK 45000000
`define NANO9K_LINK_BAUD 937500
`define NANO9K_CPU_ID 2
`define NANO9K_PLL_IDIV 2
`define NANO9K_PLL_FBDIV 4
`define NANO9K_PLL_ODIV 16
`define NANO9K_BTN_HIGH 0
