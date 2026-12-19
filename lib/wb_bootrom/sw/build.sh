#!/bin/bash
# Builds the loader: absldr.bin and the ROM image absldr.mem (256 words = 512 bytes, the window of wb_bootrom), with the PDP-11 binutils
# (pdp11-aout-*, the docker image of the project). Usage: build.sh [OUTDIR]  (default: this directory)
set -e
cd "$(dirname "$0")"
OUT=${1:-.}
T=$(mktemp -d)
pdp11-aout-as -o $T/absldr.o absldr.s
pdp11-aout-ld -Ttext 0 -o $T/absldr.out $T/absldr.o
pdp11-aout-objcopy -O binary $T/absldr.out $OUT/absldr.bin
python3 mkrom.py $OUT/absldr.bin $OUT/absldr.mem 256
echo "absldr: $(stat -c %s $OUT/absldr.bin) bytes"
rm -rf $T
