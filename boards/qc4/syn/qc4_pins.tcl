# Pin locations, I/O standards and fitter options of the QC4 board (QMTECH Cyclone IV Starter Kit, EP4CE15F23C8)
# for the ports of qc4_top.v.
#
# Source: Project01_Test_Led, Project02_Test_Key, Project04_SDRAM, Project05_CP2102_UART, and Project08_VGA
# example projects from the QMTECH Cyclone IV Starter Kit board package.
#
# The device and the top level are set by the FuseSoC tool options, not here.

set_global_assignment -name RESERVE_ALL_UNUSED_PINS "AS INPUT TRI-STATED"
set_global_assignment -name CYCLONEII_RESERVE_NCEO_AFTER_CONFIGURATION "USE AS REGULAR IO"

set_global_assignment -name OPTIMIZE_HOLD_TIMING "ALL PATHS"
set_global_assignment -name OPTIMIZE_MULTI_CORNER_TIMING ON
set_global_assignment -name FITTER_EFFORT "STANDARD FIT"
set_global_assignment -name TIMING_ANALYZER_MULTICORNER_ANALYSIS ON
set_global_assignment -name MIN_CORE_JUNCTION_TEMP 0
set_global_assignment -name MAX_CORE_JUNCTION_TEMP 85
set_global_assignment -name DEVICE_FILTER_PACKAGE FBGA
set_global_assignment -name DEVICE_FILTER_PIN_COUNT 484

# 50 MHz oscillator
set_location_assignment PIN_T2  -to qc4_clock_50
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to qc4_clock_50

# reset and user buttons (active low: 0 = pressed)
set_location_assignment PIN_A8  -to qc4_rstn
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to qc4_rstn
set_location_assignment PIN_J4  -to qc4_key
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to qc4_key

# LED (1 = lit)
set_location_assignment PIN_E3  -to qc4_led
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to qc4_led

# CP2102 USB-UART (3.3-V LVTTL, up to 921600 baud)
set_location_assignment PIN_Y21 -to qc4_uart_rxd
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to qc4_uart_rxd
set_location_assignment PIN_Y22 -to qc4_uart_txd
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to qc4_uart_txd
