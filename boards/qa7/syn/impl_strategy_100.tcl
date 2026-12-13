# Implementation strategy of the 100 MHz target (vm2_mux_100). The vm2 core has half-cycle paths
# (ea_trdy0 to wb_iak, 4.7 ns of 5.0) and the default strategy of impl_strategy.tcl misses by 96 ps.
# Performance_NetDelay_low closes with +0.031 ns, Performance_ExtraTimingOpt with +0.011 ns.
set_property strategy Performance_NetDelay_low [get_runs impl_1]
