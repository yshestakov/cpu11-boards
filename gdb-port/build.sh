#!/bin/bash
# build.sh - build a GDB for the PDP-11 (pdp11-aout) from upstream binutils-gdb plus the patches of this directory.
#
#   gdb-port/build.sh [BUILD_DIR]            # default BUILD_DIR: ../build/gdb-pdp11 (outside the source: it is big)
#
# UPSTREAM_REF is the commit of binutils-gdb the patches were made on. The sources are taken from SRC (an existing checkout that
# already has the patches, for example the branch pdp11-gdb of ~/work/gdb-pdp11) or, when SRC does not exist, cloned from
# UPSTREAM_URL at UPSTREAM_REF and patched with `git am` (use UPSTREAM_REFERENCE=<a local clone> to save the download).
# Nothing is installed: the result is BUILD_DIR/gdb/gdb. Needs the usual build tools (make, gcc, g++, bison, flex, texinfo, libgmp-dev,
# libmpfr-dev); the development headers of ncurses are not needed (a symlink to the terminal library is made when they are missing).
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
UPSTREAM_URL=${UPSTREAM_URL:-git://sourceware.org/git/binutils-gdb.git}
UPSTREAM_REF=${UPSTREAM_REF:-420ecbfdbed0113bb0699e3fb672f55f1089727e}
SRC=${SRC:-$HOME/work/gdb-pdp11}
BUILD=${1:-$HERE/../build/gdb-pdp11}
JOBS=${JOBS:-$(nproc)}

if [ ! -d "$SRC/gdb" ]; then
  echo "== cloning $UPSTREAM_URL at $UPSTREAM_REF into $SRC"
  git clone ${UPSTREAM_REFERENCE:+--reference "$UPSTREAM_REFERENCE"} "$UPSTREAM_URL" "$SRC"
  git -C "$SRC" checkout -q -b pdp11-gdb "$UPSTREAM_REF"
  git -C "$SRC" am "$HERE"/patches/*.patch
fi

mkdir -p "$BUILD"
LDFLAGS_EXTRA=""
if [ ! -e /usr/include/curses.h ] && [ ! -e /usr/include/ncurses.h ]; then
  mkdir -p "$BUILD/termlib"
  ln -sf "$(ls /usr/lib/*/libtinfo.so.6 /usr/lib/libtinfo.so.6 2>/dev/null | head -1)" "$BUILD/termlib/libtinfo.so"
  LDFLAGS_EXTRA="-L$BUILD/termlib"
fi

mkdir -p "$BUILD/obj"
cd "$BUILD/obj"
"$SRC/configure" --target=pdp11-aout --enable-gdb --disable-binutils --disable-gas --disable-ld --disable-gold --disable-gprof \
  --disable-sim --disable-tui --disable-werror --without-python --without-guile --without-babeltrace --without-debuginfod \
  --without-lzma --without-system-readline LDFLAGS="$LDFLAGS_EXTRA" > configure.log 2>&1
make -j"$JOBS" all-gdb > make.log 2>&1
echo "built: $BUILD/obj/gdb/gdb"
