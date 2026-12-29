# The SD controller in its own clock (QA7_SDASYNC: wb_sdio ASYNC = 1, wb_sdio_cdc): the clock of the SoC (clk0_buf of uipll, and the inverted clk1_buf) and the clock
# of the controller (clk2_buf) come from one MMCM, so Vivado would time every path between them against the edges of the 800 MHz VCO; the crossing has its own
# protocol (toggle handshakes through ASYNC_REG synchronisers, data held stable until the toggle is seen), so the paths between the two clocks are only bounded:
# the delay of the datapath (no clock skew, no hold check) must stay below 8 ns.
set sys_ck [get_clocks -of_objects [get_pins uipll/clk0_buf/O]]
set sd_ck  [get_clocks -of_objects [get_pins uipll/g_sd.clk2_buf/O]]
set_max_delay -datapath_only -from $sys_ck -to $sd_ck 8.0
set_max_delay -datapath_only -from $sd_ck -to $sys_ck 8.0
