#!/bin/bash
# SPDX-License-Identifier: MIT
# program_de0.sh - load a bitstream into the DE0 (Cyclone III EP3C16) with quartus_pgm from the Quartus container (q13.sh): the SRAM only, nothing is written to a flash.
#   tools/program_de0.sh FILE.sof
# FILE.sof is the bitstream of a build: <build-root>/yshestakov_boards_de0_0.1.0/<target>-quartus/yshestakov_boards_de0_0_1_0.sof (docs/board-de0.md "Build").
# Programming replaces what the board runs: do it only on the request of the owner of the board (AGENTS.md).
#
# The cable is found by listing them (`quartus_pgm -l`): the number in "USB-Blaster [1-2]" is the USB port and changes with it, so it is not written here.
# The container sees only the current directory, so the script changes into the directory of the file.
# It refuses while a process has the serial port of the DE0 open (a bridge, cpu11_mux.py, sdsrv.py): a bridge that keeps sending into a new bitstream
# hung the card server (wb_sdsrv) of the QA7 before. Stop it first (by its pid file, never by a pattern of its command line), then run this again.
#
# Environment (all optional):
#   Q13                the wrapper of the Quartus container (default /usr/local/bin/q13.sh)
#   DE0_CABLE          the cable name as quartus_pgm -l prints it (default: the first USB-Blaster)
#   DE0_PORT           the serial port of the board (default: the first /dev/serial/by-id/usb-Prolific*, the USB-RS232 adapter of the DE0)
#   PROGRAM_DE0_FORCE  1: skip the check of the serial port
# Exit: 0 loaded, 1 the port is in use or no cable, 2 usage, else the exit code of quartus_pgm.
set -u
F=${1:-}
if [ -z "$F" ] || [ ! -f "$F" ]; then echo "usage: $0 FILE.sof" >&2; exit 2; fi
Q13=${Q13:-/usr/local/bin/q13.sh}
PORT=${DE0_PORT:-$(ls /dev/serial/by-id/usb-Prolific* 2>/dev/null | head -1)}
if [ -z "${PROGRAM_DE0_FORCE:-}" ] && [ -n "$PORT" ] && [ -e "$PORT" ]; then
   HOLD=$(fuser "$(readlink -f "$PORT")" 2>/dev/null)
   if [ -n "$HOLD" ]; then
      echo "$0: the serial port $PORT is open by:" >&2
      for p in $HOLD; do ps -o pid=,args= -p "$p" | cut -c1-140 >&2; done
      echo "stop it (kill the pid of its pid file), then run again; PROGRAM_DE0_FORCE=1 overrides" >&2
      exit 1
   fi
fi
DIR=$(cd "$(dirname "$F")" && pwd)
NAME=$(basename "$F")
cd "$DIR" || exit 1
CABLE=${DE0_CABLE:-$("$Q13" cmd quartus_pgm -l 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*m//g' | sed -n 's/^[0-9]*) *\(USB-Blaster.*[^ ]\) *$/\1/p' | head -1)}
if [ -z "$CABLE" ]; then echo "$0: no USB-Blaster found (quartus_pgm -l)" >&2; exit 1; fi
"$Q13" cmd quartus_pgm -c "$CABLE" -m jtag -o "p;$NAME" 2>&1 | tr -d '\r' | sed 's/\x1b\[[0-9;]*m//g' | grep -E "Successfully performed|Error|Info \(209060\)|Device .* 1|Programming"
exit "${PIPESTATUS[0]}"
