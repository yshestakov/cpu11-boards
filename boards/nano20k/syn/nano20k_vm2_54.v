// SPDX-License-Identifier: MIT
// Macros of the target vm2_mux_54: 27 MHz * 2 / 1 = 54 MHz, VCO 54 * 16 = 864 MHz, link divisor 58 (54 MHz / 58 = 931034 baud, +1.0 % from 921600: the FPGA must not be slower than the host, or the echo of a long burst overflows)
`define NANO20K_SYS_CLOCK 54000000
`define NANO20K_LINK_BAUD 930000
`define NANO20K_CPU_ID 2
`define NANO20K_PLL_IDIV 0
`define NANO20K_PLL_FBDIV 1
`define NANO20K_PLL_ODIV 16
