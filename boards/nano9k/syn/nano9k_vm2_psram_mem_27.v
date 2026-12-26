// SPDX-License-Identifier: MIT
// Macros of the target vm2_psram_mem_27: the vm2 at 27 MHz (27 MHz * 1 / 1, VCO 864 MHz) with the RAM in the embedded PSRAM behind wb_psram (lib/wb_psram), CK 90 degrees after the clock,
// link divisor 29. RAM window 2**15 words, 8192 words of the image are copied into the PSRAM: the memory test (a pattern over 8 KB .. 56 KB).
`define NANO9K_PSRAM 1
`define NANO9K_SYS_CLOCK 27000000
`define NANO9K_LINK_BAUD 931034
`define NANO9K_CPU_ID 2
`define NANO9K_PLL_IDIV 0
`define NANO9K_PLL_FBDIV 0
`define NANO9K_PLL_ODIV 32
`define NANO9K_PLL_PSDA "0100"
`define NANO9K_MEM_AW 15
`define NANO9K_IMG_WORDS 8192
`define NANO9K_BTN_HIGH 0
