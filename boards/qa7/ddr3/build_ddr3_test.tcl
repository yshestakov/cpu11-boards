# Build the DDR3 bring-up bitstream of the QA7 (qa7_ddr3_top: MIG + wb_ddr3 + wb_hostmem + wb_uart_mux).
#
#   vivado -mode batch -source build_ddr3_test.tcl -tclargs <work dir> [cache_aw]
#
# Result: <work dir>/prj/ddr3_test.runs/impl_1/qa7_ddr3_top.bit and timing_summary.txt in <work dir>.
set here  [file dirname [file normalize [info script]]]
set root  [file normalize $here/../../..]
set work  [file normalize [lindex $argv 0]]
set caw   [expr {[llength $argv] > 1 ? [lindex $argv 1] : 9}]
set part  xc7a35tftg256-1

file mkdir $work
create_project -force ddr3_test $work/prj -part $part

add_files [list \
    $here/rtl/qa7_ddr3_top.v \
    $here/rtl/wb_ddr3_mig.v \
    $root/lib/wb_hostmem/rtl/wb_hostmem.v \
    $root/lib/wb_ddr3/rtl/wb_ddr3.v \
    $root/lib/wb_uart_mux/rtl/wb_uart_mux.v \
    $root/lib/wb_uart_mux/rtl/wb_byte_fifo.v \
    $root/lib/wb_uart_mux/rtl/wb_ser.v \
    $root/boards/qa7/rtl/xpll.v]
set_property verilog_define {CONFIG_PLL_200=1} [current_fileset]
set_property generic "CACHE_AW=$caw" [current_fileset]

# the MIG
file mkdir $work/ip
create_ip -name mig_7series -vendor xilinx.com -library ip -module_name mig_7series_0 -dir $work/ip
set_property -dict [list \
    CONFIG.XML_INPUT_FILE        $here/qa7_ddr3_mig.prj \
    CONFIG.RESET_BOARD_INTERFACE Custom \
    CONFIG.MIG_DONT_TOUCH_PARAM  Custom \
    CONFIG.BOARD_MIG_PARAM       Custom] [get_ips mig_7series_0]
generate_target all [get_ips mig_7series_0]

add_files -fileset constrs_1 $here/syn/qa7_ddr3.xdc
set_property top qa7_ddr3_top [current_fileset]
update_compile_order -fileset sources_1

set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
open_run impl_1
report_timing_summary -file $work/timing_summary.txt -max_paths 5
report_utilization -file $work/utilization.txt
puts "BUILD DONE: [get_property STATUS [get_runs impl_1]]"
