// SPDX-License-Identifier: MIT
// Macros of the target f11_gwsdram_mmu_108: the f11 with the RAM in the embedded SDRAM behind the Gowin SDRAM controller IP and the cache of wb_sdram_gw (docs/mem_ctrl.md),
// the controller at 108 MHz, the SoC at 54 MHz, link divisor 58. RAM window 2**20 words, 16384 words of the image are copied into the SDRAM: the 22-bit MMU memory test over 64 KB .. 2 MB, the controller at 108 MHz.
`define NANO20K_SDRAM 1
`define NANO20K_SDRC_GW 1
`define NANO20K_SOC_HALF 1
`define NANO20K_SYS_CLOCK 54000000
`define NANO20K_LINK_BAUD 931034
`define NANO20K_CPU_ID 6
`define NANO20K_PLL_IDIV 0
`define NANO20K_PLL_FBDIV 3
`define NANO20K_PLL_ODIV 8
`define NANO20K_IMG_WORDS 16384
`define NANO20K_PLL_PSDA "1100"
`define NANO20K_MEM_AW 20
`define NANO20K_GPIO_ADDR 4194252
`define NANO20K_GPIO_AMASK 4194300
`define NANO20K_GPIO_SEL 0
