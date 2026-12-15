# Timing constraints of the DE0 SoC (de0_top.v): the 50 MHz oscillator, the PLL clocks (the system clock and its
# 180 degrees phase shifted copy, both used by the CPUs) and the asynchronous inputs.
#
# The PLL clocks and their uncertainty are derived by TimeQuest from the altpll, so the instance names of the generated
# modules do not appear here. Not run through TimeQuest (Quartus is not installed on the development machine): check the
# timing report of the first build before relying on a clock.

create_clock -name de0_clock_50_2 -period 20.000 [get_ports {de0_clock_50_2}]

derive_pll_clocks -create_base_clocks
derive_clock_uncertainty

# the switches and buttons are asynchronous to the system clock (wb_rst synchronizes the reset button, the
# effective keys of the panel are registered in the system clock domain by wb_panel and the top)
set_false_path -from [get_ports {de0_sw[*] de0_button[*] de0_uart_rxd de0_uart_rts}]

# outputs to the LEDs, the display and the UART are not timing critical
set_false_path -to [get_ports {de0_led[*] de0_hex0[*] de0_hex1[*] de0_hex2[*] de0_hex3[*] de0_uart_txd de0_uart_cts}]
