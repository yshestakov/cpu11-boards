# The button SW2 and the LED 0 of the core board (ports qa7_reset_n and qa7_led[0] of qa7_top.v). Not used by the builds with the microSD slot (macro QA7_SDIO):
# the same pins are SD_CMD (K5, with the 4.7 kOhm pull-up of the button) and SD_CLK (E6) of the slot of the daughter board, see qa7_sd.xdc.
set_property PACKAGE_PIN K5 [get_ports qa7_reset_n]
set_property IOSTANDARD LVCMOS33 [get_ports qa7_reset_n]
set_property PACKAGE_PIN E6 [get_ports {qa7_led[0]}]
set_property IOSTANDARD LVCMOS33 [get_ports {qa7_led[0]}]
