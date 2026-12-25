# Pin locations of the SD card socket of the DE0 for the ports de0_sd_* of de0_top.v (macro DE0_SDIO).
#
# Taken from Table 4.14 "SD Card pin assignments" of the DE0 User Manual v1.1 (section 4.10; the same pins are in xen/de0/syn/de0.qsf). The socket is wired for the
# SPI mode and the 1-bit SD mode only: DAT1 and DAT2 of the card are not connected, there is no card-detect pin, the write-protect switch is SD_WP_N (active low).
# The node names are given as they are (edalize escapes the brackets itself, see de0_sdram_pins.tcl).

set DE0_SD_PINS {
   de0_sd_clk   PIN_Y21
   de0_sd_cmd   PIN_Y22
   de0_sd_dat0  PIN_AA22
   de0_sd_dat3  PIN_W21
   de0_sd_wp_n  PIN_W20
}

foreach {node pin} $DE0_SD_PINS {
   set n $node
   set_location_assignment $pin -to $n
   set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to $n
}
