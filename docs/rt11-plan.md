# RT-11 object formats in binutils: feasibility notes

Notes (2026-12-17) on linking GCC code with RT-11 libraries (SYSLIB, DECUS C) and on source level debugging; the RT-11 object formats were read from the manual, the DECUS C part was checked against a local copy, and a fix branch of `yshestakov/pdp11-toolchain/hello-gcc` exists; the format reader and DWARF are not implemented (RT-11 programs in this repository are MACRO-11, [rt11_sd.md](rt11_sd.md)). Two questions:

1. Can binutils read the RT-11 `.OBJ` / `.OLB` formats, so that GCC code can be linked with existing RT-11 libraries (SYSLIB, DECUS C)?
2. What does DWARF debugging (source level GDB) need? (This is the other half of the same toolchain question.)

Source for the format: *RT-11 Volume and File Formats Manual*, AA-PD6PA-TC, Aug 1991, chapter 2 (`/home/yu/work/rt11-docs/`). The DECUS C part was checked against the local copy `/home/yu/work/decus-C` (section 2.1); **SYSLIB conventions and floating point are still from memory and not verified**.

## 1. The RT-11 formats (from the manual)

| Format | Content |
|--------|---------|
| `.OBJ` object module | Series of *formatted binary blocks*: bytes `01 00`, 16-bit length, data, checksum byte (negative sum of the others); null bytes may separate blocks. Block codes: 1 GSD, 2 ENDGSD, 3 TXT, 4 RLD, 5 ISD, 6 ENDMOD, 7 library header, 010 library end. Order: GSD first, ENDMOD last, ENDGSD before ENDMOD, at least one RLD before the first TXT. 16-bit words low byte first |
| GSD entries (4 words each) | Words 1-2 RAD50 name (6 characters), word 3 flag byte + entry type, word 4 value/size. Types: 0 module name, 1 c-sect, 2 internal symbol (ignored by LINK), 3 transfer address (p-sect + offset; the first even one is the start address), 4 global symbol (flags: weak, definition, relocatable), 5 p-sect (flags: save, overlay, read-only, relocatable, global scope, data/instruction), 6 IDENT, 7 v-sect (FORTRAN mapped array) |
| TXT | Load address (offset in the current p-sect) + bytes. The first RLD declares the current p-sect and location |
| RLD (14 entry types) | command byte (type + B bit, ignored by LINK) + displacement byte + arguments. 1 internal, 2 global, 3 internal displaced, 4 global displaced, 5 global additive, 6 global additive displaced, 7 location counter definition, 010 location counter modification, 011 `.LIMIT`, 012 p-sect, 014 p-sect displaced, 015 p-sect additive, 016 p-sect additive displaced, 017 **complex** |
| Complex relocation | Postfix string, 16-bit signed arithmetic: `+ - * / & ! ^ neg ^C`; fetch global (RAD50), fetch relocatable (section no. + offset), fetch constant; ends with store (012) or store displaced (013) |
| ISD | **Not supported by RT-11**, ignored by LINK. The `.OBJ` format carries no debug and no local symbols |
| `.OBJ` library | Header (block code 1, librarian code 7, version, date, directory size), entry point table of 4-word entries (symbol in RAD50 + block number + byte in block), modules concatenated **by byte** (may start at odd addresses), end block |
| `.MLB` macro library | Separate format with a macro name table |
| `.LDA` absolute binary | Data blocks (load address + bytes); the last block (6 bytes) holds the transfer address (odd = halt after load) |
| `.SAV` standard save image | Memory image: block 0 = locations 0-0776, block 1 = 01000..; block 0 holds the start address (040), initial SP (042), JSW (044), USR (046), high limit (050) |
| Extended `.SAV`, `.REL`, `.STB` | I/D-space images, relocatable images (with overlays), symbol table files |

What this means:

- **Small and fully documented**: a reader is practical. The writer is harder (RAD50 names, GSD/RLD ordering).
- Names are RAD50, 6 characters, upper case, `.` and `$` allowed. GCC's `_name` symbols do not map.
- No byte relocation (the B bit is ignored by LINK), no debug information anywhere in `.OBJ`.
- The repo's RT-11 flow today: `macro11` + `link11` + `obj2bin.pl` (`xen/tools/unix/`, `docker/`) produce `.SAV` from MACRO-11 sources; GCC output goes through `pdp11-aout-*`.

## 2. Linking GCC code with RT-11 libraries (SYSLIB, DECUS C)

**Is a read-only BFD backend for `.OBJ` and `.OLB` enough? In principle yes**, `ld` links inputs of any BFD format and writes its own output format
(a.out, then converted to `.SAV` as today). But the backend is not the whole job.

| Item | Work | Risk |
|------|------|------|
| `.OBJ` reader backend | GSD -> sections + symbols, TXT -> section contents, RLD 1-6, 012-016 -> relocations, start address from the transfer address. About 1-2k lines (reader only) | low |
| `.OLB` archive backend | The entry point table is an armap (symbol -> member offset); needs open-next-member, the armap and byte-aligned members | low to medium |
| P-sect mapping | P-sects (concatenate or overlay, read-only, data/instruction, global/local, absolute) -> BFD sections + an `ld` script that follows the RT-11 `LINK` ordering. Overlay p-sects behave like COMMON; `. ABS.` holds the low memory | medium |
| Complex relocation (017) | Postfix expression: does not fit "symbol + addend". Resolve simple cases in the reader, evaluate the rest in a special relocation function | medium |
| Names | A convention for calling RT-11 routines from GCC: `__asm__("FOO")` labels, or a name-mangling option in the reader; RAD50 6-character limit | low |
| Output | `.SAV` header (block 0), layout at 01000; today `obj2bin.pl` does it from a.out | low |
| Calling convention (DECUS C) | **Checked: compatible**, see 2.1 | low |
| Runtime and SYSLIB | Initialisation of the C runtime (`$$MAIN`, I/O channels, EMT requests); SYSLIB's FORTRAN-style call (`JSR PC` with R5 pointing to an argument list) was **not checked** | medium |

Not in scope for a first version: overlays, v-sects (FORTRAN mapped arrays), the extended `.SAV` format, a gas/ld **writer** for `.OBJ`.

### 2.1 DECUS C against GCC (checked in `/home/yu/work/decus-C`, 2026-12-17)

Sources: `5,1/hellow.s` (compiler output), `5,1/cmacs.mac` (`csub`/`cret` macros), `5,4/csv.mac` (the call/return routines), `5,5/*.mac` (library).

| Aspect | DECUS C | GCC (`pdp11-aout-gcc`, `-O0`) | Match |
|--------|---------|-------------------------------|-------|
| Call | args pushed right to left, `jsr pc,_f`, the **caller** pops (`tst (sp)+`) | same (`mov $2,-(sp); mov $1,-(sp); jsr pc,_add; add $4,sp`) | yes |
| Frame | `jsr r5,csv$`: r5 = frame; `[r5]` old r5, `2(r5)` return address, args from `4(r5)` | `mov r5,-(sp); mov sp,r5`; args from `4(r5)` | yes |
| Return value | r0 | r0 | yes |
| Saved registers | `csv$` saves r2, r3, r4 (below the frame: `-2/-4/-6(r5)`), locals from `-8(r5)` | r2-r4 and r5 call-saved, r0/r1 call-used (`CALL_USED_REGISTERS`); saved only when used | yes (GCC may save fewer; it can call DECUS code and be called by it) |
| Return | `jmp cret$` (restores r2-r4, `mov r5,sp`, `mov (sp)+,r5`, `rts pc`) | `mov (sp)+,r5; rts pc` | yes |
| `long` | high word first (`mul$l` takes `Ah,Al`) | high word first (PDP-endian, as the GDB port found) | very likely; not tested |
| Floating point | DEC formats, FPP mode | DEC formats, `setd`/`seti` at `main` | not checked |
| **Symbol names** | The compiler writes `_main`, `_printf`; the library (MACRO sources) defines `fprintf::`, `csv$::` with **no underscore**; the object files hold RAD50 names (6 characters, upper case): `fprintf` becomes `FPRINT` | `_name`, any length, case sensitive | **no** |

Findings:

- **The binary interface is compatible**: a GCC function can be called from DECUS code and the other way round, without wrapper code, as far as the frame,
  arguments, return value and saved registers go. A thin shim is needed only for `main` startup (the DECUS runtime enters through `$$MAIN` and `csv$`).
- **The names are the real problem.** Library entry points are RAD50: upper case, 6 characters, no leading underscore (`fprintf` is `FPRINT`; `printf`
  and `fprintf` could even collide after truncation, which the DECUS authors avoid by naming the sources with 6 characters). GCC code calling `printf` produces
  `_printf`. The reader backend (or `ld` with `--defsym` / a symbol alias file) must map `_printf` to `PRINTF`: lower-case and underscore can be added, the
  truncation cannot be reversed, so a table of aliases (`_fprintf` = `FPRINT`) is needed for names longer than six characters. GCC symbols longer than six characters
  that are only used between GCC objects are not affected (only symbols shared with `.OBJ` files are).
- The DECUS tree has sources and some `.lst`/`.tsk` files but no ready `.OBJ`/`.OLB` libraries; to link against them the libraries must first be built with
  `macro11`/`link11` (the repo's toolchain already assembles MACRO-11).

Revised view: the ABI check **passed**, the feasibility now depends on the effort for names (alias table) and the `.OLB`/`.OBJ` backends, not on the calling convention.

### 2.2 Symbol name mapping (decision for discussion, not implemented)

Rule proposed by the user: GCC name -> RAD50: strip one leading `_` (the a.out prefix), convert the remaining `_` to `$`, fold to upper case, encode in RAD50
(RAD50 alphabet: space, A-Z, `$`, `.`, 0-9). `_printf` -> `PRINTF`, `_csv$` -> `CSV$`, `___main` -> `$$MAIN` (the DECUS runtime entry).

- **Applied in the reader**, because `ld` matches BFD names: the reader presents `PRINTF` as `_printf` (lower case, `_` prefix, `$` shown as `_`; `$$MAIN` as `___main`).
- **Collision with GCC's own `__main`** (untested, from the earlier `-S` output: `main` calls `___main`): it resolves to the DECUS `$$MAIN`, the program entry. Provide an empty `__main`
  in the GCC support code, or avoid the call.
- **Ambiguities**: `Foo` and `foo` fold to the same name; `FOO_` and `FOO$` look the same from the GCC side. The reader should warn on two symbols that fold to one.
- **Truncation is not covered**: RAD50 names have 6 characters (`fprintf` = `FPRINT`), and the truncation cannot be reversed. Generate an alias table from the
  `clib.doc` index of DECUS C and give it to `ld` as `--defsym` lines (`_fprintf=_fprint`). Names used only between GCC objects are not affected.
- A writer for `.OBJ` (not planned) would need the same rule plus a check for names that collide after truncation.

### 2.3 Worked example: `decus-C/5,5/fprint.mac` (41 lines)

```
fprintf::                     global label (8 characters in the source)
    jsr  r5,csv$              frame: r5 = frame, r2-r4 saved; args from 4(r5)
    mov  C$PMTR+0(r5),-(sp)   push fildes    (1st argument, 4(r5))
    mov  #C$PMTR+4,-(sp)      push 8, then add r5,(sp): pointer to the first vararg (010(r5))
    mov  C$PMTR+2(r5),-(sp)   push format    (2nd argument, 6(r5))
    call $$prnt               $$prnt(format, argptr, fildes), shared with printf
    jmp  cret$                restores sp and r2-r4 from r5; r0 is $$prnt's result
```

- No stack cleanup after `call`: `cret$` resets SP from r5, the result in r0 passes through.
- Variadic arguments are read through a pointer over the caller's argument words. This works with GCC callers because both pass all arguments on the
  stack from `4(r5)` (a `char` takes a word, a `long` two words, high word first). A `float` for `%f` is promoted to `double` by GCC; its size and format depend on the
  float options of the port (**not checked**).
- **Names**: `fprintf` is truncated to 6 characters by MACRO-11, so the object has `FPRINT` (also as module name); `$$prnt` = `$$PRNT` (GCC side `___prnt`), `csv$` = `CSV$`,
  `cret$` = `CRET$`, `C$PMTR` = `C$PMTR`. `fprintf` needs an alias (`_fprintf` = `_fprint`, see 2.2). The compiler output uses `~` for `$` (`csv~`, `c~code`) and the DECUS assembler step
  turns `~` into `$` and strips the leading `_`: the same rule as proposed in 2.2.
- **Relocations needed for this file** (no `.globl` for its externals: undefined globals resolved at link time):
  `jsr r5,csv$`, `call $$prnt`, `jmp cret$` = global displaced (RLD 4, PC-relative with the "address + 2" adjustment);
  `C$PMTR+0(r5)` and `C$PMTR+2(r5)` = global (2) or global additive (5). `C$PMTR` and `C$AUTO` are **absolute globals** defined in `csv.mac`
  (`C$PMTR = 4`), so the reader must handle global symbols with absolute values. No complex relocation appears: a first version with RLD types 1-6 and 012-016 is enough here.
- **P-sects**: the code is in `c$code` (compiler output also uses `c$data`, `c$strn`). The `ld` script has to place `C$CODE` with GCC's `.text` and `C$DATA` / strings with `.data`.
- **Headers**: `fildes` is the DECUS `FILE *` (`struct iob`): GCC code must include the DECUS `stdio.h` (K&R style, expect warnings) for the structure layout and the `stdout`/`stderr`
  objects, not a GCC/newlib one.

### Suggested order if it is done

1. **ABI check: done for DECUS C** (2.1). Still open: SYSLIB's call convention, floating point, `long` in a real test, and how the DECUS runtime starts a program (`$$MAIN`).
2. If compatible (or wrappers suffice): reader and archive backend, then the p-sect mapping with an `ld` script, then complex relocations.
3. If not compatible: the backend is still useful for `nm`/`objdump`/`size` on existing libraries and for GDB symbols, but linking needs wrapper stubs.

## 3. DWARF and source level debugging (summary of the earlier analysis)

The PDP-11 GCC (14.2.1 installed; the branch `topic/1801bm1-gcc15.2` in `~/work/gcc`) sets `PREFERRED_DEBUGGING_TYPE NO_DEBUG`, a.out cannot hold DWARF sections,
and this GDB (19.0.50) no longer reads stabs. Source level debugging therefore needs:

| Layer | Work | Size |
|-------|------|------|
| BFD | New `elf32-pdp11` target (`EM_PDP11` = 65 exists in `include/elf/common.h`): PDP-11 relocations, `config.bfd`, `targets.c` | largest piece, about 1k lines |
| gas | `tc-pdp11.c` with ELF output (`.section`, `.loc`, `.file`, `.cfi_*`, `.byte/.word/.long`) | medium |
| ld | An `elf32pdp11` emulation next to `pdp11.sh` | small to medium |
| GCC | `DWARF2_DEBUG`, DWARF register numbers, return column (pc = 7), `INCOMING_RETURN_ADDR_RTX`, a named-section hook for GNU as (the current `pdp11_asm_named_section` asserts `TARGET_DEC_ASM`), and `RTX_FRAME_RELATED_P` on the prologue/epilogue (`pdp11.cc` and `pdp11.md` have none) | medium |
| GDB | DWARF register mapping, `dwarf2_append_unwinders`, ELF reading | small |

Open points: 2-byte DWARF addresses (`address_size` 2) need testing in GDB; `long` still prints with swapped words (DWARF cannot describe it); a.out must stay an
option for the RT-11 flow (ELF only for debug builds, `objcopy -O binary`). First checkpoint: `bt`/`finish` from CFI alone, then lines and variables.

## 4. How the two relate

Both want a better object format layer in binutils, but they are **separate**: the ELF/DWARF work serves debugging of GCC code; the `.OBJ`/`.OLB` backend serves
reuse of existing RT-11 binaries. Neither needs the other; the ELF target is the larger one, the `.OBJ` reader the cheaper one but gated by the ABI check.

## 5. Building RT-11 applications with the GNU toolchain only

Goal: write and build RT-11 programs with `pdp11-aout-gcc`/`as`/`ld`/`objcopy` only (no `macro11`/`link11`). Question raised: is porting DECUS C to GCC feasible?

### 5.1 What DECUS C consists of (survey of `/home/yu/work/decus-C`)

| Directory | Content | Needed? |
|-----------|---------|---------|
| `5,3` | the compiler and the assembler (`cc000..`, `as0..`; 32k lines of MACRO-11) | no, GCC replaces them |
| `5,4` | runtime support: `csv$`/`cret$`, long arithmetic, `alloc` (90 files, about 7k lines of MACRO-11) | partly (libgcc has the long arithmetic) |
| `5,5` | the I/O library: stdio, files, `printf` (92 files, about 16k lines of MACRO-11) | yes, this is the library |
| `5,2` | the math library in C (51 `.c` files) | reusable as it is |
| `5,7` | the RSX/VMS side (`qio`) | no |

The library is almost all assembler (about 23k lines in 182 files), conditional on the target (`5,5/rt11.mac` sets `RSX = 0`, `C$$EIS`, ...): many `.if`/`.iif`/`.iff`,
37 macros, RT-11 monitor macros (`.mcall`, `.csispc`, `.gtim`, ...). The installed toolchain has no C library (`#include <stdio.h>` fails).
The DECUS docs carry a DECUS permission notice ("general permission to copy or modify, but not for profit ..."): **read the exact text before reusing any DECUS code**.

### 5.2 Three routes

| Route | What | Effort | Result |
|-------|------|--------|--------|
| A. keep the MACRO-11 sources | build the library once with `macro11`, bring `.OBJ`/`.OLB` into the GNU link (BFD reader, or a script converting `.OBJ` to a.out `.o`); names as in 2.2 | medium, no library code rewritten | full DECUS compatibility incl. headers; not GNU-only (`macro11` builds the library once) |
| B. translate the sources to gas syntax | a MACRO-11 to gas translator for the directive subset used (1-2k lines); gas lacks `.iif`/`.ift`/`.iff` and the `.mcall` system macros | large: 23k lines to translate and debug | GNU-only build of the same library |
| C. a new small libc in C | a minimal libc plus an RT-11 syscall layer (EMT wrappers: `.PRINT`, `.EXIT`, `.LOOKUP`/`.ENTER`/`.READW`/`.WRITW`, `.CSISPC`, `.GTIM`, ...); math from `5,2`, `printf` algorithm from DECUS if the licence allows | smallest to a first result, grows with need | GNU-only, modern C, not source compatible with old DECUS programs |

Recommendation: **C**, adding only the DECUS pieces that are needed. B is the most work for the least gain. A only if existing DECUS programs must keep building.
Common work for every route: `crt0`, a linker script and a `.SAV` writer, own EMT request macros written from the manuals (not DEC's `SYSMAC.SML`; the Programmer's Reference Manual is `/home/yu/work/rt11-docs/AA-H378C-TC_RT-11_Programmers_Reference_Manual_Jul84.pdf`, an OCR copy is `/home/yu/work/ocr/mineru-ocr/out/`), the `__main` stub.

### 5.3 Existing work: `yshestakov/pdp11-toolchain/hello-gcc` (analysed 2026-12-17, commit 59f44f1, Apache-2.0)

The first step of route C already exists in the user's repository (cloned into the scratch area; `hello-gas` is the same in assembler).

| File | Role |
|------|------|
| `Makefile` | `pdp11-aout-gcc -O1 -mbm2 -c`; `pdp11-aout-as`; `pdp11-aout-ld -T pdp11-aout.ld` -> a.out; `bin2load` -> `.LDA`; `lda2sav` -> `.SAV`; `objcopy` -> ihex/srec/bin; `rt11dsk` puts the `.SAV` on a disk image; SIMH boots RT-11 (`run-sav.ini`, 11/45 or 11/05) |
| `pdp11-aout.ld` | a.out-pdp11 output at 01000, `.text`, `.rodata` and `.data` in one output section, `STARTUP(crt0rt.o)`, entry `start` |
| `crt0rt.s` / `crt0lda.s` | `start`: `mov $01000,sp`, `.PRINT` debug text (`mov $msg,r0; emt 0351`), `jsr pc,_main`, `.EXIT` (`emt 0350`); defines the empty `___main` (the hook discussed in 2.2); `crt0lda.s` also builds `argc`/`argv`/`env` |
| `hello.c`, `hello.h` | `main` using `.TTYOUT` (`emt 0341`, `bcs .-2`) and `.PRINT` (`emt 0351`) through inline asm |
| `puts.s`, `putconch.s` | `_puts` via `.PRINT`; `_putconch` writes the console CSR/BUF registers directly (bare metal) |
| `lda2sav.c` | reads the `.LDA` blocks (checks the checksums), builds the `.SAV`: block 0 header, bitmap at 0360, start 01000, high limit |
| `savbmap.c`, `pdp11-sav.ld` | an alternative: `objcopy -O binary` image with a `.savhdr` section at 0 and the bitmap written by `savbmap` (unfinished: `savhdr.o` and its rule are missing) |

**Checked here** (scratch copy): `hello.c`, `puts.s`, `crt0rt.s` compile, assemble and link with the local toolchain (`-O1 -mbm2`, `hello.out` 232 bytes of text, `-Map` works).
Not run: `bin2load` is not installed here, and the SIMH run was not repeated.
The EMT numbers are right (`.PRINT` 0351, `.TTYOUT` 0341, `.EXIT` 0350, confirmed in the Programmer's Reference Manual AA-H378C-TC, `/home/yu/work/rt11-docs/`). The `.SAV` fields (start 040, SP 042, JSW 044, high limit 050, bitmap 0360-0377, bit 7 of byte 0360 = locations 0-0777) agree with Table 2-10 of the manual.

Findings:

1. **`lda2sav.c` swaps two header words**: it stores the constant 01000 as the start address (word 040) and takes the **transfer address of the LDA** (`hdr.adl/adh` of the last block) as the initial **SP** (word 042). It works only because the program is linked at 01000 with `start` first. The start address (040) should be the transfer address, and the SP (042) the stack top (01000 by default).
   The high limit is `512 + bytes`, which assumes one contiguous block from 01000; the bitmap uses the same size (the bit order is right).
2. **Inline asm without a register binding**: `asm("emt 0341" : : "r"(c))` does not put `c` in r0, which the EMT requires, and declares no clobbers (r0, the carry flag). At `-O1` the compiler happens to load `movb 2(sp),r0` (seen in the disassembly), so it works by luck and can break with other flags or inlining. Bind explicitly: `register int r0 asm("r0") = c;` with the output/clobber lists (the `pdp11` constraints have no single-register letter, see `constraints.md`). `rt11_print` is declared `int` and returns nothing.
3. ~~`puts` uses `.PRINT`, which does not append a newline~~ **(wrong, corrected)**: per the Programmer's Reference Manual (`.PRINT`, section 2.63) an ASCIZ string **is** followed by CR/LF, only a 0200 terminator suppresses it. `puts.s` is right; the problem is the message in `hello.c`, which carries its own `\r\n` (double newline).
4. **No `argc`/`argv`** in `crt0rt.s` (the active startup file); `crt0lda.s` passes a fixed one. A real RT-11 program gets its command line from the monitor (`.GTLIN`/`.CSISPC`), as the DECUS startup does.
5. **No `.bss` section** in the active linker script (commented out); initialised and uninitialised data are all in the text output section. Fine for the example, but a real program needs `.bss` outside the file image and a high limit that includes it.
6. **External tools**: `bin2load` (jguillaumes/retroutils) is not part of GNU. `objcopy -O binary` plus a header builder (what `pdp11-sav.ld` and `savbmap.c` start to do) would remove it: the header fields are constants except the bitmap and the high limit, which depend on the size (a tiny tool, or `BYTE()` expressions in the `ld` script).
7. **SP at 01000** is the usual RT-11 default (the stack grows down into the vector/header area), but no overflow check, and the `.SAV` JSW word (044) is left 0.

### 5.3.1 Fix branch (done, local, 2026-12-17)

Branch `fix/hello-gcc-sav` of the clone `~/work/rt11/pdp11-toolchain`, checked out as the **git worktree `~/work/rt11/pdp11-toolchain-fix`** (the user's `master` checkout was not touched; nothing is pushed). Five commits:

| Commit | Content | Checked |
|--------|---------|---------|
| `lda2sav`: start/SP swap, high limit | word 040 = transfer address, 042 = `-s` (01000), 050 and the bitmap from the loaded extent or `-H`; file padded to blocks | entry at 01010: old tool wrote start 01000 / SP 01010, new one 01010 / 01000; normal case identical header |
| `rt11.h` | EMT wrappers with R0 bound (`register ... asm("r0")`, `"+r"`), clobbers `cc`, `memory`; replaces the duplicated asm in `hello.c`/`hello.h`; no `bcs .-2`; no double CR/LF | every EMT is preceded by a load of R0 at -O0, -O1, -O2, -Os |
| `.SAV` from the a.out, `.data`/`.bss` | `lda2sav` reads the linked a.out (`-b` base); the linker script has `.text`, `.data`, `.bss`; `make hello.sav` needs only GNU tools | byte-identical to the `.LDA` route; also found: `ld` with `OUTPUT_FORMAT("binary")` gives wrong absolute relocations (7 operands off by 01000), so a direct binary output is not possible |
| `bare/` | bare-metal hello (console CSR, `-mbm2`) and `mktape.py` (two link passes, bootstrap tape for `vm2_boot`) | **on the QA7 board with the vm2: 10 of 10 loads print `Hello, GCC world!` and `55`** (tape 189 bytes, code 152 bytes at 037514) |
| README | the above | |

Not verified: the RT-11 `.SAV` under SIMH with these changes (automating SIMH from a script did not work in this environment; the manual `make run` flow is untested), and the GCC side: this GCC places uninitialised statics in `.data`, so `.bss` is never used (a candidate change for the GCC port).

### 5.4 Revised first steps

1. ~~Fix the `.SAV` writer~~ done in the fix branch (5.3.1), GNU-only.
2. ~~Replace the inline asm by `rt11.h`~~ done in the fix branch.
3. Startup that gets the command line from the monitor, `.bss` handling, `puts` with a newline.
4. Then the libc in C (route C): files first (`.LOOKUP`/`.ENTER`/`.READW`/`.WRITW`/`.CLOSE`), then `printf`, `malloc`; test each under SIMH RT-11 (the repo's `docker/` has SIMH and RT-11 images).
5. Decide about DECUS reuse (routes A/B) only after the licence text has been read.

## 6. Questions for the decision

- Is reuse of existing RT-11 libraries (SYSLIB, DECUS C) a goal (the binary interface of DECUS C is compatible, the names need a mapping), or is a new libc (5.2, route C) enough, or is MACRO-11 + `macro11`/`link11` enough where RT-11 services are needed?
- Is source level debugging worth the ELF/DWARF effort, or is machine level debugging (what works today, [gdb-port.md](gdb-port.md)) enough?
- Which binutils base: the user's clone (2.43.1) or upstream master (the GDB work is on master)?
- Where do the patches live (the same local-only policy as the GDB port)?

## 7. Summary

| Question | State |
|----------|-------|
| `.OBJ` / `.OLB` formats in binutils, linking with SYSLIB and DECUS C | feasible, not implemented; the binary interface of DECUS C is compatible, the names need a mapping (2.2) |
| DWARF and source level debugging | summarised in section 3; machine level debugging works ([gdb-port.md](gdb-port.md)) |
| GNU-only RT-11 applications | route C (a new libc in C, adding DECUS pieces as needed) recommended; the `hello-gcc` fix branch has the `.SAV` writer and `rt11.h` (5.3.1) |
| Open | the four questions of section 6 |
