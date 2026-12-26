// SPDX-License-Identifier: MIT
// Macros of the target vm1_mux_81: 27 MHz * 3 / 1 = 81 MHz, VCO 648 MHz, link divisor 87 (931034 baud, +1.02 % from 921600)
`define NANO20K_SYS_CLOCK 81000000
`define NANO20K_LINK_BAUD 931034
`define NANO20K_CPU_ID 1
`define NANO20K_PLL_IDIV 0
`define NANO20K_PLL_FBDIV 2
`define NANO20K_PLL_ODIV 8
`define NANO20K_CPU_REGS 1
