#!/bin/sh
# build_bench.sh - vm1_psrambench.mem from vm1_psrambench.s (docs/psram.md): pdp11-aout-as/ld must be on PATH (binutils-pdp11-cross), mkmem.py; the output goes to the directory of this script
cd "$(dirname "$0")" || exit 1
T=${TMPDIR:-/tmp}/benchbuild.$$
mkdir -p "$T" || exit 1
for p in ${@:-vm1_psrambench}; do
  pdp11-aout-as -I . -o "$T/$p.o" $p.s && pdp11-aout-ld -Ttext 0 -o "$T/$p.out" "$T/$p.o" && python3 mkmem.py "$T/$p.out" $p.mem || exit 1
done
rm -rf "$T"
