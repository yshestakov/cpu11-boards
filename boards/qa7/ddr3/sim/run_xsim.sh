#!/bin/bash
# Simulate wb_ddr3 with the real MIG, its PHY and the Micron DDR3 model in xsim (Vivado 2023.2).
#
#   run_xsim.sh <work dir> [CACHE_AW (default 5)] [random operations (default 300)]
#
# The first call generates the MIG and its example design (create_mig.tcl, about 2 minutes); the testbench is made from the
# example's sim_tb_top.v by mk_tb.py. Prints WB_DDR3 TEST PASSED / FAILED.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=$(mkdir -p "$1" && cd "$1" && pwd)
CAW=${2:-5}
NOPS=${3:-300}
. /opt/xilinx/Vivado/2023.2/settings64.sh

EX=$WORK/gen/ex/mig_7series_0_ex
if [ ! -d "$EX/imports" ]; then
    (cd "$WORK" && vivado -mode batch -nojournal -log gen.log -source "$HERE/../create_mig.tcl" -tclargs "$WORK/gen" ex > /dev/null)
fi
IMP=$EX/imports
RTL=$(find "$EX"/mig_7series_0_ex.gen/sources_1/ip/mig_7series_0/mig_7series_0/user_design/rtl -name '*.v' | grep -v 'mig_7series_0_mig\.v$')
[ -n "$RTL" ] || { echo "MIG sources not found"; exit 1; }

SIM=$WORK/sim_c$CAW${TAG:+_$TAG}
rm -rf "$SIM"; mkdir -p "$SIM"; cd "$SIM"
python3 "$HERE/mk_tb.py" "$IMP" "$SIM"
cp "$HERE"/wb_ddr3_test*.vh .
cp "$IMP"/ddr3_model_parameters.vh "$IMP"/ddr3_model.sv "$IMP"/wiredly.v .

xvlog -sv -d WB_DDR3_TB_CACHE_AW=$CAW -d WB_DDR3_TB_RANDOM_OPS=$NOPS ${TRACE:+-d WB_DDR3_TB_TRACE} -i . -i "$IMP" \
      $RTL "$HERE/../rtl/wb_ddr3_mig.v" "${WB_DDR3_RTL:-$HERE/../../../../lib/wb_ddr3/rtl/wb_ddr3.v}" \
      ddr3_model.sv wiredly.v tb_wb_ddr3.sv > xvlog.log 2>&1 || { grep -E "ERROR" xvlog.log | head; exit 1; }
xvlog "$VIVADO_ROOT/data/verilog/src/glbl.v" >> xvlog.log 2>&1 || xvlog /opt/xilinx/Vivado/2023.2/data/verilog/src/glbl.v >> xvlog.log 2>&1
xelab --relax --debug typical -L unisims_ver -L unimacro_ver -L secureip -L xpm tb_wb_ddr3 glbl -s tb_snap -timescale 1ps/1ps > xelab.log 2>&1 || { grep -E "ERROR" xelab.log | head; exit 1; }
xsim tb_snap -runall -log xsim.log > /dev/null 2>&1 || true
grep -E "^ERROR" xsim.log | head -6
grep -E "Calibration Done|directed|operations|WB_DDR3" xsim.log | grep -v "INFO: READ\|INFO: WRITE"
