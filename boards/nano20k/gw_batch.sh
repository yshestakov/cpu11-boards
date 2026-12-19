#!/bin/bash
# Builds of boards/nano20k targets, several at a time, one RESULT line each:
#   gw_batch.sh [-j N] target...             build the targets (default place/route options), N at a time (default 6)
#   gw_batch.sh [-j N] --sweep target...     all combinations of -place_option 0/1 and -route_option 0/1/2 except the default (p1 r2)
# RESULT <target> [<tag>] <options> | <clock> Fmax | LUT | failed
# Fmax is the maximum frequency of the system clock from the timing analysis; pass = Fmax at or above the clock.
# The build roots are $HOME/work/tmp/nano20k-<target>[-<tag>] (see gw_fusesoc.sh), the bitstreams impl/pnr/project.fs in them.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if [ "${1:-}" = "--one" ]; then            # internal: --one target tag opts
  T=$2; TAG=$3; OPTS=$4
  OUT=$(GW_TAG=$TAG GW_OPTS=$OPTS "$HERE/gw_fusesoc.sh" "$T" 2>&1)
  D=$(ls -d "$HOME"/work/tmp/nano20k-"$T"${TAG:+-$TAG}/yshestakov_boards_nano20k_*/"$T"-icarus 2>/dev/null | head -1)
  FM=$(echo "$OUT" | grep -o "CLKOUT.default_gen_clk [0-9.]*([A-Za-z]*) [0-9.]*" | head -1)
  LUT=$(grep -m1 -o "LUT,ALU,ROM16 *| *[0-9]*" "$D/impl/pnr/project.rpt.txt" 2>/dev/null)
  echo "RESULT $T [$TAG] $OPTS | $FM | $LUT | $(echo "$OUT" | grep -c FAILED) failed"
  exit 0
fi
J=6; SWEEP=0
while [ $# -gt 0 ]; do
  case $1 in -j) J=$2; shift 2;; --sweep) SWEEP=1; shift;; *) break;; esac
done
[ $# -gt 0 ] || { sed -n 2,7p "$0"; exit 1; }
for t in "$@"; do
  if [ $SWEEP = 1 ]; then
    for p in 0 1; do for r in 0 1 2; do
      [ "$p$r" = "12" ] && continue
      printf '%s\0%s\0%s\0' "$t" "p${p}r${r}" "-place_option $p;-route_option $r"
    done; done
  else
    printf '%s\0%s\0%s\0' "$t" "" ""
  fi
done | xargs -0 -n3 -P "$J" "$0" --one
