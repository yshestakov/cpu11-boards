# GDB remote stub for the PDP-11 SoCs: plan for review

Status: **plan only, nothing is implemented.** This document is for review; the decisions it needs are collected in
[section 12](#12-decisions-needed-from-you). It was prepared with the advisor model; the facts in section 2 were measured on
this machine, the rest is design.

## 1. Goal and scope

A GDB Remote Serial Protocol (RSP) server for the CPU models that run in `wb_soc` (vm1, vm2, vm3, lsi, am4, f11, t11),
reachable over TCP (`target remote :3333`), with the subset the task names:

| Packet | Meaning | Reply |
|--------|---------|-------|
| `g` / `G` | read / write all registers: R0..R5, SP, PC, PSW | hex, 9 x 16 bit, little endian (section 7) |
| `m addr,len` / `M addr,len:data` | read / write memory | hex / `OK` / `E01` |
| `c [addr]` | continue | stop reply when the program stops |
| `s [addr]` | step one instruction | stop reply |
| `?` | why did the target stop | `S05` (**not in the task's list, but GDB will not attach without it**) |
| everything else | optional | empty packet `$#00` |

Not supported in the first version: breakpoints through `Z0` (GDB inserts its own `BPT` with `M`, see 5.4), `vCont`,
`qXfer`, threads, Ctrl-C while the program runs, register-by-register `p`/`P` (empty reply, GDB falls back to `g`/`G`).

## 2. What was measured first: GDB has no PDP-11

This changes the shape of the project, so it comes before the design.

| Check | Result |
|-------|--------|
| `gdb-multiarch --version` on this machine | GNU gdb 15.1 (Ubuntu 24.04) |
| `set architecture pdp11` | `Undefined item: "pdp11"`; the list has i8086, m68k, riscv, sh, sparc, ... and no PDP-11 |
| `pdp11-aout-gdb` | not installed; the docker image has `gcc-14-pdp11-cross`, `binutils-pdp11-cross` and SIMH, **no GDB** |
| the APT repository of the docker image (`https://1801bm1.com/ubuntu`, noble, `Packages` index) | five packages: `binutils-pdp11-cross` 2.45, `gcc-14-pdp11-cross`, `gcc-pdp11-cross`, `rt11fs`, `simh`; the binutils package contains the `pdp11-aout-*` tools (as, ld, objdump, ...) and **no GDB** |
| upstream GDB, `gdb/configure.tgt` of the current master (857 lines, fetched from sourceware) | **no mention of pdp11**: GDB has no PDP-11 target |
| a fake RSP server that serves `target.xml` with `r0..r5, sp, pc, ps` (16 bit), tried with no architecture, with `i8086` and its own feature name, and with `i8086` and the i386 core feature | all three: `warning: Architecture rejected target-supplied description` and `Truncated register 4 in remote 'g' packet` |

So the server can be written and tested, but **no GDB that is available here can use it for a PDP-11 program**. The client
needs one of:

| Client option | What it is | Effort | Gives |
|---------------|-----------|--------|-------|
| **C1. A PDP-11 port of GDB** | new `gdb/pdp11-tdep.c` and an entry in `configure.tgt` (registers, `BPT` as the breakpoint, a prologue unwinder for `gcc-pdp11`); BFD and opcodes already know `pdp11-aout` (binutils builds it) | large, a separate sub-project (my estimate, not measured) | `pdp11-aout-gdb prog.out`, source level debugging, backtrace, disassembly |
| **C2. A small own client** | a Python command line (`regs`, `x`, `step`, `cont`, `break`) on the same server library | small | a debugger for assembly level work, no GDB |
| **C3. Another RSP client with PDP-11 support** | not checked; I do not know of one that works | unknown | unknown |
| **C4. Test through a GDB personality** | the server can answer in the x86 register layout of `i8086` in a test mode, to exercise the framing against a real GDB | small, test only | proves ack/checksum/`qSupported` handling against a real client |

**Recommendation:** build the server and a scripted test client now (the task as written), keep C1 as an explicit later
project and C2 as the interim tool, and use C4 only for framing tests. The `g` layout is defined in this plan so a future GDB
port has a fixed specification.

## 3. Approaches for reaching registers and memory

The registers live inside each core, and the seven cores expose them in seven different ways. Three approaches:

| | A. Monitor resident in the PDP-11 (recommended) | B. Hardware debug unit in `wb_soc` | C. Debug ports in every core |
|--|--|--|--|
| Idea | a small stub in PDP-11 code, entered through the trap vector 14 (`BPT` and the trace trap), talks over a spare serial channel | a bus master and an instruction injector that halts the CPU and forces instructions into it | the core exports its register file |
| Registers | stub saves R0..R7, PSW with ordinary instructions | injected `MOV` instructions, CPU specific halt behaviour | direct, but 7 invasive edits of cores that are exact replicas |
| Same on all 7 CPUs | **yes**: the instruction set, the trap model | no: halt mode and ODT differ (vm1/vm3 HALT mode needs an external ROM, lsi/am4 have microcoded ODT) | no |
| Memory | CPU executes the accesses (the CPU's own view, virtual addresses) | bus master: physical, fast, needs arbitration | n/a |
| Cost | stub (about 0.5 KB), one UART slave, one mux channel | arbiter, injector, per CPU glue | per CPU RTL changes |
| Costs you | the stub uses a few bytes of target RAM and the target stack when a trap is taken; cannot stop a program that masks interrupts | complex, hard to verify | breaks the "minimal core edits" rule, 7 times |

The vm1 and vm2 RTL both implement the T-bit and the `BPT` trap through vector 14 (`vm1_qbus.v`: `T-bit/BPT trap`, `vm2_qbus.v`:
`tbit | psw[4]`); the same is expected of the others and **has to be verified per CPU in simulation** (section 8).

**Open reading of "using the wb_soc adapter":** if it was meant as "the debug logic lives in `cpu_adapt_*`", that is approach B or
C; this plan reads it as "the server talks to the SoC, whatever CPU is inside" (approach A). See decision 1.

## 4. Components

```mermaid
flowchart LR
    subgraph HOST["host"]
        GDB["GDB or the own client<br/>(section 2)"]
        SRV["cpu11_gdb.py<br/>RSP server, TCP :3333"]
        BR["cpu11_mux.py bridge<br/>PTY /tmp/cpu11/ch4"]
        GDB <-- "RSP over TCP" --> SRV
        SRV <-- "stub protocol<br/>(binary, checksummed)" --> BR
    end
    subgraph FPGA["FPGA: wb_soc"]
        MUX["wb_uart_mux<br/>channel 4 (new)"]
        DBGU["debug UART<br/>wb_uart_vc #2<br/>at 17776500 (new slave)"]
        CPU["CPU adapter + core"]
        RAM["wb_mem RAM<br/>stub in the top of RAM"]
        BR <-- "921600 / 460800 baud link" --> MUX
        MUX <--> DBGU
        DBGU <-- "Wishbone" --> CPU
        CPU <--> RAM
    end
    STUB["stub (PDP-11 code)<br/>entered by BPT / trace trap,<br/>polls the debug UART"]
    RAM --- STUB
```

What is new in the repository:

| Item | Where | Notes |
|------|-------|-------|
| RSP framing, server, stub client | `tools/rsp.py`, `tools/cpu11_gdb.py` | framing is pure and unit tested |
| model of the stub | `tools/test_cpu11_gdb.py` | like `FakePanel`: a Python object that behaves like the stub |
| the stub | `tools/stub/` (assembly, built with `pdp11-aout-as` from the docker image) | linked per CPU and RAM size, merged into the RAM image |
| debug UART slave | `lib/soc/rtl/wb_soc.v` (`DEBUG = 1`) | a second `wb_uart_vc` at 17776500 (DL11 #2), polled, no interrupt in version 1 |
| mux channel 4 | `wb_soc` `N_CH` 5, `qa7_top` | channel 2 stays the echo of the link tests, 3 the panel |
| bridge default | `cpu11_mux.py --channels` 5 | **lesson already learned**: a bridge that does not know a channel puts its bytes into the previous one |

17776500 is free: the map in `docs/architecture.md` has nothing there, and an access to an unmapped address is a bus timeout
(vm2: trap to 4; t11: acknowledged with zero because of `ACK_UNMAPPED`).

## 5. The stub

### 5.1 Life of the stub

```mermaid
stateDiagram-v2
    [*] --> Idle: reset, start vector points into the stub
    Idle --> Idle: poll debug UART, run one command
    Idle --> Running: continue or step (RTT / RTI)
    Running --> Entered: BPT (vector 14) or trace trap (T bit)
    Running --> Entered: bus error in the stub's own access (vector 4)
    Entered --> Idle: save R0-R7 and PSW, send the stop report
```

### 5.2 Entry and what is saved

- **Entry**: vector 14 holds the stub's address and PSW 340 (priority 7: the stub is never interrupted while it polls).
  The hardware pushes PC and PSW on the program's stack; the stub switches to its **private stack**, saves R0..R5, the user SP,
  PC and PSW in its save area, and re-plants vectors 4 and 14 (a `load` through `M` can overwrite low memory).
- **PC after a breakpoint**: `BPT` is a one word instruction, the pushed PC is the address after it. GDB expects the PC of the
  breakpoint, so the stub (or the server) subtracts 2 for a `BPT` stop and not for a trace stop. How GDB adjusts is to be
  confirmed from the GDB port (C1) or defined by the own client.
- **Vector 4 is owned by the stub while it is active**: a `m`/`M` to a nonexistent address takes a bus timeout, the stub catches it
  and answers `E02` instead of crashing. **Exception, t11**: it has no bus timeout and the SoC acknowledges unmapped
  addresses with zero, so bad addresses read as zero and cannot be reported.

### 5.3 Commands over the debug UART

A small binary protocol, so the stub stays small and the host does the hex and the RSP checksums:

| Cmd | Payload | Reply |
|-----|---------|-------|
| `R` read registers | - | 9 words |
| `W` write registers | 9 words | `OK` |
| `r` read memory | addr, count (even addr and count: words, otherwise bytes) | the data or `E` |
| `w` write memory | addr, count, data | `OK` or `E` |
| `C` continue | - | (none until the next stop) then the stop report |
| `S` step | - | (none) then the stop report |
| `?` | - | the last stop reason |

Frame: `STX len cmd payload checksum`, the host checks the checksum and the length; a corrupted frame gets a NAK and is resent.

### 5.4 Breakpoints, single step, memory

- **Breakpoints**: GDB (or the own client) writes `BPT` = `000003` into the program with `M` and removes it with `M`. This works
  because vector 14 leads to the stub. `Z0` is not needed in version 1.
- **Step**: set the T bit in the saved PSW and return. **the architecture defines the difference**: `RTI` permits the trace trap immediately after itself (so a step
  with `RTI` would trap again before the program ran), `RTT` inhibits it until one instruction has run. The stub therefore uses
  `RTT` (000006). Where each CPU decodes it is in section 8; **how each one really behaves is still to be tested**. While stepping, an
  interrupt can take the CPU into its service routine (the vectors' PSW clears T); that is documented, not avoided.
- **Memory**: word access for an even address and an even length, byte access otherwise. **Reads of I/O page registers have
  side effects** (reading `RBUF` clears DONE); the server warns for 17760000 and up and does it only on request.
- **The stub's own memory** (the top 0.5 KB of RAM) is refused by `M` unless the client says so.

## 6. Sequences

### 6.1 Attach and look around

```mermaid
sequenceDiagram
    participant G as GDB / client
    participant S as cpu11_gdb.py
    participant T as stub on the PDP-11
    G->>S: connect (TCP)
    G->>S: $qSupported#..
    S-->>G: $#00 (empty: nothing optional)
    G->>S: $?#..
    S->>T: ?
    T-->>S: stopped at the stub entry
    S-->>G: $S05#..
    G->>S: $g#..
    S->>T: R
    T-->>S: 9 words
    S-->>G: R0..R5, SP, PC, PSW as 36 hex digits
    G->>S: $m100,20#..
    S->>T: r 0100 0020
    T-->>S: 32 bytes
    S-->>G: hex
```

### 6.2 Breakpoint, continue, step

```mermaid
sequenceDiagram
    participant G as GDB / client
    participant S as cpu11_gdb.py
    participant T as stub
    participant P as program
    G->>S: $M1000,2:0300#.. (BPT)
    S->>T: w 1000 2 BPT
    T-->>S: OK
    S-->>G: $OK#..
    G->>S: $c#..
    S->>T: C
    T->>P: RTT (user PSW, T = 0)
    P->>T: BPT at 1000, vector 14
    T-->>S: stop report, registers saved
    S-->>G: $S05#..
    G->>S: $s#..
    S->>T: S
    T->>P: RTT (user PSW, T = 1)
    P->>T: trace trap after one instruction
    T-->>S: stop report
    S-->>G: $S05#..
```

## 7. The register layout (`g` / `G`)

GDB has no PDP-11 layout to follow (section 2), so this is the specification, in the natural order:

| Index | Register | Note |
|-------|----------|------|
| 0..5 | R0..R5 | |
| 6 | SP (R6) | the user SP, not the stub's |
| 7 | PC (R7) | |
| 8 | PSW | |

Each is 16 bit, **low byte first**, 4 hex digits: a `g` reply is 36 characters. `G` takes the same 36 characters. No floating
point registers. The server can also serve a `target.xml` (`qXfer:features:read`) with these names for a client that wants it
(optional, section 12 decision 5).

## 8. The per-CPU table

| CPU | Start (from `AGENTS.md`) | RAM | T bit and `BPT` (in the sources) | `RTT` (in the sources) | Special |
|-----|--------------------------|-----|----------------------------------|------------------------|---------|
| vm1 | executes the instruction at 0 | 16 KB | RTL: vector 14 for `T-bit/BPT trap` (`vm1_qbus.v`) | RTL: `RTT opcode` in the PLM decode (`vm1_qbus.v`) | CPU registers at 17777700 (`CPU_REGS`); HALT mode needs an external ROM, not used |
| vm2 | PC and PSW from words 0 and 1 | 16 KB | RTL: `tbit \| psw[4]` (`vm2_qbus.v`) | RTL: `dc_rtt`, trace request `dc_rtt & (tbit \| psw[4])` | the most tested CPU here: first target |
| vm3 | vectors 24/26 | 32 KB | RTL: `tbit` in `vm3_qbus.v` | RTL: `dc_rtt` and `dc_rtx` | 11/34 + 22 bit MMU, off by default; HALT mode not used |
| lsi | vectors 24/26 | 16 KB | microcode: T bit mapped to the trace trap (`microm.mic`) | microcode: `000006 rtt - handled by rtx`, `distinguish rtt/rti` | microcoded ODT at the console, not used |
| am4 | vectors 24/26 | 16 KB | RTL: `tbit` in `am4.v` | `RTT` in `am4_plm.v` | microcoded ODT, not used |
| f11 | vectors 24/26 | 32 KB | RTL: T bit in `dc_302.v`, `dc_303.v` | not found by grep (microcode ROM `f11/rom`) | MMU and FPP in the core |
| t11 | executes the instruction at 0, BSEL = 5 | 16 KB | the DEC style test `t504.mac` checks that the T bit causes a trace trap to 14 | the same test checks `RTT` ("rtt pops T-bit") | **no bus timeout** (section 5.2), `IREQ`/`IVEC` at 17777700, timer vector 100 |

All seven CPUs have the T bit logic in their sources, and six decode `RTT`. That is **evidence that the instructions exist, not
that they behave the way the stub needs**: a short simulation test per CPU that runs `BPT`, a trace trap and `RTT` and checks the
saved PC and PSW remains stage 4's exit criterion. **If a CPU turns out not to do one of them, this plan changes for that CPU,
not for the others.**

## 9. Memory map of the stub

| | 16 KB RAM | 32 KB RAM |
|--|--|--|
| program | 0 .. 0o36777 | 0 .. 0o76777 |
| stub code, save area, private stack | 0o37000 .. 0o37777 (about 0.5 KB) | 0o77000 .. 0o77777 |
| vectors 4, 14 | planted by the stub on every entry | same |

The existing bootstrap loader image uses the top of RAM too (0o37744 / 0o77744): the debug image replaces it, they are not
used together.

## 10. Test plan and stages

```mermaid
flowchart LR
    S1["Stage 1<br/>host library:<br/>framing, server,<br/>model of the stub,<br/>unit tests"]
    S2["Stage 2<br/>the stub on the vm2<br/>in simulation"]
    S3["Stage 3<br/>debug UART + channel 4,<br/>QA7 build, board"]
    S4["Stage 4<br/>vm1, vm3, lsi, am4, f11, t11<br/>per CPU simulation"]
    S5["Stage 5 (separate)<br/>GDB port or own client"]
    S1 --> S2 --> S3 --> S4
    S1 -.-> S5
```

| Stage | Content | Done when |
|-------|---------|-----------|
| 1 | `rsp.py` (frames, `+`/`-`, checksum, run-length encoding of replies not needed), `cpu11_gdb.py` against a Python model of the stub, a scripted test client, optional C4 test against `gdb-multiarch` | unit tests pass, mutation check of the framing and of every packet handler |
| 2 | the stub in assembly, a testbench with a host model of the debug channel on `wb_soc` with vm2 (like `wb_soc_mux_tb`), tests: `?`, `g`, `G`, `m`, `M`, `s` over 3 instructions, `BPT` + `c`, a bus error | all checks pass on vm2 |
| 3 | `DEBUG` in `wb_soc`, channel 4 in `qa7_top`, target `vm2_dbg`, bridge default 5, board test (load a program with `M`, break, step, continue) | works on the QA7 with the vm2 |
| 4 | the per CPU checks of section 8, one simulation per CPU, then a board run where a bitstream exists | every CPU passes the `BPT` / trace trap / `RTT` test |
| 5 | decision of section 2 (C1 or C2) | separate plan |

Tests that do not need hardware: framing and every handler (unit), the server against the model (like `FakePanel`), the
stub in simulation. Tests that need the board: stage 3 and the QA7 bitstreams of stage 4; I would ask before programming.

## 11. Risks

| Risk | Effect | Mitigation |
|------|--------|------------|
| no PDP-11 in GDB (section 2) | the server has no GDB client yet | C2 interim, C1 as a project, the layout is fixed here |
| a CPU that behaves differently with `RTT` or the T bit (the f11 `RTT` is not confirmed in the sources) | step is wrong or loops on that CPU | per CPU test in stage 4, a different return sequence for it |
| the T-11 has no bus timeout | `m` at a bad address returns zero | documented, the server can warn for addresses above the RAM size |
| the stub needs the program's stack for the trap | a program with a bad SP cannot be debugged | documented; the double trap shows as a stop with the stub's own message |
| no Ctrl-C | a running program can only be stopped by a breakpoint, a reset, or the panel | version 2: debug UART receive interrupt (vector 300) and a priority below the program's |
| debug and bootstrap loader share the top of RAM | cannot use both images at once | separate images, documented |
| side effects of reading the I/O page | `m` on a register changes the device | warn, explicit request |

## 12. Decisions needed from you

1. **Stub in the PDP-11 (approach A, recommended) or hardware in the SoC (B, C)?** And does "using the wb_soc adapter" mean
   "inside `cpu_adapt_*`" (B, C) or "on top of `wb_soc`" (A)?
2. **Client:** is C1 (a PDP-11 port of GDB) wanted, now or later; is C2 (own command line client) acceptable as the interim?
3. **Transport:** a new mux channel 4 and a second UART at 17776500 (recommended), or another place?
4. **Ctrl-C:** version 1 without it (recommended) or with the debug UART interrupt now?
5. **`target.xml` over `qXfer`:** offer it (a few lines, useful for a tdesc aware client) or keep strictly to the listed packets?
6. **The stub's place:** the top 0.5 KB of RAM (recommended) or a hardware ROM window in the I/O page (no target RAM used,
   but a new SoC block and a different image per CPU)?
7. **Order of the CPUs:** vm2 first (recommended), then the rest as section 10.
