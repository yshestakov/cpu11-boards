// SPDX-License-Identifier: MIT
// Macros of the target vm1_mux_99: 27 MHz * 11 / 3 = 99 MHz, VCO 792 MHz, link divisor 107 (925234 baud, +0.39 % from 921600)
`define NANO20K_SYS_CLOCK 99000000
`define NANO20K_LINK_BAUD 925233
`define NANO20K_CPU_ID 1
`define NANO20K_PLL_IDIV 2
`define NANO20K_PLL_FBDIV 10
`define NANO20K_PLL_ODIV 8
`define NANO20K_CPU_REGS 1
