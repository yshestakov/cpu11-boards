# The microSD slot of the QA7 daughter board for the ports qa7_sd_* of qa7_top.v (macro QA7_SDIO), the pins are in docs/board-qa7.md ("microSD slot"); the QMTech example
# Test07_MicroSD_Test (SPI mode) uses the same pins J5, K5, E6 and B5.
# E6 and K5 are shared with the LED 0 and the button SW2 of the core board (4.7 kOhm pull-up on K5: it is the pull-up of CMD; do not press SW2 while the card is in use), so such a build has neither.
# 1-bit mode (the default): DAT0 is the data line, DAT1 .. DAT3 are inputs that nothing drives (DAT3 low at CMD0 would select the SPI mode). With QA7_SDIO4 DAT0 .. DAT3 are the 4-bit data lines.
# Weak pull-ups (the SD specification asks the host for them) on CMD and the data lines.
set_property IOSTANDARD LVCMOS33 [get_ports {qa7_sd_clk qa7_sd_cmd qa7_sd_dat0 qa7_sd_dat1 qa7_sd_dat2 qa7_sd_dat3}]
set_property PACKAGE_PIN E6 [get_ports qa7_sd_clk]
set_property PACKAGE_PIN K5 [get_ports qa7_sd_cmd]
set_property PACKAGE_PIN B5 [get_ports qa7_sd_dat0]
set_property PACKAGE_PIN B6 [get_ports qa7_sd_dat1]
set_property PACKAGE_PIN J4 [get_ports qa7_sd_dat2]
set_property PACKAGE_PIN J5 [get_ports qa7_sd_dat3]
set_property PULLUP true [get_ports {qa7_sd_cmd qa7_sd_dat0 qa7_sd_dat1 qa7_sd_dat2 qa7_sd_dat3}]
