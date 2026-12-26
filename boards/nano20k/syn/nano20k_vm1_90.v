// SPDX-License-Identifier: MIT
// Macros of the target vm1_mux_90: 27 MHz * 10 / 3 = 90 MHz, VCO 720 MHz, link divisor 97 (927835 baud, +0.68 % from 921600)
`define NANO20K_SYS_CLOCK 90000000
`define NANO20K_LINK_BAUD 927835
`define NANO20K_CPU_ID 1
`define NANO20K_PLL_IDIV 2
`define NANO20K_PLL_FBDIV 9
`define NANO20K_PLL_ODIV 8
`define NANO20K_CPU_REGS 1
