// SPDX-License-Identifier: MIT
// Macros of the target vm2_mux_18: 27 MHz * 2 / 3 = 18 MHz, VCO 1152 MHz, link divisor 19 (947368 baud, +2.80 % from 921600)
`define NANO9K_SYS_CLOCK 18000000
`define NANO9K_LINK_BAUD 947368
`define NANO9K_CPU_ID 2
`define NANO9K_PLL_IDIV 2
`define NANO9K_PLL_FBDIV 1
`define NANO9K_PLL_ODIV 64
`define NANO9K_BTN_HIGH 0
