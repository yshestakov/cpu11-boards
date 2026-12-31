# GDB for the PDP-11 (C1 of [gdb-plan.md](gdb-plan.md))

A GDB that debugs the PDP-11 CPU replicas through the debug module `wb_dbg` ([wb-dbg.md](wb-dbg.md)) and the RSP server `tools/cpu11_gdb.py`.
Stock GDB has no PDP-11 (gdb-plan.md, section 2); this is the missing port, as four patches on upstream `binutils-gdb`.

**Status (2026-12-17): works, local only.** Nothing is pushed anywhere; the sources are a branch `pdp11-gdb` in the worktree `~/work/gdb-pdp11` (made with
`git worktree` from the clone `~/work/binutils-gdb`, which was not changed), the same as files in `gdb-port/patches/`.

## What it does

```text
 gdb  --RSP/TCP-->  cpu11_gdb.py  --frames over mux channel 4-->  wb_dbg (FPGA)  --injected instructions / own bus master-->  PDP-11 CPU + RAM
 (pdp11-aout)       (the translator)
```

| Works | How |
|-------|-----|
| connect, architecture `pdp11` chosen from the target description | `qXfer:features:read` (`org.gnu.gdb.pdp11.core`, 9 registers) |
| `info registers`, `set $r0 = ...`, `set $pc = ...` | `g`, `G` |
| memory: `x`, `print`, `set *(short*)addr = v`, `load` (download an a.out) | `m`, `M` |
| disassembly: `x/10i $pc`, `disassemble add` | libopcodes (`pdp11-dis.c`) |
| `stepi`, `continue`, Ctrl-C | `s`, `c`, 0x03 |
| breakpoints on addresses and function names: `break *01006`, `break add` (after the prologue) | GDB writes a `BPT` (000003) into RAM: `Z0` is answered empty |
| hardware watchpoints: `watch *(short*)02000` with old and new value | comparators of the module, `Z2`..`Z4` (free run: debug interrupt) |
| function names and variables of an a.out file: `info functions`, `info symbol`, `x/i add+4` | `gdb/aoutread.c` |
| backtrace `bt`, `up`, `finish`, `info frame` in code compiled by GCC (frame `mov r5,-(sp); mov sp,r5`) | `pdp11_frame_unwind` |

**What does not work (and why).**
- **Source level debugging** (lines, local variables, types, `list`, `next`, `step`): the PDP-11 GCC (14.2.1 here) emits no debug information at all
  ("target system does not support debug output"; stabs removed, DWARF refused) and the a.out format has no place for it. GDB sees functions and
  global names only. To get more, GCC must emit DWARF into a container that can hold it: a separate project.
- **32-bit integers** (`long`) print with their two words in the wrong order: the PDP-11 stores the high word first, GDB cannot describe that.
- **Inferior function calls** (`call f(1)`, `print f(2)`) are not implemented; a value returned by `finish` is shown only for a 16 bit result in r0.
- The unwinder follows r5 and the return address; **the callee-saved registers r2-r4 are not tracked** (a caller's r2-r4 show the current ones).
  A function without a frame (a leaf compiled with `-O2`) is assumed to have its return address on top of the stack: wrong if it has pushed more.
- **`main` and the FPU:** by default GCC starts `main` with `setd`/`seti` (floating point mode), which trap on a CPU without an FPU. Compile with the option
  for the CPU: `-mbm2` for the vm2 removes them (2 occurrences in `gdb-port/example/main.c` before, 0 after); `-mbm1`, `-m40` and `-m10` also give 0 in the generated code (not run on those CPUs).
  Verified in the RTL simulation of the vm2 with `wb_dbg`: `load`, `break add` (stops at `add+8`), `bt` (`add`, `main`), `finish`, no trap.
  Also on the QA7 board with the vm2 bitstream (2026-12-17, by hand): the same session, plus `watch *(short*)&counter` (old/new `0 -> 1`, `1 -> 3`, stop at 0x1028, one instruction after the store).
- **`__main`:** `main` calls GCC's constructor hook `__main` (`jsr pc,___main`); without a definition the link fails. `gdb-port/example/main.c` defines an empty one.

## Build

```sh
gdb-port/build.sh [BUILD_DIR]     # BUILD_DIR/obj/gdb/gdb; about 3 minutes on 16 cores (the first build takes longer)
```

It configures `--target=pdp11-aout --enable-gdb` with everything else off (no TUI, Python, guile, simulator) and builds out of the source tree.
Needs the usual build tools; the ncurses *headers* are not needed (the script links `libtinfo.so.6` through a private symlink). The sources come from `SRC`
(default `~/work/gdb-pdp11`) or, if that does not exist, from a clone of `UPSTREAM_URL` at `UPSTREAM_REF` (the commit the patches were made on) with the
patches applied by `git am`; `UPSTREAM_REFERENCE=<local clone>` avoids the download. The four patches were checked to apply to that commit and to
give a tree identical to the branch.

| Patch | Content |
|-------|---------|
| 0001 | `configure.ac`, `configure`: gdb was disabled for `pdp11-*-*` |
| 0002 | `gdb/pdp11-tdep.c` (registers, data model, `BPT` breakpoint, prologue analyser, unwinder, return value), `configure.tgt`, `Makefile.in` |
| 0003 | `gdb/aoutread.c`: a reader of a.out files (GDB no longer has one) |
| 0004 | a clean-up of 0003 (`bfd_set_section_vma` sets the load address as well) |
| 0005 | `info registers` in octal (see below) |

## A session on a board

```sh
# the bridge with the debug channel, and the server, as in docs/wb-dbg.md
.venv/bin/python tools/cpu11_mux.py run /dev/ttyUSB0 --channels 5 --link-dir /tmp/cpu11 &
.venv/bin/python tools/cpu11_gdb.py --dev /tmp/cpu11/ch4 --listen 127.0.0.1:3367 &

pdp11-aout-gcc -O0 -c gdb-port/example/p.c -o p.o
pdp11-aout-ld -Ttext 0x1000 -e _start -o p.out p.o          # 0x1000: away from the vectors (0 to 0377 octal) and from the code of the demo image (01000 to 01144 octal)
build/gdb-pdp11/obj/gdb/gdb p.out
(gdb) set remotetimeout 60                                    # only needed for a slow target or a simulation
(gdb) target remote 127.0.0.1:3367                            # stops the CPU (the debug interrupt)
(gdb) load                                                    # downloads the program to its link address
(gdb) set $sp = 02000                                         # octal in the C syntax of GDB: a leading 0
(gdb) set $pc = 0x1024                                        # the address of start
(gdb) break add
(gdb) continue
Breakpoint 1, 0x00001008 in add ()
(gdb) bt
#0  0x00001008 in add ()
#1  0x00001042 in start ()
(gdb) finish
(gdb) watch *(short*)&counter
(gdb) continue
```

Notes: GDB writes numbers in C syntax (`0x...` hex, a leading `0` octal; `0o...` is not valid), `set radix 8` makes it print octal. The link addresses and the
stack must not overlap what the board keeps in RAM (the demo image keeps its interrupt vectors in 0 to 0377 octal and its code and handlers in 01000 to 01144 octal): **a stack at 0x100
or a program on the line clock handler wrecks the board until the FPGA is reprogrammed** (this cost an afternoon, see below).

## Octal

GDB prints every **address** in hex whatever `set radix` says (`pc`, `sp`, the address column of `x/i`, `disassemble`, backtraces, breakpoint messages):
this is common to all targets (`paddress()`, 429 call sites), `set radix` changes integer values only. What the port does:

- `info registers` is the port's own (patch 0005): six octal digits, r0-r5 with the signed value, pc with `<symbol+offset>`, ps with the priority and the flags
  (`ps  000045  pri 1  --Z-C`; T N Z V C). Also for `up` frames and `info registers pc r0`.
- `gdb-port/pdp11.gdbinit` (`gdb -x gdb-port/pdp11.gdbinit prog.out`): `set radix 8`, `set remotetimeout 10`, and the commands `regs`, `psw`,
  `stack [N]`, `words ADDR [N]`, `bytes ADDR [N]` that dump in octal (the address label of `x` stays hex; type addresses as `01000` or `0x200`).
- Also available: `print/o $pc`, `x/4oh 01000`, `output/o`, `printf "%06o", $pc`.

Making addresses octal everywhere would mean changing `paddress()` for all architectures; it was not done.

## The a.out reader

GDB has had no reader for a.out since the stabs reader went. `aoutread.c` makes minimal symbols from the symbol table (the C underscore stripped, the
assembler's local labels and the linker's object file markers dropped). The format has one more trap: the PDP-11 header has **no field for the link address of
the text**, so BFD gives the sections addresses from zero while the symbols and the entry point are absolute. When the linker has defined `etext`,
the text address is `etext` less the size of the text, and the sections are moved there (VMA and LMA), as GDB does for a relocatable file; a file linked at 0
is left alone, and `add-symbol-file` with an address is respected.

## Tests

| Test | What |
|------|------|
| `tools/test_gdb_pdp11.py` (14 tests; `GDB_PDP11=path` selects the GDB, otherwise `build/gdb-pdp11/obj/gdb/gdb` first, skipped without the GDB / `GDB_PDP11`; the object file tests need `pdp11-aout-gcc`) | gdb against the server on the Python model: registers, disassembly, `stepi`, a software breakpoint (the word GDB writes is `000003`), a hardware watchpoint, memory; the data model sizes; the symbols and the section addresses of a linked file; `break` after the prologue; `load`; **the unwinder in four phases of a call** (entry, after the push of r5, in the body, at `rts pc`) with the stack set by hand, also the caller's SP |
| mutation check of `pdp11-tdep.c` / `aoutread.c` (8 mutants: the `BPT` bytes, three unwinder offsets, no prologue skip, `int` size, the text address, the markers) | all caught (two needed new assertions, one survivor was dead code that was removed) |
| real GDB against the RTL (vm2 simulation, `wb_dbg` on the vm2 core) | the session above: breakpoint, `bt`, `finish`, `continue` |
| real GDB on the QA7 with each CPU's bitstream: load, `break add`, `continue`, `bt`, `finish`, `continue`, `bt` | vm2 5 of 5, vm3, f11, lsi, am4, t11 3 of 3 each, vm1 6 of 6; plus the session with a watchpoint on the vm1 |

## Decisions and what went wrong on the way

- **Local only** (your decision): no fork was created and nothing was pushed; the work is a branch in a git worktree of your clone. Upstream submission
  (patches to gdb-patches@sourceware.org) would need a look at the contribution rules (copyright assignment or a sign-off).
- **Base**: upstream `master` (GDB 19.0.50 development), not the release your Ubuntu has (15.1): the port uses APIs of the current tree (`INIT_GDB_FILE`,
  `frame_unwind_legacy`, `unrelocated_addr`); backporting to a release branch was not tried.
- **Test setup damage, found by investigation**: the first sessions on the vm1 "failed intermittently" (a stop at the odd address `0x5d`). It was not the port,
  the stub or the module: a `set $sp = 0400` (octal 0400 is 0x100) let the program's pushes overwrite the demo image's interrupt vectors in RAM, which
  stayed damaged across GDB sessions until the FPGA was reprogrammed; in addition the program was first linked over the demo's line clock handler. With
  reprogrammed boards and sane addresses the same GDB session passes on all seven CPUs, and the vm1 RTL simulation agrees. (On the way I first guessed a
  vm1 problem, then a line clock race; neither was right.)
- GDB's default remote timeout is 2 s; attaching to a simulated CPU takes minutes (`set remotetimeout`).

## Summary

| Question | Answer |
|----------|--------|
| What | a GDB for the PDP-11: four patches on upstream `binutils-gdb` (branch `pdp11-gdb`, local only), built by `gdb-port/build.sh` |
| What works | `target remote` to the RSP server, registers in octal, disassembly, `stepi`, breakpoints, watchpoints, `load`, `bt`, `finish` with a program compiled by `pdp11-aout-gcc` (the a.out reader) |
| What does not | source level debugging (the PDP-11 GCC has no debug output, [rt11-plan.md](rt11-plan.md)) |
