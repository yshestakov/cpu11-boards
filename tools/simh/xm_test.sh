#!/bin/bash
# SPDX-License-Identifier: MIT
# xm_test.sh - SD.SYS (rt11/SD.MAC) under the XM monitor of RT-11 V5.3 on the SIMH model of wb_sdio (tools/simh/README.md, docs/rt11_sd.md "XM").
#   xm_test.sh [sdt|xmt|fs|boot|all]
# The handler is assembled for the XM monitor with a prefix file XMTIM.MAC (BF = 1, MMG$T = 1, TIM$IT = 1: the SYSGEN options of the
# distribution RT11XM.SYS, which INSTALL compares; the distribution XM.MAC has no TIM$IT and INSTALL says "Conflicting SYSGEN options").
#   sdt:  rt11/test/SDT.MAC (the buffers are in the static region of the job), the card is checked on the host (verify_sdt.py)
#   xmt:  rt11/test/XMT.MAC, a virtual job whose buffer is a window of extended memory (.CRRG, .CRAW), writes the blocks 100 .. 102 of SD2:,
#         the card is checked on the host
#   fs:   INITIALIZE, COPY and DIFFERENCES on SD0:
#   boot: the layout of the owner's card: SD0 = SYS.DSK (FB, not touched), the XM system in SD1 = DISK1.DSK, a scratch SD2 = DISK2.DSK; the boot record
#         names DISK1.DSK, RT-11XM boots from it (the board-like machine 11/73, 2 MB, the tape lib/soc/tst/sdboot_nano.lda), SDSCAN, XMT, COPY, DIFFERENCES
# SDCPY=1: SD.SYS with the option SDCPY = 1 (the model of wb_sdio has no copy engine, so only the assembly and the link are checked: the board runs it).
# Environment as sd_test.sh: SIMH (a pdp11 of the fork, branch feat/pdp11-sdio-multi or later), RT11_BASE (RT-11 V5.3 on an RL02 image after
# the first boot dialogue), RT11_SCRIPTS, WORK, MKFS_EXFAT. The XM monitor is booted from a copy of RT11_BASE (COPY/BOOT of RT11XM.SYS).
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
SIMH=${SIMH:-$HOME/work/simh/BIN/pdp11}
RT11_SCRIPTS=${RT11_SCRIPTS:-$HOME/.claude/skills/simh-pdp11/scripts}
WORK=${WORK:-${TMPDIR:-/tmp}/xm_test}
TAPE=${TAPE:-$REPO/lib/soc/tst/sdboot_nano.lda}
: "${RT11_BASE:?RT11_BASE: an RT-11 V5.3 RL02 disk image (after the first-boot dialogue)}"
TEST=${1:-all}
mkdir -p "$WORK"; cd "$WORK"
put() { python3 "$RT11_SCRIPTS/rt11fs.py" put "$1" "$2" >/dev/null; }
DO() { python3 "$RT11_SCRIPTS/rt11_do.py" --sim "$SIMH" --date 02-OCT-99 --boot-timeout 120 --cmd-timeout 400 "$@" 2>&1; }
INI() {   # $1 = file, $2 = the system disk
cat > "$1" <<EOF
set cpu 11/73
set cpu 2048K
set tm disabled
set ts disabled
set tq disabled
set rp disabled
set hk disabled
set xq disabled
set rq disabled
set rk disabled
set rr disabled
set rf disabled
set rc disabled
set rx disabled
set ry disabled
set rl enabled
set rl0 rl02
attach rl0 $2
set sdio enabled
attach sdio card.img
set lpt disabled
set console wru=035
set tto 8b
boot rl0
EOF
}
printf 'BF\t= 1\nMMG$T\t= 1\nTIM$IT\t= 1\n' > XMTIM.MAC
# the system disk with the XM monitor: the distribution directory is full, so a few samples go first
cp "$RT11_BASE" xm.dsk
for f in VTMAC.MAC DEMOBG.MAC DEMOFG.MAC DEMOX1.MAC IVP.COM IVP.MAC MTB.COM; do python3 "$RT11_SCRIPTS/rt11fs.py" rm xm.dsk $f >/dev/null 2>&1 || true; done
INI xm.ini xm.dsk
[ -f card0.img ] || python3 "$HERE/make_card.py" card0.img --mb 64 --volume A.DSK:2048 --volume B.DSK:1024 --volume C.DSK:1024 --ini 'SD0=A.DSK\nSD1=B.DSK\nSD2=C.DSK' >/dev/null
cp card0.img card.img
DO xm.ini "COPY/BOOT DL0:RT11XM.SYS DL0:" "SQUEEZE/NOQUERY DL0:" > setup.txt || true
SDSRC="$REPO/rt11/SD.MAC"
if [ "${SDCPY:-0}" = 1 ]; then   # the option SDCPY = 1: the copy engine (the model of wb_sdio has none: only the assembly and the link are checked, and the board runs it)
  mkdir -p cpy; sed 's/^SDCPY\t= 0/SDCPY\t= 1/' "$SDSRC" > cpy/SD.MAC; SDSRC="$PWD/cpy/SD.MAC"
  grep -q '^SDCPY.= 1' "$SDSRC" || { echo "SDCPY option not set"; exit 1; }
fi
for f in "$SDSRC" "$REPO/rt11/SDSCAN.MAC" "$REPO/rt11/test/SDT.MAC" "$REPO/rt11/test/SDSET.MAC" "$REPO/rt11/test/XMT.MAC" XMTIM.MAC; do put xm.dsk "$f"; done
BUILD=("MACRO/OBJECT:SDX XMTIM+SD" "LINK/EXECUTE:SDX.SYS SDX" "INSTALL SD" "LOAD SD" "MACRO SDSET" "LINK SDSET" "MACRO SDSCAN" "LINK SDSCAN")
fail=0
bad=0
check() {   # the output of the test $1 must have the pattern $2 and no assembler, linker, monitor error
  grep -qE "$2" "out_$1.txt" && ! grep -qE "^\?(MACRO|LINK|MON|KMON-F-Conf)|Undefined|HALT instruction" "out_$1.txt" || bad=1
}
fin() { if [ $bad = 0 ]; then echo "$1: ok"; else echo "$1: FAILED"; fail=1; fi; bad=0; }
if [ "$TEST" = sdt ] || [ "$TEST" = all ]; then
  cp card0.img card.img
  DO xm.ini "${BUILD[@]}" "MACRO SDT" "LINK SDT" "RUN SDT" > out_sdt.txt || true
  # the same lines as under FB (sd_test.sh sdt): the status lines of SDT
  grep -q "^SIZE0 000000 004000" out_sdt.txt && grep -q "^EOF 000100" out_sdt.txt && grep -q "^UNMAP 000101" out_sdt.txt && grep -q "^SDT END" out_sdt.txt || bad=1
  python3 "$HERE/verify_sdt.py" card.img card0.img | tail -1 | grep -q "verify: OK" || bad=1
  check sdt "^SDT END"; fin sdt
fi
if [ "$TEST" = xmt ] || [ "$TEST" = all ]; then
  cp card0.img card.img
  DO xm.ini "${BUILD[@]}" "RUN SDSCAN" "MACRO XMT" "LINK/XM XMT" "RUN XMT" > out_xmt.txt || true
  sed -n '/^XMT:/,/^XMT END/p' out_xmt.txt | grep -v "^$"
  n=$(grep -cE "^(WR3|RD3|RD1x3|SIZE) 000000" out_xmt.txt)
  [ "$n" = 4 ] || bad=1
  LBA=$((16#$(python3 "$REPO/tools/rt11sd_map.py" scan card.img | sed -n 's/^SD2:.*LBA \([0-9A-F]*\).*/\1/p')))   # C.DSK, blocks 100 .. 102
  python3 - card.img $LBA <<'PY' || bad=1
import struct, sys
d = open(sys.argv[1], 'rb').read()
lba = int(sys.argv[2]) + 100
w = struct.unpack('<768H', d[lba * 512:lba * 512 + 1536])
sys.exit(0 if list(w) == [(1 + 3 * i) & 0xFFFF for i in range(768)] else 1)
PY
  check xmt "^XMT END"; fin xmt
fi
if [ "$TEST" = fs ] || [ "$TEST" = all ]; then
  cp card0.img card.img
  DO xm.ini "${BUILD[@]}" "RUN SDSET" "INITIALIZE/NOQUERY SD0:" "COPY SD.MAC SD0:" "COPY SDT.MAC SD0:" "DIRECTORY SD0:" "COPY SD0:SD.MAC X.TMP" "DIFFERENCES SD.MAC X.TMP" \
     "COPY SD0:SDT.MAC Y.TMP" "DIFFERENCES SDT.MAC Y.TMP" > out_fs.txt || true
  [ "$(grep -c 'No differences found' out_fs.txt)" = 2 ] || bad=1
  check fs "SD    .MAC"; fin fs
fi
if [ "$TEST" = boot ] || [ "$TEST" = all ]; then
  # the layout of the owner's card: SD0 = SYS.DSK (a system volume, not touched), SD1 = DISK1.DSK (the XM system: the RT-11 disk image, the XM
  # handler and the programs on it, the XM bootstrap by COPY/BOOT), SD2 = DISK2.DSK (a scratch volume); the boot record names DISK1.DSK
  python3 "$HERE/make_card.py" cardB.img --mb 64 --content SYS.DSK="$RT11_BASE" --content DISK1.DSK="$RT11_BASE" --volume DISK2.DSK:2048 \
     --ini 'SD0=SYS.DSK\nSD1=DISK1.DSK\nSD2=DISK2.DSK' >/dev/null
  cp cardB.img card.img
  DO xm.ini "${BUILD[@]}" "MACRO XMT" "LINK/XM XMT" "RUN SDSCAN" "COPY SDX.SYS SD1:" "COPY SDSCAN.SAV SD1:" "COPY XMT.SAV SD1:" \
     "UNPROTECT SD1:RK.SYS,SD1:RKX.SYS,SD1:DM.SYS,SD1:DMX.SYS,SD1:RF.SYS" "DELETE/NOQUERY SD1:RK.SYS,SD1:RKX.SYS,SD1:DM.SYS,SD1:DMX.SYS,SD1:RF.SYS" \
     "COPY/BOOT:SD SD1:RT11XM.SYS SD1:" > out_bootbuild.txt || true
  python3 "$REPO/tools/rt11sd_map.py" write card.img --volume DISK1.DSK --yes | tail -1
  { echo "set cpu 11/73"; echo "set cpu 2048K"; for d in rk rr rl rq tq tm ts hk rx ry rf lpt rc rp xq; do echo "set $d disabled"; done
    echo "set sdio enabled"; echo "attach sdio card.img"; echo "set console wru=035"; echo "set tto 8b"; echo "load $TAPE"; echo "deposit pc 1000"; echo "go"; } > boot.ini
  DO boot.ini "RUN SY:SDSCAN" "RUN SY:XMT" "COPY SY:SDX.SYS SY:SD2.TMP" "DIFFERENCES SY:SDX.SYS SY:SD2.TMP" "DELETE SY:SD2.TMP" > out_boot.txt || true
  grep -q "RT-11XM  V05.03" out_boot.txt && grep -q "No differences found" out_boot.txt && grep -q "SDSCAN: unit table loaded" out_boot.txt \
     && [ "$(grep -cE '^(WR3|RD3|RD1x3|SIZE) 000000' out_boot.txt)" = 4 ] || bad=1
  check boot "RT-11XM  V05.03"; fin boot
fi
exit $fail
