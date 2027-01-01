# Pin locations of the SDRAM chip of the QC4 board for the ports qc4_dram_* of qc4_top.v (macro QC4_SDRAM).
#
# Source: Project04_SDRAM/CYCLONE_IV_SDRAM_RTL_Test.qsf from the QMTECH Cyclone IV Starter Kit board package.
# The chip has a 13-bit row address; the controller (wb_sdram_sdc) uses only the lower 12 bits (qc4_dram_addr[11:0]),
# the top drives qc4_dram_addr[12] = 0 to stay within the lower half of the chip. All 3.3-V LVTTL.

set QC4_DRAM_PINS {
   qc4_dram_addr[0]  PIN_V2   qc4_dram_addr[1]  PIN_V1   qc4_dram_addr[2]  PIN_U2   qc4_dram_addr[3]  PIN_U1
   qc4_dram_addr[4]  PIN_V3   qc4_dram_addr[5]  PIN_V4   qc4_dram_addr[6]  PIN_Y2   qc4_dram_addr[7]  PIN_AA1
   qc4_dram_addr[8]  PIN_Y3   qc4_dram_addr[9]  PIN_V5   qc4_dram_addr[10] PIN_W1   qc4_dram_addr[11] PIN_Y4
   qc4_dram_addr[12] PIN_V6
   qc4_dram_ba[0]   PIN_W2   qc4_dram_ba[1]   PIN_Y1
   qc4_dram_dq[0]   PIN_V11  qc4_dram_dq[1]   PIN_W10  qc4_dram_dq[2]   PIN_Y10  qc4_dram_dq[3]   PIN_V10
   qc4_dram_dq[4]   PIN_V9   qc4_dram_dq[5]   PIN_Y8   qc4_dram_dq[6]   PIN_W8   qc4_dram_dq[7]   PIN_Y7
   qc4_dram_dq[8]   PIN_AB5  qc4_dram_dq[9]   PIN_AA7  qc4_dram_dq[10]  PIN_AB7  qc4_dram_dq[11]  PIN_AA8
   qc4_dram_dq[12]  PIN_AB8  qc4_dram_dq[13]  PIN_AA9  qc4_dram_dq[14]  PIN_AB9  qc4_dram_dq[15]  PIN_AA10
   qc4_dram_ldqm    PIN_AA5  qc4_dram_udqm    PIN_W7
   qc4_dram_ras_n   PIN_AB3  qc4_dram_cas_n   PIN_AA4  qc4_dram_we_n    PIN_AB4  qc4_dram_cs_n    PIN_AA3
   qc4_dram_cke     PIN_W6   qc4_dram_clk     PIN_Y6
}

foreach {node pin} $QC4_DRAM_PINS {
   set n $node
   set_location_assignment $pin -to $n
   set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to $n
}

# fast output registers for the address, bank, control and mask signals
foreach {node} {qc4_dram_addr[*] qc4_dram_ba[*] qc4_dram_ras_n qc4_dram_cas_n qc4_dram_we_n qc4_dram_cs_n qc4_dram_ldqm qc4_dram_udqm} {
   set n $node
   set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to $n
}
