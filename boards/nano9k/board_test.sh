#!/bin/bash
# Board tests of boards/nano9k builds (loads the bitstream into the SRAM of the board: run it only when you want that!):
#   board_test.sh link target...    tools/board_link_test.py --chunk 32 (the t11 with --program t11); plain targets <cpu>_mux_<MHz>
#   board_test.sh dbg  target...    tools/board_dbg_test.py --soak and a short GDB session; debug targets <cpu>_mux_dbg_<MHz>
#   board_test.sh gdb  target...    GDB session with a C program (gdb-port/example/main.c) compiled for the CPU: load, break add, bt, finish, watch
# One target after the other: stops the bridge of the board, loads $HOME/work/tmp/nano9k-<target>/.../project.fs (build it with gw_fusesoc.sh),
# starts tools/cpu11_mux.py on the UART of the BL702 (921600 baud; /dev/ttyUSB1 on samar, NANO9K_TTY) and, for dbg and gdb, tools/cpu11_gdb.py on port 3368.
# Logs: $HOME/work/tmp/nano-tests/<mode>_<target>.log; one DONE line per target.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
R=$(cd "$HERE/../.." && pwd)
TTY=${NANO9K_TTY:-/dev/ttyUSB1}; PORT=3368
MODE=${1:?usage: board_test.sh link|dbg|gdb target...}; shift
LOGDIR=$HOME/work/tmp/nano-tests; mkdir -p "$LOGDIR"
stop() { for p in $(ps -eo pid,args | awk -v t="$TTY" '$0 ~ "cpu11_mux.py run " t || $0 ~ "cpu11_gdb.py --dev .*nano-tests" {print $1}'); do kill "$p" 2>/dev/null; done; }
for T in "$@"; do
  C=${T%%_*}; L=$LOGDIR/link-$MODE-$T; LOG=$LOGDIR/$MODE-$T.log
  stop; sleep 1
  F=$(ls "$HOME"/work/tmp/nano9k-"$T"/*/"$T"-icarus/impl/pnr/project.fs) || continue
  CH=4; [ $MODE = link ] && CH=3
  {
    echo "== $T  $F"
    gw.sh load "$F" 2>&1 | tr "\r" "\n" | tail -1; sleep 6
    rm -rf "$L"; mkdir -p "$L"; cd "$R" || exit 1
    # the first bridge started after a bitstream load never synchronised on the Nano 9K (the restart did): start it up to 3 times
    for try in 1 2 3; do
      rm -f "$L/pid"
      (nohup .venv/bin/python tools/cpu11_mux.py run "$TTY" --baud 921600 --channels $((CH+1)) --link-dir "$L" --pidfile "$L/pid" > "$L/bridge.log" 2>&1 &)
      sleep 4; tail -1 "$L/bridge.log"
      grep -q "link synchronised" "$L/bridge.log" && break
      [ -s "$L/pid" ] && kill "$(cat "$L/pid")" 2>/dev/null; sleep 1
    done
    if [ $MODE = link ]; then
      PROG=pi; [ "$C" = t11 ] && PROG=t11
      timeout 300 .venv/bin/python -u tools/board_link_test.py --link-dir "$L" --pidfile "$L/pid" --chunk 32 --program $PROG 2>&1
    else
      (nohup .venv/bin/python tools/cpu11_gdb.py --dev "$L/ch4" --listen 127.0.0.1:$PORT > "$L/gdbsrv.log" 2>&1 &)
      sleep 2
      GDB=build/gdb-pdp11/obj/gdb/gdb
      if [ $MODE = dbg ]; then
        echo "-- board_dbg_test --soak"
        timeout 600 .venv/bin/python -u tools/board_dbg_test.py --port $PORT --soak 2>&1 | tail -16
        echo "-- GDB session"
        timeout 90 $GDB -batch -nx -x gdb-port/pdp11.gdbinit -ex "set pagination off" -ex "target remote 127.0.0.1:$PORT" -ex "show architecture" \
          -ex "info registers pc sp r0" -ex 'x/3i $pc' -ex stepi -ex stepi -ex stepi -ex "info registers pc r0" -ex detach 2>&1 | grep -vE "^warning|^determining|^\[Inferior|^Reading"
      else
        case $C in vm1) OPT=-mbm1;; vm2) OPT=-mbm2;; *) OPT=-m10;; esac    # no setd/seti in main: an FPU-less CPU traps on them
        pdp11-aout-gcc -O0 $OPT -c gdb-port/example/main.c -o "$L/prog.o" && pdp11-aout-ld -Ttext 0x1000 -e _main -o "$L/prog.out" "$L/prog.o" || exit 1
        echo "-- compiled with $OPT"
        timeout 120 $GDB -batch -nx -x gdb-port/pdp11.gdbinit "$L/prog.out" -ex "set pagination off" -ex "set remotetimeout 30" -ex "target remote 127.0.0.1:$PORT" -ex load \
          -ex 'set $sp = 02000' -ex 'set $pc = main' -ex "break add" -ex continue -ex bt -ex finish -ex delete -ex 'watch *(short*)&counter' \
          -ex continue -ex continue -ex continue -ex "info registers pc" -ex detach 2>&1 | grep -vE "^warning|^determining|^\[Inferior|^Reading"
      fi
    fi
    .venv/bin/python tools/cpu11_panel.py --link-dir "$L" info 2>&1
  } > "$LOG" 2>&1
  case $MODE in
    link) echo "DONE $T: $(grep -E '^RESULT' "$LOG" | head -1)";;
    dbg)  echo "DONE $T: $(grep -E 'ALL OK|SOME FAILED' "$LOG" | tail -1), $(grep -c '^FAIL' "$LOG") failed";;
    gdb)  echo "DONE $T: $(grep -c '^Breakpoint 1, ' "$LOG") breakpoint, $(grep -c '^#[01] ' "$LOG") frames, $(grep -c 'Old value' "$LOG") watchpoint stops";;
  esac
done
stop
