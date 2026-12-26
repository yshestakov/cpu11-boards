// SPDX-License-Identifier: MIT
// Macros of the target t11_sdram_27: the t11 with the RAM in the SDRAM (docs/mem_ctrl.md), the SoC on the memory clock: the controller (wb_clk) runs at 54 MHz, the memory clock and the SoC at
// 27 MHz, link divisor 29 (931034 baud). RAM window 2**15 words, 8192 words of the image are copied into the SDRAM: the test program.
`define NANO20K_SDRAM 1
`define NANO20K_SOC_HALF 1
`define NANO20K_SYS_CLOCK 27000000
`define NANO20K_LINK_BAUD 930000
`define NANO20K_CPU_ID 5
`define NANO20K_PLL_IDIV 0
`define NANO20K_PLL_FBDIV 1
`define NANO20K_PLL_ODIV 16
`define NANO20K_IMG_WORDS 8192
`define NANO20K_CPU_REGS 2
`define NANO20K_ACK_UNMAPPED 1
`define NANO20K_START 5
`define NANO20K_MEM_AW 15
