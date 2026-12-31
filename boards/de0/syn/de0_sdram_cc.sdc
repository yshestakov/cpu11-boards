# wb_sdram_sdc_cc: the cache in the clock of the SoC (de0_pll_soc, c0 and c1), the controller and the chip in the clocks of de0_pll_sdram (c0 .. c3, 100 MHz), the SD controller in c2 of
# de0_pll_soc (50 MHz, DE0_SDASYNC). The PLLs are not related, and every crossing has its own protocol (toggle handshakes through two flops, data held while the toggle is in flight:
# see the header of wb_sdram_sdc_cc.v and wb_sdio_cdc.v), so the three groups are asynchronous. Read after de0.sdc, which derives the PLL clocks.
set_clock_groups -asynchronous \
   -group [get_clocks {corepll|altpll_component|auto_generated|pll1|clk[*]}] \
   -group [get_clocks {socpll|altpll_component|auto_generated|pll1|clk[0] socpll|altpll_component|auto_generated|pll1|clk[1]}] \
   -group [get_clocks {socpll|altpll_component|auto_generated|pll1|clk[2]}]
