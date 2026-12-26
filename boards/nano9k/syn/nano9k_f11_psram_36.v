// SPDX-License-Identifier: MIT
// Macros of the target f11_psram_36: the f11 at 36 MHz (27 MHz * 4 / 3, VCO 1152 MHz) with the RAM in the embedded PSRAM behind wb_psram (lib/wb_psram), CK 90 degrees after the clock,
// link divisor 39. RAM window 2**20 words, 8192 words of the image are copied into the PSRAM: the test program (PI), a 2 MB RAM window.
`define NANO9K_PSRAM 1
`define NANO9K_SYS_CLOCK 36000000
`define NANO9K_LINK_BAUD 923076
`define NANO9K_CPU_ID 6
`define NANO9K_PLL_IDIV 2
`define NANO9K_PLL_FBDIV 3
`define NANO9K_PLL_ODIV 32
`define NANO9K_PLL_PSDA "0100"
`define NANO9K_MEM_AW 20
`define NANO9K_IMG_WORDS 8192
`define NANO9K_BTN_HIGH 0
`define NANO9K_GPIO_ADDR 4194252
`define NANO9K_GPIO_AMASK 4194300
`define NANO9K_GPIO_SEL 0
