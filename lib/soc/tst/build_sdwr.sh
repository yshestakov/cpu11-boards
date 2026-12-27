#!/bin/sh
# build_sdwr.sh LBA [COUNT [WEN [OUTDIR]]] - the .lda tape of sdwr.s, the CMD24 write test of the Tang Nano 9K (docs/rt11_sd.md, work package 0).
# THE TAPE WRITES TO THE CARD, to the sectors LBA .. LBA + COUNT - 1 (COUNT 1 .. 8, default 4) when WEN is 1. There is no default LBA: name the scratch sectors.
# WEN = 0 (default): the probe, it only reads. The sectors 0 and 1 are refused. WFORCE=1 in the environment lets the test write into sectors that are not all zero.
# WTRACE=1 in the environment (with WEN 1): one write of the first sector with a polled trace of CMD and CSR (sdwr_trace_<LBA>.lda).
# The tape goes to OUTDIR (default: $TMPDIR or /tmp), never into the repository: it holds the sector numbers of one card. pdp11-aout-as/ld must be on PATH, mkmem.py, mem2lda.py.
[ -n "$1" ] || { sed -n 2,6p "$0"; exit 1; }
LBA=$1; N=${2:-4}; WEN=${3:-0}; OUT=${4:-${TMPDIR:-/tmp}}
cd "$(dirname "$0")" || exit 1
T=${TMPDIR:-/tmp}/sdwrbuild.$$
mkdir -p "$T" || exit 1
EXTRA=""; [ -n "$WFORCE" ] && EXTRA="--defsym WFORCE=1"
NAME=sdwr_w${WEN}_${LBA}_${N}
[ -n "$WTRACE" ] && { EXTRA="$EXTRA --defsym WTRACE=1"; NAME=sdwr_trace_${LBA}; }
pdp11-aout-as -I . --defsym PHYINIT=027 --defsym NANO=1 --defsym WLBAL=$((LBA & 65535)) --defsym WLBAH=$((LBA >> 16)) --defsym WCNT=$N --defsym WEN=$WEN $EXTRA -o "$T/sdwr.o" sdwr.s &&
pdp11-aout-ld -Ttext 0 -o "$T/sdwr.out" "$T/sdwr.o" &&
python3 mkmem.py "$T/sdwr.out" "$T/sdwr.mem" &&
python3 ../../wb_bootrom/sw/mem2lda.py "$T/sdwr.mem" "$OUT/$NAME.lda" --start 01000
RC=$?
rm -rf "$T"
exit $RC
