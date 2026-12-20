# Pin locations of the SDRAM chip of the DE0 (4M x 16, 8 MB) for the ports de0_dram_* of de0_top.v (macro DE0_SDRAM).
#
# Taken from Table 4.15 "SDRAM pin assignments" of the DE0 User Manual (Terasic, 2012, Cyclone III edition); the node names are given as they are: edalize escapes
# the brackets itself when it writes the .qsf (an escape here ended up as two backslashes and the pins stayed unassigned). DRAM_ADDR[12] (PIN_C8) is not used by this chip and stays a reserved input. All 3.3-V LVTTL.

set DE0_DRAM_PINS {
   de0_dram_addr[0]  PIN_C4   de0_dram_addr[1]  PIN_A3   de0_dram_addr[2]  PIN_B3   de0_dram_addr[3]  PIN_C3
   de0_dram_addr[4]  PIN_A5   de0_dram_addr[5]  PIN_C6   de0_dram_addr[6]  PIN_B6   de0_dram_addr[7]  PIN_A6
   de0_dram_addr[8]  PIN_C7   de0_dram_addr[9]  PIN_B7   de0_dram_addr[10] PIN_B4   de0_dram_addr[11] PIN_A7
   de0_dram_dq[0]  PIN_D10  de0_dram_dq[1]  PIN_G10  de0_dram_dq[2]  PIN_H10  de0_dram_dq[3]  PIN_E9
   de0_dram_dq[4]  PIN_F9   de0_dram_dq[5]  PIN_G9   de0_dram_dq[6]  PIN_H9   de0_dram_dq[7]  PIN_F8
   de0_dram_dq[8]  PIN_A8   de0_dram_dq[9]  PIN_B9   de0_dram_dq[10] PIN_A9   de0_dram_dq[11] PIN_C10
   de0_dram_dq[12] PIN_B10  de0_dram_dq[13] PIN_A10  de0_dram_dq[14] PIN_E10  de0_dram_dq[15] PIN_F10
   de0_dram_ba_0 PIN_B5   de0_dram_ba_1 PIN_A4
   de0_dram_ldqm PIN_E7   de0_dram_udqm PIN_B8
   de0_dram_ras_n PIN_F7  de0_dram_cas_n PIN_G8  de0_dram_cke PIN_E6  de0_dram_clk PIN_E5
   de0_dram_we_n PIN_D6   de0_dram_cs_n PIN_G7
}

foreach {node pin} $DE0_DRAM_PINS {
   set n $node
   set_location_assignment $pin -to $n
   set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to $n
}

# the output registers of the controller (address, bank, strobes, masks) go into the I/O cells where Quartus can do it
foreach {node} {de0_dram_addr[*] de0_dram_ba_0 de0_dram_ba_1 de0_dram_ras_n de0_dram_cas_n de0_dram_we_n de0_dram_cs_n de0_dram_ldqm de0_dram_udqm} {
   set n $node
   set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to $n
}
