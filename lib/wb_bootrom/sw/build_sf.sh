#!/bin/bash
# Builds absldr_sf (the loader with the SPI flash as the first tape): absldr_sf.bin and the ROM image absldr_sf.mem (256 words = 512 bytes, the window of wb_bootrom)
# and the flash images of the tests (mksf.py). Usage: build_sf.sh [OUTDIR]  (default: this directory); with SFR=<octal> the address of SQCTL (default 0177312)
set -e
cd "$(dirname "$0")"
OUT=${1:-.}
T=$(mktemp -d)
pdp11-aout-as ${SFR:+--defsym SFR=$SFR} -o $T/absldr_sf.o absldr_sf.s
pdp11-aout-ld -Ttext 0 -o $T/absldr_sf.out $T/absldr_sf.o
pdp11-aout-objcopy -O binary $T/absldr_sf.out $OUT/absldr_sf.bin
python3 mkrom.py $OUT/absldr_sf.bin $OUT/absldr_sf.mem 256
echo "absldr_sf: $(stat -c %s $OUT/absldr_sf.bin) bytes"
rm -rf $T
