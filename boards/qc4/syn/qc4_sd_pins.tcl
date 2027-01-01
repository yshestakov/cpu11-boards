# Pin locations of the microSD slot on PMOD connector J10 of the QC4 board for the ports qc4_sd_* of qc4_top.v
# (macro QC4_SDIO). The slot is a PMOD SD module installed by the user.
#
# Pinout (SPI labels; in SD native mode: DI = CMD, DO = DAT0):
#   CS  = J1  (DAT3/CS, driven high by the top to keep the card in SD native mode)
#   DI  = H1  (CMD, host → card, bidirectional in SD native mode)
#   DO  = F1  (DAT0, card → host, bidirectional in SD native mode)
#   CLK = E1

set_location_assignment PIN_E1 -to qc4_sd_clk
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to qc4_sd_clk

set_location_assignment PIN_H1 -to qc4_sd_cmd
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to qc4_sd_cmd

set_location_assignment PIN_F1 -to qc4_sd_dat0
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to qc4_sd_dat0

set_location_assignment PIN_J1 -to qc4_sd_cs_n
set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to qc4_sd_cs_n
