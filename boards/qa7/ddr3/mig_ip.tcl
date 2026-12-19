# Creates the MIG 7-series DDR3 controller of the QA7 in the Vivado project (run by the project script written by FuseSoC/edalize,
# qa7_ddr3_mig.prj is copied next to it into the work root). The same configuration as create_mig.tcl.
set prj [file normalize qa7_ddr3_mig.prj]
if {![file exists $prj]} {
    set prj [file normalize [file join [file dirname [info script]] qa7_ddr3_mig.prj]]
}
puts "MIG configuration: $prj"
create_ip -name mig_7series -vendor xilinx.com -library ip -module_name mig_7series_0
set_property -dict [list \
    CONFIG.XML_INPUT_FILE        $prj \
    CONFIG.RESET_BOARD_INTERFACE Custom \
    CONFIG.MIG_DONT_TOUCH_PARAM  Custom \
    CONFIG.BOARD_MIG_PARAM       Custom] [get_ips mig_7series_0]
generate_target all [get_ips mig_7series_0]
