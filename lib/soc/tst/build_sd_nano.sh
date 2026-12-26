#!/bin/sh
# build_sd_nano.sh - sdnano_vec.mem (vm2 vm3 lsi f11 am4) and sdnano_jmp.mem (vm1 t11): the SD test program sdtest.s; sdspeed_vec.mem and sdspeed_jmp.mem: the raw read speed program sdrawspeed.s as a RAM image for the Tang Nano 9K (docs/board-nano9k.md);
# pdp11-aout-as/ld must be on PATH (binutils-pdp11-cross), mkmem.py; the output goes to the directory of this script
cd "$(dirname "$0")" || exit 1
T=${TMPDIR:-/tmp}/sdnanobuild.$$
mkdir -p "$T" || exit 1
for p in sdnano sdspeed sdls sdfspeed sdirq; do for v in vec jmp; do
  [ $p = sdirq ] && [ $v = jmp ] && continue
  d="--defsym PHYINIT=027"; [ $v = jmp ] && d="$d --defsym VM1=1"; [ $p = sdspeed ] && d="$d --defsym SPEED=1 --defsym NANO=1"; [ $p = sdls ] && d="$d --defsym LS=1 --defsym NANO=1"; [ $p = sdfspeed ] && d="$d --defsym FSPEED=1 --defsym NANO=1"; [ $p = sdirq ] && d="$d --defsym IRQ=1"
  pdp11-aout-as -I . $d -o "$T/$p$v.o" sdnano.s && pdp11-aout-ld -Ttext 0 -o "$T/$p$v.out" "$T/$p$v.o" && python3 mkmem.py "$T/$p$v.out" ${p}_$v.mem || exit 1
done; done
rm -rf "$T"
