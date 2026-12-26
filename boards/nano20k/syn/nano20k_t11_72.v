// SPDX-License-Identifier: MIT
// Macros of the target t11_mux_72: 27 MHz * 8 / 3 = 72 MHz, VCO 1152 MHz, link divisor 78 (923077 baud, +0.16 % from 921600)
`define NANO20K_SYS_CLOCK 72000000
`define NANO20K_LINK_BAUD 923076
`define NANO20K_CPU_ID 5
`define NANO20K_PLL_IDIV 2
`define NANO20K_PLL_FBDIV 7
`define NANO20K_PLL_ODIV 16
`define NANO20K_CPU_REGS 2
`define NANO20K_ACK_UNMAPPED 1
`define NANO20K_START 5
