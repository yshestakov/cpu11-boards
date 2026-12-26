#!/bin/sh
# build_sd_nano.sh - sdnano_vec.mem (vm2 vm3 lsi f11 am4) and sdnano_jmp.mem (vm1 t11): the SD test program sdtest.s; sdspeed_vec.mem and sdspeed_jmp.mem: the raw read speed program sdrawspeed.s as a RAM image for the Tang Nano 9K (docs/board-nano9k.md);
# pdp11-aout-as/ld must be on PATH (binutils-pdp11-cross), mkmem.py; the output goes to the directory of this script
cd "$(dirname "$0")" || exit 1
T=${TMPDIR:-/tmp}/sdnanobuild.$$
mkdir -p "$T" || exit 1
for p in sdnano sdspeed sdls sdfspeed sdirq; do for v in vec jmp; do
  d="--defsym PHYINIT=027"; [ $v = jmp ] && d="$d --defsym VM1=1"; [ $p = sdspeed ] && d="$d --defsym SPEED=1 --defsym NANO=1"; [ $p = sdls ] && d="$d --defsym LS=1 --defsym NANO=1"; [ $p = sdfspeed ] && d="$d --defsym FSPEED=1 --defsym NANO=1"; [ $p = sdirq ] && d="$d --defsym IRQ=1"
  pdp11-aout-as -I . $d -o "$T/$p$v.o" sdnano.s && pdp11-aout-ld -Ttext 0 -o "$T/$p$v.out" "$T/$p$v.o" && python3 mkmem.py "$T/$p$v.out" ${p}_$v.mem || exit 1
done; done
# the same programs as .lda tapes for the boot ROM of the Nano 9K targets <cpu>_psram_sd_rom_<MHz> (cpu11_mux.py --lda FILE), start 01000: <name>_nano.lda
for p in sdtest sdirq sdrawspeed sdls sdspeed; do
  pdp11-aout-as -I . --defsym PHYINIT=027 --defsym NANO=1 -o "$T/$p.o" $p.s && pdp11-aout-ld -Ttext 0 -o "$T/$p.out" "$T/$p.o" &&
  python3 mkmem.py "$T/$p.out" "$T/$p.mem" && python3 ../../wb_bootrom/sw/mem2lda.py "$T/$p.mem" ${p}_nano.lda --start 01000 || exit 1
done
rm -rf "$T"
