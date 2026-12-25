// Timing constraints of the Nano 9K targets: only the oscillator; Gowin derives the clock of the rPLL from its parameters.
create_clock -name clk27 -period 37.037 [get_ports {clk27}]
