#!/bin/bash
# SPDX-License-Identifier: MIT
# program_qa7.sh - load a bitstream into the QA7 (Artix-7 xc7a35t) with Vivado in batch mode: the SRAM only, nothing is written to a flash.
#   tools/program_qa7.sh FILE.bit
# FILE.bit is the bitstream of a build: <build-root>/yshestakov_boards_qa7_0.1.0/<target>-vivado/yshestakov_boards_qa7_0.1.0.runs/impl_1/qa7_top.bit
# (docs/board-qa7.md "Run it"). Programming replaces what the board runs: do it only on the request of the owner of the board (AGENTS.md).
#
# It refuses while a process has the serial port of the QA7 open (a bridge, cpu11_mux.py, sdsrv.py): a bridge that keeps sending into a new bitstream
# has hung the card server (wb_sdsrv) of the board before. Stop it first (by its pid file, never by a pattern of its command line), then run this again.
#
# Environment (all optional):
#   VIVADO_SETTINGS    the settings64.sh of Vivado (default /opt/xilinx/Vivado/2023.2/settings64.sh)
#   VIVADO_EXTRA_LIBS  a directory for LD_LIBRARY_PATH (a workaround of the Vivado 2023.2 libraries on a newer host, see docs/board-qa7.md)
#   HW_SERVER          host:port of a remote hw_server (default: the local one, started by Vivado)
#   QA7_PORT           the serial port of the board (default: the first /dev/serial/by-id/usb-Silicon_Labs_CP2102*)
#   PROGRAM_QA7_FORCE  1: skip the check of the serial port
# Exit: 0 loaded, 1 the port is in use, 2 usage; the "End of startup status: HIGH" line of Vivado is printed when the FPGA is configured.
set -u
BIT=${1:-}
if [ -z "$BIT" ] || [ ! -f "$BIT" ]; then echo "usage: $0 FILE.bit" >&2; exit 2; fi
PORT=${QA7_PORT:-$(ls /dev/serial/by-id/usb-Silicon_Labs_CP2102* 2>/dev/null | head -1)}
if [ -z "${PROGRAM_QA7_FORCE:-}" ] && [ -n "$PORT" ] && [ -e "$PORT" ]; then
   HOLD=$(fuser "$(readlink -f "$PORT")" 2>/dev/null)
   if [ -n "$HOLD" ]; then
      echo "$0: the serial port $PORT is open by:" >&2
      for p in $HOLD; do ps -o pid=,args= -p "$p" | cut -c1-140 >&2; done
      echo "stop it (kill the pid of its pid file), then run again; PROGRAM_QA7_FORCE=1 overrides" >&2
      exit 1
   fi
fi
. "${VIVADO_SETTINGS:-/opt/xilinx/Vivado/2023.2/settings64.sh}" 2>/dev/null
[ -n "${VIVADO_EXTRA_LIBS:-}" ] && export LD_LIBRARY_PATH="$VIVADO_EXTRA_LIBS:${LD_LIBRARY_PATH:-}"
T=$(mktemp "${TMPDIR:-/tmp}/program_qa7_XXXXXX.tcl")
trap 'rm -f "$T"' EXIT
if [ -n "${HW_SERVER:-}" ]; then CONNECT="connect_hw_server -url $HW_SERVER"; else CONNECT="connect_hw_server"; fi
cat > "$T" <<TCL
open_hw_manager
$CONNECT
open_hw_target
set dev [lindex [get_hw_devices xc7a35t*] 0]
current_hw_device \$dev
refresh_hw_device \$dev
set_property PROGRAM.FILE {$BIT} \$dev
program_hw_devices \$dev
close_hw_manager
TCL
vivado -mode batch -nojournal -nolog -source "$T" 2>&1 | grep -E "End of startup|ERROR: \[|Failed"
exit "${PIPESTATUS[0]}"
