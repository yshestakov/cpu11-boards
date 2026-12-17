# RT-11 object formats in binutils: feasibility notes

Status: **notes for a decision, nothing implemented** (2026-12-17). Written to reconsider feasibility and priority. Two related questions:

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

## 5. Questions for the decision

- Is reuse of existing RT-11 libraries (SYSLIB, DECUS C) a goal (the binary interface of DECUS C is compatible, the names need a mapping), or is MACRO-11 + `macro11`/`link11` enough where RT-11 services are needed?
- Is source level debugging worth the ELF/DWARF effort, or is machine level debugging (what works today, [gdb-port.md](gdb-port.md)) enough?
- Which binutils base: the user's clone (2.43.1) or upstream master (the GDB work is on master)?
- Where do the patches live (the same local-only policy as the GDB port)?
