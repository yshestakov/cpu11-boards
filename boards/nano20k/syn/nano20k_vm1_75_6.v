// SPDX-License-Identifier: MIT
// Macros of the target vm1_mux_75_6: 27 MHz * 14 / 5 = 75.6 MHz, VCO 1209.6 MHz, link divisor 82 (921951 baud, +0.04 % from 921600)
`define NANO20K_SYS_CLOCK 75600000
`define NANO20K_LINK_BAUD 921951
`define NANO20K_CPU_ID 1
`define NANO20K_PLL_IDIV 4
`define NANO20K_PLL_FBDIV 13
`define NANO20K_PLL_ODIV 16
`define NANO20K_CPU_REGS 1
