#!/bin/bash
# SPDX-License-Identifier: MIT
# boot_test.sh - RT-11 V5.3 boots from the SD card model with the boot tape (docs/rt11_sd.md, section 8; tools/simh/README.md)
#   boot_test.sh
# 1. a card (make_card.py): SYS.DSK = the RT-11 system disk image (RT11_BASE), B.DSK, RT11SDIO.INI
# 2. RT-11 boots from the RL02 image with SD.SYS built and installed; SDSCAN maps SD0 = SYS.DSK; SD.SYS, SDSCAN.SAV go onto SD0:;
#    COPY/BOOT writes the bootstrap of RT11FB.SYS (or RT11SJ.SYS) into blocks 0 and 2 .. 5 of SD0: (the primary boot comes from the .DRBOT of SD.SYS)
# 3. rt11sd_map.py writes the boot record into sector 1 of the card IMAGE (never a device)
# 4. the board-like machine (boot.ini: 11/23, no RL, only the SDIO model) runs lib/soc/tst/sdboot_nano.lda and boots from the card:
#    fb (line clock on), fbnoclk (line clock off), sj, fbscan (RUN SDSCAN with an INI that maps SD0 to another file: the boot unit must stay)
# Environment as sd_test.sh: SIMH, RT11_BASE, RT11_SCRIPTS, WORK, MKFS_EXFAT; the tape: TAPE (default lib/soc/tst/sdboot_nano.lda)
# SDCPY=1: SD.SYS is assembled with the option SDCPY = 1 (the copy engine of the model moves the blocks of a CMD18 stream, docs/wb-sdcopy.md)
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
SIMH=${SIMH:-$HOME/work/simh/BIN/pdp11}
RT11_SCRIPTS=${RT11_SCRIPTS:-$HOME/.claude/skills/simh-pdp11/scripts}
WORK=${WORK:-${TMPDIR:-/tmp}/boot_test}
TAPE=${TAPE:-$REPO/lib/soc/tst/sdboot_nano.lda}
: "${RT11_BASE:?RT11_BASE: an RT-11 V5.3 FB RL02 disk image (after the first-boot dialogue)}"
mkdir -p "$WORK"; cd "$WORK"
put() { python3 "$RT11_SCRIPTS/rt11fs.py" put "$1" "$2" >/dev/null; }
DO() { python3 "$RT11_SCRIPTS/rt11_do.py" --sim "$SIMH" --boot-timeout 120 --cmd-timeout 150 "$@" 2>&1; }
BOOTINI() {   # $1 = extra line (set clk disabled)
  { echo "; the board-like machine: 11/23, only the SDIO model (boot_test.sh)"; echo "set cpu 11/23"; echo "set cpu 256K"
    for d in rk rr rl rq tq tm ts hk rx ry rf lpt rc rp xq; do echo "set $d disabled"; done
    [ -n "$1" ] && echo "$1"
    echo "set sdio enabled"; echo "attach sdio card.img"; echo "set console wru=035"; echo "set tto 8b"
    echo "load $TAPE"; echo "deposit pc 1000"; echo "go"; } > "$2"
}
BASE_BLOCKS=$(( $(stat -c %s "$RT11_BASE") / 512 ))

echo "== the system volume"
python3 "$HERE/make_card.py" cardA.img --mb 64 --content SYS.DSK="$RT11_BASE" --volume B.DSK:1024 --ini 'SD0=SYS.DSK\nSD1=B.DSK' >/dev/null
cp cardA.img card.img; cp "$RT11_BASE" rt11-work.dsk; cp "$HERE/rt11.ini" run.ini
SDSRC="$REPO/rt11/SD.MAC"
if [ "${SDCPY:-0}" = 1 ]; then   # SD.SYS with the option SDCPY = 1 (the copy engine of the model moves the blocks of a CMD18 stream, docs/wb-sdcopy.md)
  mkdir -p cpy; sed 's/^SDCPY\t= 0/SDCPY\t= 1/' "$SDSRC" > cpy/SD.MAC; SDSRC="$WORK/cpy/SD.MAC"
  grep -q '^SDCPY.= 1' "$SDSRC" || { echo "SDCPY option not set"; exit 1; }
fi
for f in "$SDSRC" "$REPO/rt11/SDSCAN.MAC"; do put rt11-work.dsk "$f"; done
DO run.ini "MACRO SD" "LINK/EXECUTE:SD.SYS SD" "INSTALL SD" "LOAD SD" "MACRO SDSCAN" "LINK SDSCAN" "RUN SDSCAN" \
   "COPY SD.SYS SD0:" "COPY SDSCAN.SAV SD0:" "UNPROTECT SD0:RK.SYS,SD0:RKX.SYS,SD0:DM.SYS,SD0:DMX.SYS,SD0:RF.SYS" "DELETE/NOQUERY SD0:RK.SYS,SD0:RKX.SYS,SD0:DM.SYS,SD0:DMX.SYS,SD0:RF.SYS" "COPY/BOOT:SD SD0:RT11FB.SYS SD0:" "DIRECTORY/BRIEF SD0:SDSCAN.SAV" > session.txt || true
grep -E "^\?|Files copied|SDSCAN:" session.txt | head
cp card.img cardFB.img
START=$((16#$(python3 "$REPO/tools/rt11sd_map.py" scan cardFB.img | sed -n 's/.*LBA \([0-9A-F]*\).*/\1/p' | head -1)))   # the volume start of this card
echo "volume at sector $START"
# the same volume once more with the SJ bootstrap
cp cardFB.img card.img
DO run.ini "INSTALL SD" "LOAD SD" "RUN SDSCAN" "COPY/BOOT:SD SD0:RT11SJ.SYS SD0:" > session2.txt || true
cp card.img cardSJ.img
# a card whose INI maps SD0 to another file: the volume of cardFB.img moved there
dd if=cardFB.img of=vol.img bs=512 skip=$START count=$BASE_BLOCKS 2>/dev/null
python3 "$HERE/make_card.py" cardS.img --mb 64 --content SYS.DSK=vol.img --volume B.DSK:1024 --ini 'SD0=B.DSK' >/dev/null
for c in FB SJ S; do python3 "$REPO/tools/rt11sd_map.py" write card$c.img --volume SYS.DSK --yes | tail -1; done

fail=0
check() {   # name card ini expect-pattern commands...
  local name=$1 card=$2 ini=$3 pat=$4; shift 4
  cp "$card" card.img
  DO "$ini" "$@" > "boot_$name.txt" || true
  # the banner, the SD.SYS entry in the directory of SY: and no halt, timeout or monitor / directory / boot error
  if grep -qE "$pat" "boot_$name.txt" && grep -qE "^SD    .SYS" "boot_$name.txt" && ! grep -qE "^\?(MON|DIR|BOOT)|HALT instruction|timed out" "boot_$name.txt"; then echo "$name: ok"; else echo "$name: FAILED"; tail -20 "boot_$name.txt"; fail=1; fi
}
BOOTINI "" boot.ini
BOOTINI "set clk disabled" boot_noclk.ini
check fb cardFB.img boot.ini "RT-11FB  V05.03" "DIRECTORY/BRIEF SY:SD.SYS" "SHOW DEVICES" "COPY SY:SD.SYS SY:SD2.SYS" "DIFFERENCES SY:SD.SYS SY:SD2.SYS" "DELETE SY:SD2.SYS"
grep -E "No differences|SD    .SYS" boot_fb.txt | head -3
check fbnoclk cardFB.img boot_noclk.ini "RT-11FB  V05.03" "DIRECTORY/BRIEF SY:SD.SYS"
check sj cardSJ.img boot.ini "RT-11SJ  V05.03" "DIRECTORY/BRIEF SY:SD.SYS" "SHOW DEVICES"
# RK, DM, RF have their CSR inside the wb_sdio window (177400 .. 177477): the booted system must not list them as installed
for n in fb sj; do if grep -qE "^ +(RK|DM|RF) +Installed" boot_$n.txt; then echo "$n: RK / DM / RF installed: FAILED"; fail=1; fi; done
check fbscan cardS.img boot.ini "RT-11FB  V05.03" "RUN SY:SDSCAN" "DIRECTORY/BRIEF SY:SD.SYS"
grep -E "SD0: B.DSK|SD.SYS|Files," boot_fbscan.txt | head -4          # SDSCAN mapped SD0 to B.DSK; SY: (the boot unit) still reads
exit $fail
