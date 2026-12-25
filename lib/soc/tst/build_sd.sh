#!/bin/sh
# build_sd.sh [sdtest|sdls ...] - the tapes of the SD card programs (docs/sdcard.md): pdp11-aout-as/ld, mkmem.py, mem2lda.py; the output goes to the directory of this script
cd "$(dirname "$0")" || exit 1
T=${TMPDIR:-/tmp}/sdbuild.$$
mkdir -p "$T" || exit 1
for p in ${@:-sdtest sdls sdget tickt sdspeed sdrawspeed sdblk1 rt11ls sdscan sdhome sdmap sd4speed sdmulti}; do
  pdp11-aout-as -I . -o "$T/$p.o" $p.s && pdp11-aout-ld -Ttext 0 -o "$T/$p.out" "$T/$p.o" &&
  python3 mkmem.py "$T/$p.out" "$T/$p.mem" && python3 ../../wb_bootrom/sw/mem2lda.py "$T/$p.mem" $p.lda --start 01000 || exit 1
done
rm -rf "$T"
