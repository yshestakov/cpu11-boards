// SPDX-License-Identifier: MIT
// Macros of the target vm2_mux_36: 27 MHz * 4 / 3 = 36 MHz, VCO 1152 MHz, link divisor 39 (923077 baud, +0.16 % from 921600)
`define NANO9K_SYS_CLOCK 36000000
`define NANO9K_LINK_BAUD 923076
`define NANO9K_CPU_ID 2
`define NANO9K_PLL_IDIV 2
`define NANO9K_PLL_FBDIV 3
`define NANO9K_PLL_ODIV 32
`define NANO9K_BTN_HIGH 0
