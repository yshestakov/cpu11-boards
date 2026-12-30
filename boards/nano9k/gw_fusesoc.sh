#!/usr/bin/env bash
# Build a target of boards/nano9k with FuseSoC and the Gowin IDE (gw_sh), on samar:
#   boards/nano9k/gw_fusesoc.sh <target> [build_root]       # build_root default: $HOME/work/tmp/nano9k-<target>
# The bitstream is <build_root>/.../impl/pnr/project.fs, its timing report impl/pnr/project_tr_content.html; the script prints
# the path and the maximum frequencies of the system clocks. It does not program the board (gw.sh load <file.fs>).
# GW_OPTS="-place_option 1;-route_option 2" adds set_option lines (separated by ;), GW_TAG=name is appended to the default build root.
# Per-target default of GW_OPTS (when GW_OPTS is unset or empty): vm3_psram_sd_rom_22_5 uses place 0 / route 2 (the default p1 r2 left 1 net unrouted, PR0004, docs/sdcard.md);
# <cpu>_psram_flash_* use -use_mspi_as_gpio 1 (the pins of the SPI flash).
set -euo pipefail
T=${1:?usage: $0 <target> [build_root]}
ROOT=${2:-$HOME/work/tmp/nano9k-$T${GW_TAG:+-$GW_TAG}}
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
mkdir -p "$ROOT"
# FuseSoC only writes the sources and the EDAM file (tool icarus, see gw_project.py); the Gowin project is made from the EDAM file
( cd "$REPO" && fusesoc --config fusesoc.conf run --build-root "$ROOT" --target="$T" --setup yshestakov:boards:nano9k ) >"$ROOT/fusesoc.log" 2>&1 \
   || { tail -20 "$ROOT/fusesoc.log"; exit 1; }
W=$(echo "$ROOT"/yshestakov_boards_nano9k_*/"$T"-icarus)
cd "$W"
case "$T" in
  vm3_psram_sd_rom_22_5) GW_OPTS=${GW_OPTS:-"-place_option 0;-route_option 2"};;
  *_psram_flash_*) GW_OPTS=${GW_OPTS:-"-use_mspi_as_gpio 1"};;    # the MSPI pins (the SPI flash of the board) are ordinary I/O: docs/spiflash.md
esac
OPT=()
IFS=";" read -ra O <<< "${GW_OPTS:-}"
for o in "${O[@]}"; do [ -n "$o" ] && OPT+=(--option "$o"); done
python3 "$HERE/gw_project.py" ./*.eda.yml "${OPT[@]}"
GW=${GW:-gw.sh}
"$GW" sh nano9k_project.tcl >gowin.log 2>&1 || true
if grep -q "ERROR" gowin.log; then grep ERROR gowin.log | head; echo "FAILED, see $W/gowin.log"; exit 1; fi
echo "bitstream: $W/impl/pnr/project.fs"
python3 -I - <<'PY'
import re, html
t = open('impl/pnr/project_tr_content.html').read()
t = html.unescape(re.sub(r'\s+', ' ', re.sub(r'<[^>]+>', ' ', t)))
i = t.find('Max Frequency Summary')
print(t[i:i + 160])
PY
