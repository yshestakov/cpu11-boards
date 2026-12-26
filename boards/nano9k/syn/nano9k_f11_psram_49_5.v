// SPDX-License-Identifier: MIT
// Macros of the target f11_psram_49_5: the f11 at 49.5 MHz (27 MHz * 11 / 6, VCO 792 MHz) with the RAM in the embedded PSRAM behind wb_psram (lib/wb_psram), CK 90 degrees after the clock,
// link divisor 53. RAM window 2**20 words, 8192 words of the image are copied into the PSRAM: the test program (PI), a 2 MB RAM window.
`define NANO9K_PSRAM 1
`define NANO9K_SYS_CLOCK 49500000
`define NANO9K_LINK_BAUD 933962
`define NANO9K_CPU_ID 6
`define NANO9K_PLL_IDIV 5
`define NANO9K_PLL_FBDIV 10
`define NANO9K_PLL_ODIV 16
`define NANO9K_PLL_PSDA "0110"
`define NANO9K_MEM_AW 20
`define NANO9K_IMG_WORDS 8192
`define NANO9K_BTN_HIGH 0
`define NANO9K_GPIO_ADDR 4194252
`define NANO9K_GPIO_AMASK 4194300
`define NANO9K_GPIO_SEL 0
`define NANO9K_PS_PAIR 0
