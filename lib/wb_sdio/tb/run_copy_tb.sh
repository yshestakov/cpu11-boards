#!/bin/bash
# SPDX-License-Identifier: MIT
# run_copy_tb.sh [rtl.v] [-- vvp args]: builds wb_sdcopy_tb with Icarus without fusesoc (deps/sdspi + the model of the card) and runs it.
#   further arguments go to vvp (+ff: stop after the first case that fails)
#   rtl.v: another copy of wb_sdio.v (the mutations of wb_sdcopy_mut.sh); default lib/wb_sdio/rtl/wb_sdio.v. Scratch: $SCRATCH (default $HOME/work/tmp/copy-iv)
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO=$(cd "$HERE/../../.." && pwd)
SD=$REPO/deps/sdspi
RTL=${1:-$HERE/../rtl/wb_sdio.v}
OUT=${SCRATCH:-$HOME/work/tmp/copy-iv}/$$
mkdir -p "$OUT"
iverilog -g2012 -s wb_sdcopy_tb -o "$OUT/tb.vvp" \
  $SD/rtl/sdio/{sdio_top,sdio,sdwb,sdckgen,sdcmd,sdtxframe,sdrxframe,sdfrontend}.v $SD/rtl/afifo.v $SD/rtl/iobuf_generic.v \
  $SD/bench/verilog/{mdl_sdio,mdl_sdcmd,mdl_sdrx,mdl_sdtx}.v "$RTL" "$HERE/wb_sdcopy_tb.v" || { echo "COMPILE FAILED"; exit 2; }
( cd "$OUT" && stdbuf -oL vvp -n tb.vvp "${@:2}" ) 
rc=$?
rm -rf "$OUT"
exit $rc
