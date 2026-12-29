#!/bin/bash
# SPDX-License-Identifier: MIT
# sd_test.sh - SD.SYS (rt11/SD.MAC) on RT-11 V5.3 under the SIMH model of wb_sdio (tools/simh/README.md).
#   sd_test.sh [-n FAILN] [-s FAILSKIP] [-x 'deposit sdio badcrc 2'] [sdt|fs]
# sdt: rt11/test/SDT.MAC, the data are checked on the card image afterwards (verify_sdt.py); fs: INITIALIZE, COPY and DIRECTORY on SD0:.
# -n / -s inject failures: the next FAILN read / write commands time out after FAILSKIP of them passed (SD.SYS retries 3 times a read, once a write).
# SDCPY=1: SD.SYS is assembled with the option SDCPY = 1 (the copy engine of wb_sdio moves the blocks of a CMD18 stream, docs/wb-sdcopy.md; the model has it).
# Environment: SIMH (the pdp11 of the fork, branch feat/pdp11-sdio-model), RT11_BASE (RT-11 V5.3 FB on an RL02 image that has been through its first boot),
# RT11_SCRIPTS (rt11fs.py and rt11_do.py of the simh-pdp11 skill), WORK (scratch directory), MKFS_EXFAT / FSCK_EXFAT (exfatprogs, for make_card.py).
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
SIMH=${SIMH:-$HOME/work/simh/BIN/pdp11}
RT11_SCRIPTS=${RT11_SCRIPTS:-$HOME/.claude/skills/simh-pdp11/scripts}
WORK=${WORK:-${TMPDIR:-/tmp}/sd_test}
: "${RT11_BASE:?RT11_BASE: an RT-11 V5.3 FB RL02 disk image (after the first-boot dialogue)}"
F=0; S=0; X=""
while getopts n:s:x: o; do case $o in n) F=$OPTARG;; s) S=$OPTARG;; x) X=$OPTARG;; *) exit 2;; esac; done
shift $((OPTIND - 1))
TEST=${1:-sdt}
mkdir -p "$WORK"; cd "$WORK"
[ -f card0.img ] || python3 "$HERE/make_card.py" card0.img --mb 64 --volume A.DSK:2048 --volume B.DSK:1024 --ini 'SD0=A.DSK\nSD1=B.DSK' >/dev/null
cp card0.img card.img
SDSRC="$REPO/rt11/SD.MAC"
if [ "${SDCPY:-0}" = 1 ]; then mkdir -p cpy; sed 's/^SDCPY\t= 0/SDCPY\t= 1/' "$SDSRC" > cpy/SD.MAC; SDSRC="$WORK/cpy/SD.MAC"; grep -q '^SDCPY.= 1' "$SDSRC" || { echo "SDCPY option not set"; exit 1; }; fi
cp "$RT11_BASE" rt11-work.dsk
sed "s/^boot rl0\$/deposit sdio failskip $S\ndeposit sdio failn $F\n$X\nboot rl0/" "$HERE/rt11.ini" > run.ini
python3 "$RT11_SCRIPTS/rt11fs.py" put rt11-work.dsk "$SDSRC" >/dev/null
BUILD=("MACRO SD" "LINK/EXECUTE:SD.SYS SD" "INSTALL SD" "LOAD SD")
case $TEST in
sdt)
  python3 "$RT11_SCRIPTS/rt11fs.py" put rt11-work.dsk "$REPO/rt11/test/SDT.MAC" >/dev/null
  python3 "$RT11_SCRIPTS/rt11_do.py" --sim "$SIMH" --cmd-timeout 100 run.ini "${BUILD[@]}" "MACRO SDT" "LINK SDT" "RUN SDT" > out.txt 2>&1 || true
  sed -n '/^\.RUN SDT/,/^SDT END/p' out.txt
  python3 "$HERE/verify_sdt.py" card.img card0.img || true ;;
fs)
  python3 "$RT11_SCRIPTS/rt11fs.py" put rt11-work.dsk "$REPO/rt11/test/SDSET.MAC" >/dev/null
  python3 "$RT11_SCRIPTS/rt11_do.py" --sim "$SIMH" --cmd-timeout 100 run.ini "${BUILD[@]}" "MACRO SDSET" "LINK SDSET" "RUN SDSET" \
    "INITIALIZE/NOQUERY SD0:" "COPY SD.MAC SD0:" "COPY SDSET.MAC SD0:" "DIRECTORY SD0:" "COPY SD0:SD.MAC X.TMP" "DIFFERENCES SD.MAC X.TMP" \
    "DELETE/NOQUERY SD0:SDSET.MAC" "DIRECTORY SD0:" > out.txt 2>&1 || true
  sed -n '/^\.RUN SDSET/,$p' out.txt | sed '/^Simulation stopped/,$d' ;;
scan)
  python3 "$RT11_SCRIPTS/rt11fs.py" put rt11-work.dsk "$REPO/rt11/SDSCAN.MAC" >/dev/null
  python3 "$RT11_SCRIPTS/rt11_do.py" --sim "$SIMH" --cmd-timeout 100 run.ini "${BUILD[@]}" "MACRO SDSCAN" "LINK SDSCAN" "RUN SDSCAN" > out.txt 2>&1 || true
  sed -n '/^\.RUN SDSCAN/,/^\.$/p' out.txt > scan.txt; cat scan.txt
  python3 "$REPO/tools/rt11sd_map.py" scan card.img > ref.txt || true
  echo "--- tools/rt11sd_map.py scan:"; cat ref.txt ;;
*) echo "unknown test $TEST"; exit 2 ;;
esac
