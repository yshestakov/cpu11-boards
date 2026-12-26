// SPDX-License-Identifier: MIT
// Macros of the target f11_psram_dbg_31_5: the f11 at 31.5 MHz (27 MHz * 7 / 6, VCO 1008 MHz) with the RAM in the embedded PSRAM behind wb_psram (lib/wb_psram), CK 90 degrees after the clock,
// link divisor 34. RAM window 2**15 words, 8192 words of the image are copied into the PSRAM: the debug module wb_dbg on channel 4 and its demo program (fit check).
`define NANO9K_PSRAM 1
`define NANO9K_SYS_CLOCK 31500000
`define NANO9K_LINK_BAUD 926470
`define NANO9K_CPU_ID 6
`define NANO9K_PLL_IDIV 5
`define NANO9K_PLL_FBDIV 6
`define NANO9K_PLL_ODIV 32
`define NANO9K_PLL_PSDA "0100"
`define NANO9K_MEM_AW 15
`define NANO9K_IMG_WORDS 8192
`define NANO9K_BTN_HIGH 0
`define NANO9K_GPIO_ADDR 4194252
`define NANO9K_GPIO_AMASK 4194300
`define NANO9K_GPIO_SEL 0
`define NANO9K_DEBUG 1
