# Quartus Prime settings of the QC4 targets that are not pins (see qc4_pins.tcl for those).
#
# wb_mem (with WB_MEM_BYTE_LANES) clears and fills its RAM in an initial block with loops of 2**ADDR_WIDTH iterations
# (8192 for 16 KB); the Quartus default limit for constant loops is 5000 ("Verilog HDL Loop error ... loop must terminate
# within 5000 iterations"). 65536 words (128 KB) is more than the biggest RAM of the SoC.
set_global_assignment -name VERILOG_CONSTANT_LOOP_LIMIT 65536
