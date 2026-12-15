# Pin locations, I/O standards and fitter options of the DE0 board for the ports of de0_top.v.
#
# Taken from xen/de0/syn/de0.qsf of the cpu11 repository (Terasic DE0 pin assignments, Quartus II 12.1 project),
# only the lines of the ports this top uses: the 50 MHz clock (de0_clock_50_2), the buttons, switches, LEDs, the
# four 7-segment digits and the RS-232 UART. The brackets of the node names are escaped because this file is Tcl.
# The device and the top level are set by the FuseSoC tool options, not here.
#
# The original project assigned every pin of the board, this top has only the ports above: all the other pins
# (SDRAM, flash, VGA, SD card, ...) are reserved as tri-stated inputs so that the board devices are not driven.

set_global_assignment -name RESERVE_ALL_UNUSED_PINS "AS INPUT TRI-STATED"

# fitter and timing options of the original project
set_global_assignment -name AUTO_RESTART_CONFIGURATION OFF
set_global_assignment -name USE_CONFIGURATION_DEVICE ON
set_global_assignment -name OPTIMIZE_HOLD_TIMING "ALL PATHS"
set_global_assignment -name OPTIMIZE_MULTI_CORNER_TIMING ON
set_global_assignment -name FITTER_EFFORT "STANDARD FIT"
set_global_assignment -name DEVICE_FILTER_SPEED_GRADE FASTEST
set_global_assignment -name MIN_CORE_JUNCTION_TEMP 0
set_global_assignment -name MAX_CORE_JUNCTION_TEMP 85
set_global_assignment -name DEVICE_FILTER_PACKAGE FBGA
set_global_assignment -name DEVICE_FILTER_PIN_COUNT 484
set_global_assignment -name CRC_ERROR_OPEN_DRAIN OFF
set_global_assignment -name CYCLONEII_RESERVE_NCEO_AFTER_CONFIGURATION "USE AS REGULAR IO"
set_global_assignment -name TIMEQUEST_MULTICORNER_ANALYSIS ON
set_global_assignment -name CYCLONEII_OPTIMIZATION_TECHNIQUE SPEED
set_global_assignment -name ENABLE_BENEFICIAL_SKEW_OPTIMIZATION OFF

# pins
set_location_assignment PIN_B1 -to de0_led\[9\]
set_location_assignment PIN_B2 -to de0_led\[8\]
set_location_assignment PIN_C2 -to de0_led\[7\]
set_location_assignment PIN_C1 -to de0_led\[6\]
set_location_assignment PIN_E1 -to de0_led\[5\]
set_location_assignment PIN_F2 -to de0_led\[4\]
set_location_assignment PIN_H1 -to de0_led\[3\]
set_location_assignment PIN_J3 -to de0_led\[2\]
set_location_assignment PIN_J2 -to de0_led\[1\]
set_location_assignment PIN_J1 -to de0_led\[0\]
set_location_assignment PIN_D2 -to de0_sw\[9\]
set_location_assignment PIN_E4 -to de0_sw\[8\]
set_location_assignment PIN_E3 -to de0_sw\[7\]
set_location_assignment PIN_H7 -to de0_sw\[6\]
set_location_assignment PIN_J7 -to de0_sw\[5\]
set_location_assignment PIN_G5 -to de0_sw\[4\]
set_location_assignment PIN_G4 -to de0_sw\[3\]
set_location_assignment PIN_H6 -to de0_sw\[2\]
set_location_assignment PIN_H5 -to de0_sw\[1\]
set_location_assignment PIN_J6 -to de0_sw\[0\]
set_location_assignment PIN_F1 -to de0_button\[2\]
set_location_assignment PIN_G3 -to de0_button\[1\]
set_location_assignment PIN_H2 -to de0_button\[0\]
set_location_assignment PIN_U22 -to de0_uart_rxd
set_location_assignment PIN_U21 -to de0_uart_txd
set_location_assignment PIN_V22 -to de0_uart_rts
set_location_assignment PIN_V21 -to de0_uart_cts
set_location_assignment PIN_B12 -to de0_clock_50_2
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to de0_clock_50_2
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to de0_uart_cts
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to de0_uart_txd
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to de0_uart_rxd
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to de0_uart_rts
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to de0_button\[*\]
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to de0_sw\[*\]
set_instance_assignment -name CURRENT_STRENGTH_NEW 4MA -to de0_led\[*\]
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to de0_led\[*\]
set_location_assignment PIN_E11 -to de0_hex0\[0\]
set_location_assignment PIN_F11 -to de0_hex0\[1\]
set_location_assignment PIN_H12 -to de0_hex0\[2\]
set_location_assignment PIN_H13 -to de0_hex0\[3\]
set_location_assignment PIN_G12 -to de0_hex0\[4\]
set_location_assignment PIN_F12 -to de0_hex0\[5\]
set_location_assignment PIN_F13 -to de0_hex0\[6\]
set_location_assignment PIN_D13 -to de0_hex0\[7\]
set_location_assignment PIN_A15 -to de0_hex1\[6\]
set_location_assignment PIN_E14 -to de0_hex1\[5\]
set_location_assignment PIN_B14 -to de0_hex1\[4\]
set_location_assignment PIN_A14 -to de0_hex1\[3\]
set_location_assignment PIN_C13 -to de0_hex1\[2\]
set_location_assignment PIN_B13 -to de0_hex1\[1\]
set_location_assignment PIN_A13 -to de0_hex1\[0\]
set_location_assignment PIN_B15 -to de0_hex1\[7\]
set_location_assignment PIN_F14 -to de0_hex2\[6\]
set_location_assignment PIN_B17 -to de0_hex2\[5\]
set_location_assignment PIN_A17 -to de0_hex2\[4\]
set_location_assignment PIN_E15 -to de0_hex2\[3\]
set_location_assignment PIN_B16 -to de0_hex2\[2\]
set_location_assignment PIN_A16 -to de0_hex2\[1\]
set_location_assignment PIN_D15 -to de0_hex2\[0\]
set_location_assignment PIN_A18 -to de0_hex2\[7\]
set_location_assignment PIN_G15 -to de0_hex3\[6\]
set_location_assignment PIN_D19 -to de0_hex3\[5\]
set_location_assignment PIN_C19 -to de0_hex3\[4\]
set_location_assignment PIN_B19 -to de0_hex3\[3\]
set_location_assignment PIN_A19 -to de0_hex3\[2\]
set_location_assignment PIN_F15 -to de0_hex3\[1\]
set_location_assignment PIN_B18 -to de0_hex3\[0\]
set_location_assignment PIN_G16 -to de0_hex3\[7\]
