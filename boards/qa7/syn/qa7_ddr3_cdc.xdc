# The cache of the DDR3 bridge in the clock of the SoC (QA7_DDR3_CDC = 1: wb_ddr3_cc): the clock of the SoC (clk0_buf of uipll) and ui_clk of the MIG are
# made from one source, so Vivado would time every path between them against the nearest edges of two unrelated frequencies (the 4.1 ns failure of the vm2 at 94.1 MHz).
# The crossing has its own protocol (toggle handshakes through ASYNC_REG flops, the request and the line held stable until the toggle is seen), so the paths between
# the clocks are only bounded: the delay of the datapath (no clock skew, no hold check) must stay below 8 ns.
set sys_ck [get_clocks -of_objects [get_pins uipll/clk0_buf/O]]
set ui_ck  [get_clocks -of_objects [get_nets ui_clk]]
set_max_delay -datapath_only -from $sys_ck -to $ui_ck 8.0
set_max_delay -datapath_only -from $ui_ck -to $sys_ck 8.0
