# Timing constraints of the QC4 SoC (qc4_top.v): the 50 MHz oscillator, the PLL clocks (the system clock and its
# 180 degrees phase shifted copy, both used by the CPUs) and the asynchronous inputs.
#
# The PLL clocks and their uncertainty are derived by TimeQuest from the altpll, so the instance names of the generated
# modules do not appear here.

create_clock -name qc4_clock_50 -period 20.000 [get_ports {qc4_clock_50}]

derive_pll_clocks -create_base_clocks
derive_clock_uncertainty

# the buttons are asynchronous to the system clock (wb_rst synchronizes the reset button,
# the effective keys of the panel are registered in the system clock domain by wb_panel and the top)
set_false_path -from [get_ports {qc4_rstn qc4_key qc4_uart_rxd}]

# outputs to the LED and the UART are not timing critical
set_false_path -to [get_ports {qc4_led qc4_uart_txd}]
