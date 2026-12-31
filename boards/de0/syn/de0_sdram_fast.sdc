# (read after de0.sdc: the PLL clocks must exist) The SD controller in its own clock (DE0_SDASYNC: wb_sdio ASYNC = 1, wb_sdio_cdc): c4 of de0_pll_sdram_f (50 MHz) and the clocks of the SoC and the cache (c0 .. c3, one
# frequency F, 80 MHz) come from one PLL, so TimeQuest would time every path between them against the edges of the common multiple of the periods; the crossing has its own
# protocol (toggle handshakes through synchronisers, data held stable until the toggle is seen), so the two groups are asynchronous.
set_clock_groups -asynchronous \
   -group [get_clocks {*|altpll_component|auto_generated|pll1|clk[4]}] \
   -group [get_clocks {*|altpll_component|auto_generated|pll1|clk[0] *|altpll_component|auto_generated|pll1|clk[1] *|altpll_component|auto_generated|pll1|clk[2] *|altpll_component|auto_generated|pll1|clk[3]}]
