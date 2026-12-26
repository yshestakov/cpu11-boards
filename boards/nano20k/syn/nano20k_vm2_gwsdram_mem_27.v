// SPDX-License-Identifier: MIT
// Macros of the target vm2_gwsdram_mem_27: the vm2 with the RAM in the embedded SDRAM behind the Gowin SDRAM controller IP and the cache of wb_sdram_gw (docs/mem_ctrl.md),
// the controller at 54 MHz, the SoC at 27 MHz, link divisor 29. RAM window 2**15 words, 8192 words of the image are copied into the SDRAM: the memory test (a pattern over 8 KB .. 56 KB).
`define NANO20K_SDRAM 1
`define NANO20K_SDRC_GW 1
`define NANO20K_SOC_HALF 1
`define NANO20K_SYS_CLOCK 27000000
`define NANO20K_LINK_BAUD 931034
`define NANO20K_CPU_ID 2
`define NANO20K_PLL_IDIV 0
`define NANO20K_PLL_FBDIV 1
`define NANO20K_PLL_ODIV 16
`define NANO20K_IMG_WORDS 8192
`define NANO20K_PLL_PSDA "1101"
`define NANO20K_MEM_AW 15
