#!/bin/sh
# build_sd_nano.sh - the .lda tapes of the SD card programs for the Tang Nano 9K targets <cpu>_psram_sd_rom_<MHz> (boot ROM, cpu11_mux.py --lda FILE, docs/sdcard.md): <name>_nano.lda
# for sdtest, sdirq, sdrawspeed, sdls, sdspeed, sdpart, sdint1, sdboot, sdtiming, sdstream, sdcopy, sdcpuload, sfprobe (the flash probe: docs/spiflash.md): the sources of the DE0 and QA7 tapes with PHYINIT = 027 (the slow start-up clock of the SD card at the slow system clock of the 9K) and NANO = 1, start 01000;
# pdp11-aout-as/ld must be on PATH (binutils-pdp11-cross), mkmem.py, mem2lda.py; the output goes to the directory of this script
cd "$(dirname "$0")" || exit 1
T=${TMPDIR:-/tmp}/sdnanobuild.$$
mkdir -p "$T" || exit 1
for p in sdtest sdirq sdrawspeed sdls sdspeed sdpart sdint1 sdboot sdtiming sdstream sdcopy sdcpuload sfprobe; do
  pdp11-aout-as -I . --defsym PHYINIT=027 --defsym NANO=1 -o "$T/$p.o" $p.s && pdp11-aout-ld -Ttext 0 -o "$T/$p.out" "$T/$p.o" &&
  python3 mkmem.py "$T/$p.out" "$T/$p.mem" && python3 ../../wb_bootrom/sw/mem2lda.py "$T/$p.mem" ${p}_nano.lda --start 01000 || exit 1
done
rm -rf "$T"
