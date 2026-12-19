# Generate the Xilinx MIG 7-series DDR3 controller of the QMTech QA7 (QM_XC7A35T_DDR3) and its example design,
# and optionally simulate the example design with xsim.
#
#   vivado -mode batch -source create_mig.tcl -tclargs <work dir> [ex|sim]
#
# qa7_ddr3_mig.prj is the MIG configuration of the QMTech example Test04_DDR3_mig_7series_0_ex (Vivado 2016.4, MIG 4.0/4.1),
# the variant with "No Buffer" system clock (the 200 MHz clock comes from an MMCM, not from a pin):
# The only change against the QMTech file: Debug_En OFF (no ILA/VIO/debug ports).
# MT41J128M16XX-15E, 16 bit, 2500 ps (400 MHz, DDR3-800), 4:1 PHY (ui_clk 100 MHz), 128 bit user data, byte masks.
set here [file dirname [file normalize [info script]]]
set work [file normalize [lindex $argv 0]]
set mode  [lindex $argv 1]          ;# "ex": also write the example design, "sim": and simulate it
set sim   [expr {$mode eq "sim"}]
set ex    [expr {$mode eq "sim" || $mode eq "ex"}]
set part  xc7a35tftg256-1

file mkdir $work $work/ip
create_project -force mig_gen $work/mig_gen -part $part
create_ip -name mig_7series -vendor xilinx.com -library ip -module_name mig_7series_0 -dir $work/ip
set_property -dict [list \
    CONFIG.XML_INPUT_FILE        $here/qa7_ddr3_mig.prj \
    CONFIG.RESET_BOARD_INTERFACE Custom \
    CONFIG.MIG_DONT_TOUCH_PARAM  Custom \
    CONFIG.BOARD_MIG_PARAM       Custom] [get_ips mig_7series_0]
generate_target all [get_ips mig_7series_0]
puts "MIG generated in $work/ip"

if {$ex} {
    open_example_project -force -in_process -dir $work/ex [get_ips mig_7series_0]
    # the example project is now the current one
    if {$sim} {
        set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
        launch_simulation -simset sim_1 -mode behavioral
        puts "xsim finished"
    }
}
