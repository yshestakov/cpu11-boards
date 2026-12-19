# Timing constraints of the target vm2_mux_54: only the oscillator; Gowin derives the clocks of the rPLL (CLKOUT = the system clock,
# CLKOUTP = its 180 degree copy) from the PLL parameters. Check the names and the frequencies in impl/pnr/project_tr_content.html
# ("Clock Summary": 54.0 MHz for both) after a build.
create_clock -name clk27 -period 37.037 [get_ports {clk27}]
