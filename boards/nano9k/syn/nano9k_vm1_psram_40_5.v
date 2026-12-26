// SPDX-License-Identifier: MIT
// Macros of the target vm1_psram_40_5: the vm1 at 40.5 MHz (27 MHz * 3 / 2, VCO 648 MHz) with the RAM in the embedded PSRAM behind wb_psram (lib/wb_psram), CK 90 degrees after the clock,
// link divisor 43. RAM window 2**15 words, 8192 words of the image are copied into the PSRAM: the test program (PI).
`define NANO9K_PSRAM 1
`define NANO9K_SYS_CLOCK 40500000
`define NANO9K_LINK_BAUD 941860
`define NANO9K_CPU_ID 1
`define NANO9K_PLL_IDIV 1
`define NANO9K_PLL_FBDIV 2
`define NANO9K_PLL_ODIV 16
`define NANO9K_PLL_PSDA "0110"
`define NANO9K_MEM_AW 15
`define NANO9K_IMG_WORDS 8192
`define NANO9K_BTN_HIGH 0
`define NANO9K_CPU_REGS 1
`define NANO9K_PS_PAIR 0
