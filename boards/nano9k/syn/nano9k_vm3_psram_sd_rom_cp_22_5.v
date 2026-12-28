// SPDX-License-Identifier: MIT
// Macros of the target vm3_psram_sd_rom_cp_22_5: the vm3 at 22.5 MHz (27 MHz * 5 / 6, VCO 1080 MHz) with the RAM in the embedded PSRAM behind wb_psram (lib/wb_psram), CK 90 degrees after the clock,
// link divisor 24. RAM window 2**15 words, 0 words of the image are copied into the PSRAM: the copy engine of wb_sdio (COPY = 1, docs/wb-sdcopy.md) and the arbiter of wb_soc (DMA = 1), with the boot ROM and the paper tape reader.
`define NANO9K_PSRAM 1
`define NANO9K_SYS_CLOCK 22500000
`define NANO9K_LINK_BAUD 937500
`define NANO9K_CPU_ID 3
`define NANO9K_PLL_IDIV 5
`define NANO9K_PLL_FBDIV 4
`define NANO9K_PLL_ODIV 48
`define NANO9K_PLL_PSDA "0100"
`define NANO9K_MEM_AW 15
`define NANO9K_IMG_WORDS 0
`define NANO9K_BTN_HIGH 0
`define NANO9K_GPIO_ADDR 4194252
`define NANO9K_GPIO_AMASK 4194300
`define NANO9K_GPIO_SEL 1
`define NANO9K_BOOT_ROM 1
`define NANO9K_TIMER 1
`define NANO9K_SDIO 1
`define NANO9K_SDCOPY 1
