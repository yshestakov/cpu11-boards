# Timing constraints for the SDRAM pins of the DE0 targets with the SDRAM (macro DE0_SDRAM).
#
# The interface to the chip is not timed by TimeQuest: the data of the read are taken by a register of the cache clock (c0) from the chip that is clocked by
# c1, the same clock a little later; whether that works depends on the phase shift of c1 (DE0_SDRAM_PHASE of de0_pll_sdram.v), the delays of the pins and the
# board, and the access time of the chip. The phase was found on the board (docs/board-de0.md). Everything inside the FPGA is timed as usual.
set_false_path -to   [get_ports {de0_dram_*}]
set_false_path -from [get_ports {de0_dram_dq[*]}]

# The address of a request is on the input of the controller (wb_sdram_sdc: u_rd_addr, u_wr_addr, registers of c0) a whole clock before the request is raised and
# stays there until the access is done: the paths into the controller (c1, a few ns behind c0) have two clocks, the first of them is not looked at.
set_multicycle_path -setup 2 -end   -from [get_registers {*|u_rd_addr[*] *|u_wr_addr[*]}] -to [get_registers {*|sdram_ctrl:sdrc|*}]
set_multicycle_path -hold  1 -end   -from [get_registers {*|u_rd_addr[*] *|u_wr_addr[*]}] -to [get_registers {*|sdram_ctrl:sdrc|*}]
