// SPDX-License-Identifier: MIT
// Macros of the target lsi_psram_sd_rom_49_5: the lsi at 49.5 MHz (27 MHz * 11 / 6, VCO 792 MHz) with the RAM in the embedded PSRAM behind wb_psram (lib/wb_psram), CK 90 degrees after the clock,
// link divisor 53. RAM window 2**15 words, 0 words of the image are copied into the PSRAM: the boot ROM and the paper tape reader, the program is an .lda tape (the SD card tests).
`define NANO9K_PSRAM 1
`define NANO9K_SYS_CLOCK 49500000
`define NANO9K_LINK_BAUD 933962
`define NANO9K_CPU_ID 4
`define NANO9K_PLL_IDIV 5
`define NANO9K_PLL_FBDIV 10
`define NANO9K_PLL_ODIV 16
`define NANO9K_PLL_PSDA "0110"
`define NANO9K_MEM_AW 15
`define NANO9K_IMG_WORDS 0
`define NANO9K_BTN_HIGH 0
`define NANO9K_PS_PAIR 0
`define NANO9K_BOOT_ROM 1
`define NANO9K_TIMER 1
`define NANO9K_SDIO 1
