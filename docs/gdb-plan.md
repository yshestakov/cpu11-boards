# GDB remote debugging of the PDP-11 SoCs: plan for review (revision 2)

Status: **plan only, nothing is implemented.** Revision 2 follows the review comment on revision 1: the debug logic is a
**module in the FPGA fabric attached to the CPU adapters**, with an RSP translator on the host in front of it, and it should
make hardware breakpoints on memory accesses possible. Revision 1 (a monitor resident in the target's RAM) is kept as an
alternative in [section 3](#3-approaches). The decisions this plan needs are in [section 11](#11-decisions-needed-from-you).
Prepared with the advisor model; the facts in sections 2 and 7 were measured on this machine and in the sources.

## 1. Goal and scope

A GDB Remote Serial Protocol (RSP) server for the CPU models that run in `wb_soc` (vm1, vm2, vm3, lsi, am4, f11, t11),
reachable over TCP (`target remote :3333`):

| Packet | Meaning | Reply |
|--------|---------|-------|
| `g` / `G` | read / write all registers: R0..R5, SP, PC, PSW | hex, 9 x 16 bit, little endian (section 5.3) |
| `m addr,len` / `M addr,len:data` | read / write memory | hex / `OK` / `E01` |
| `c [addr]` | continue | stop reply when the program stops |
| `s [addr]` | step one instruction | stop reply |
| `?` | why did the target stop | `S05` (**not in the task's list, but GDB will not attach without it**) |
| `Z1`/`z1`, `Z2`..`Z4`/`z2`..`z4` | hardware breakpoint, write / read / access watchpoint | `OK`; **`E01` when no comparator is free** (an empty reply would mean "packet not supported" and GDB would stop using it for the session); empty only when the module has no comparators |
| `Z0`/`z0` | software breakpoint | empty: GDB then writes `BPT` (000003) with `M` itself, which the module also supports |
| everything else | optional | empty packet `$#00` |

Ctrl-C (a `0x03` byte on the connection) stops a running program: with a hardware module this is natural (section 4.5).

## 2. What was measured first: GDB has no PDP-11

This is independent of where the debug logic lives, so it stays prominent.

| Check | Result |
|-------|--------|
| `gdb-multiarch --version` on this machine | GNU gdb 15.1 (Ubuntu 24.04) |
| `set architecture pdp11` | `Undefined item: "pdp11"`; the list has i8086, m68k, riscv, sh, sparc, ... and no PDP-11 |
| a fake RSP server that serves `target.xml` with `r0..r5, sp, pc, ps` (16 bit), tried with no architecture, with `i8086` and its own feature name, and with `i8086` and the i386 core feature | all three: `warning: Architecture rejected target-supplied description` and `Truncated register 4 in remote 'g' packet` |
| the APT repository of the docker image (`https://1801bm1.com/ubuntu`, noble, `Packages` index) | five packages: `binutils-pdp11-cross` 2.45, `gcc-14-pdp11-cross`, `gcc-pdp11-cross`, `rt11fs`, `simh`; the binutils package has the `pdp11-aout-*` tools (as, ld, objdump, ...) and **no GDB** |
| upstream GDB, `gdb/configure.tgt` of the current master (857 lines, fetched from sourceware) | **no mention of pdp11**: GDB has no PDP-11 target |

So the server can be written and tested, but **no GDB available here can use it for a PDP-11 program**. The client needs one of:

| Client option | What it is | Effort | Gives |
|---------------|-----------|--------|-------|
| **C1. A PDP-11 port of GDB** | new `gdb/pdp11-tdep.c` and an entry in `configure.tgt` (registers, `BPT` as the breakpoint, a prologue unwinder for `gcc-pdp11`); BFD and opcodes already know `pdp11-aout` (binutils builds it) | large, a separate sub-project (my estimate, not measured) | `pdp11-aout-gdb prog.out`, source level debugging, backtrace, disassembly |
| **C2. A small own client** | a Python command line (`regs`, `x`, `step`, `cont`, `break`, `watch`) on the same translator library | small | an assembly level debugger, no GDB |
| **C3. Another RSP client with PDP-11 support** | not checked; I do not know of one | unknown | unknown |
| **C4. Test through a GDB personality** | the server answers in the x86 register layout of `i8086` in a test mode, to exercise the framing against a real GDB | small, test only | proves ack/checksum/`qSupported` handling against a real client |

**Recommendation:** build the translator and a scripted test client (the task as written), keep C1 as an explicit later project
and C2 as the interim tool, and use C4 only for framing tests.

## 3. Approaches

| | A. Monitor resident in the PDP-11 RAM (revision 1) | **B. Debug module in the fabric (chosen by the review)** | C. Debug ports in every core |
|--|--|--|--|
| Idea | a stub in PDP-11 code entered through vector 14 | a module between the adapter and the interconnect: it serves the CPU's own bus cycles (vector, instructions) and owns the bus when the CPU is parked | the core exports its register file |
| Registers | the stub saves them with ordinary instructions | the module makes the CPU execute injected `MOV` instructions (like the program buffer of a RISC-V debug module) | direct, 7 invasive edits of exact replicas |
| Same on all 7 CPUs | yes (instruction set) | yes (instruction set and bus), no core edits | no |
| Target RAM used | about 0.5 KB, the vectors, the stack | **only the trap frame**: two words below the program's SP, as with any trap; vectors and instructions are served by the module | none |
| Breakpoints on accesses | only `BPT` written into RAM | **comparators on the bus**: hardware breakpoints, watchpoints, in ROM too | with C: yes |
| Stops a running program (Ctrl-C) | no | yes (section 4.5) | yes |
| Cost | stub + UART + channel | **new RTL block**, a UART channel, simulation per CPU | 7 core changes |

Revision 1's stub stays a fallback if the module proves impossible on some CPU.

## 4. The debug module (`wb_dbg`)

### 4.1 Where it sits

```mermaid
flowchart LR
    CORE["CPU core<br/>(vm1 .. t11)"]
    AD["cpu_adapt_*<br/>wishbone master + interrupt wiring"]
    DBG["wb_dbg (new)<br/>master-path debug module"]
    IC["wb_intercon"]
    RAM["wb_mem RAM"]
    IO["UART, VIC, GPIO, ..."]
    VIC["wb_vic<br/>(third request: debug)"]
    CH["wb_uart_mux<br/>channel 4 (new)"]
    HOST["cpu11_gdb.py<br/>RSP translator"]
    CORE <--> AD
    AD -- "CPU master port + dbg port (per CPU parameters)" --> DBG
    DBG -- "master port to the bus" --> IC
    IC --> RAM
    IC --> IO
    DBG -. "debug interrupt request" .-> VIC
    VIC -. "vector, request" .-> AD
    DBG <-- "debug transport (register bus)" --> CH
    CH <-- "921600 / 460800 baud link" --> HOST
```

**Extending `cpu_adapt_*`, as the review asks:** there is **one generic engine**, `lib/wb_dbg`, and **each `cpu_adapt_*` gets a small
debug port** (`dbg_*`) that carries what differs between the CPUs: the order of the trap's bus cycles, the prefetch depth, whether
`RTT` exists, the wiring of the CPU's `halt` input for a later fallback, and the window address. `wb_soc` instantiates the engine on the master
path after the adapter and connects the port. Nothing in a core is edited. See decision 2.

### 4.2 Blocks

| Block | Job |
|-------|-----|
| bus snooper and overlay | watches every CPU bus cycle; while debugging is armed it **overlays** reads of vector 14/16 (the `BPT` / trace trap vector) with its own entry address and PSW, and it serves fetches and reads in its window (17774000 .. 17774777, free in the I/O page, see section 6) |
| injection engine | a small ROM and capture registers in the window: the instructions that read and write R0..R5, SP, and the parked loop `BR .` |
| trap frame capture | it **snoops** the CPU's writes and keeps a history of the last two (address and data); the writes **pass through to RAM**, so it works whether the CPU pushes before or after it reads the vector. On the read of vector 14/16 it takes the frame (PSW, PC) from the history. The two pops of the later `RTT` are served from capture registers (the pop addresses equal the recorded write addresses), which is where the T bit is set for a step. This also avoids a hazard of absorbing the writes: a program's own read of location 14 would silently drop its next two writes |
| master port | when the CPU is parked inside the window the module drives the interconnect master port itself: **memory read and write are physical, at bus speed, no arbiter** (the CPU's own cycles go to the window and never reach the bus). **It has its own access timeout** (a parameter, about 1000 clocks) and answers the host with an error: `wb_intercon` does not acknowledge unmapped addresses (except on the t11), the CPU's own bus timeout does not apply to a module that is the master, and without a timeout an `m` or `M` to a hole would hang the module forever |
| comparators | N address comparators (parameter), each: address, range, read/write/access, data value (optional); used for hardware breakpoints and watchpoints (section 4.4) |
| control FSM and registers | halt, resume, step, run; status; a simple register interface for the host (section 5.1) |

### 4.3 How the CPU is stopped, and how its registers are read

```mermaid
sequenceDiagram
    participant H as host (cpu11_gdb.py)
    participant D as wb_dbg
    participant C as CPU
    participant R as RAM
    Note over C,R: the program runs; a trace trap, a BPT or a debug interrupt enters the module
    C->>D: reads vector 14 and 16 (overlay: entry in the window, PSW 340)
    C->>R: writes PSW, PC onto the stack (the module snoops and keeps them; either order)
    D-->>C: fetch from the window: BR . (parked)
    H->>D: command: read R0 (register interface)
    D-->>C: injected MOV R0, @#capture
    C->>D: write to the capture register
    D-->>H: R0
    H->>D: command: write R3 = value
    D-->>C: injected MOV #value, R3
    Note over H,D: PC and PSW come from the captured frame, SP is corrected by 4 (the trap's push)
    H->>D: command: resume
    D-->>C: injected RTT
    C->>D: pops PC, PSW (served from the capture registers)
    C->>R: the program runs again (the frame stays below SP, as after any trap)
```

**How an injected instruction is fetched, with prefetch.** The seven wrappers have no fetch indicator (section 7), and vm1, vm2 and vm3
read ahead, so replacing the word at one fixed address (`BR .`) can be lost to a prefetch that already happened. Therefore every injected
instruction gets **its own window address, followed by a branch back to the parked loop**: a prefetched word that is never executed does no
harm. **Completion is detected by something only an executed instruction does**: the write to the capture register (for a register read),
or the fetch of the branch-back (for a register write). This is on the verify-per-CPU list (section 7).

**Which stop is it.** A `BPT` and the trace trap both enter through vector 14. After an entry the module decides: if it did not set T
for a step and the word at PC - 2 is `000003` (read through the master port), the stop is a **breakpoint stop at PC - 2** (the module
reports PC - 2, so GDB sees the breakpoint address as it expects); otherwise it is a step or trace stop at PC.

Why this works on all seven CPUs without editing a core: a trap, `MOV`, `RTT` and the T bit are architecture, and the module only
**serves bus cycles**. It does not stall the bus to park the CPU (a stalled cycle ends in the core's own bus timeout and a trap to
4), it parks it in a loop inside its own window.

What the module needs from each CPU, and what is still **unverified** (section 7): that the trap reads the vector and writes two
words in an order the state machine can follow (the two orders occur on different PDP-11 models), that `RTT` and the trace trap
behave as the manuals say, that the CPU does not prefetch across the entry in a way that confuses the capture.

### 4.4 Single step, run, hardware breakpoints and watchpoints

- **Step** = resume with the T bit set in the PSW the module returns to the `RTT` pop. The trace trap then enters the module again
  after exactly one instruction. `RTT` inhibits the trace trap after itself, `RTI` does not (architecture), so the module injects `RTT`.
- **Execution breakpoint without a fetch indicator.** The seven wrappers have **no instruction-fetch output** (section 7): on the
  bus an opcode read and a data read look the same. So an execution breakpoint is a **hardware step-and-compare loop**: the program
  runs with T = 1, every trace trap enters the module, the module compares the captured PC with the breakpoint comparators, and
  if nothing matches it resumes **by itself** (an injected `RTT`, no host involved). It is exact (no `BPT` in RAM, works in ROM,
  no skid) and needs no core change. Its cost: the program runs several times slower than free-running, and the program's
  interrupt service routines are **not** stepped (their PSW has T = 0), so a breakpoint inside one is not hit.
- **Free run** with no hardware breakpoint set: the module is idle, the program runs at full speed, and it stops only by `BPT`
  (software breakpoints through `M`), a watchpoint, or Ctrl-C.
- **Watchpoints** (`Z2` write, `Z3` read, `Z4` access): a comparator on the data address of the CPU's bus cycles (`we` tells read from
  write). A hit arms a stop through the debug interrupt, which is priority 7 (the same as `UART_PRIO`): the stop happens **at the next instruction
  boundary where the PSW priority is below 7**, so code at priority 7 (for example the console service routines) defers it, and the
  reported PC is the instruction after the accessing one or later. In step-and-compare mode it is exact. Opcode fetches also look like reads, so
  do not put a read watchpoint on code.
- **Optional later**: a `BPT` substitution on a chosen fetch (zero cost, full speed) needs the fetch indicator, which means one
  internal signal brought out of a core (the `pin_vlat` kind of edit), per CPU; the vm2 and vm3 HALT mode (section 7) is another
  native mechanism. Both are optimisations, the plan does not depend on them.

### 4.5 Ctrl-C

The module raises a **debug interrupt** (a third request of `wb_vic`, priority 7, its own vector whose two words the module
overlays like vector 14). It is taken at the next instruction boundary where the PSW priority is below 7, which is the usual
case for a program but not for the console service routines. A program that runs at priority 7 cannot be interrupted: documented, with the CPU specific HALT inputs (section 7) as a later
fallback.

## 5. The host side

### 5.1 Debug transport

A byte stream on **mux channel 4** (channel 2 stays the echo of the link tests, 3 the panel), a small binary protocol of the same
self-addressed kind as the panel: **register read/write** (32 bit data, 8 bit address) and a **block read/write** for memory so a
`load` of 16 KB takes about a second at the link speed. The bridge default grows to 5 channels (the lesson of the panel: a bridge
that does not know a channel puts its bytes into the previous one).

### 5.2 RSP translator (`cpu11_gdb.py`)

| RSP | Debug module operations |
|-----|-------------------------|
| `?` | status register: stopped, reason (BPT, trace, watchpoint, breakpoint, halt request) -> `S05` |
| `g` | for R0..R5 and SP: injected read; PC, PSW from the captured frame; 36 hex digits |
| `G` | the reverse; PC and PSW into the frame the `RTT` will pop |
| `m` / `M` | block read / write through the master port (physical); the host chunks big requests |
| `s` | resume with T set, wait for the stop |
| `c` | arm the comparators, resume (T = 1 when a breakpoint is set, T = 0 otherwise), wait |
| `Z1`..`Z4` / `z..` | program or free a comparator: `OK`; `E01` when all are used (never an empty reply for a supported packet) |
| Ctrl-C | halt request (debug interrupt) |

Framing (`$...#cs`, `+`/`-`, retransmission) is pure code, unit tested without hardware.

### 5.3 The register layout (`g` / `G`)

GDB has no PDP-11 layout to follow (section 2), so this is the specification, in the natural order:

| Index | Register | Note |
|-------|----------|------|
| 0..5 | R0..R5 | |
| 6 | SP (R6) | the program's SP, not the SP that the trap changed |
| 7 | PC (R7) | |
| 8 | PSW | with the T bit hidden when the module set it for a step |

Each is 16 bit, **low byte first**, 4 hex digits: a `g` reply is 36 characters. No floating point registers. The translator may
also serve a `target.xml` (`qXfer:features:read`) with these names for a tdesc aware client (decision 7).

## 6. Memory map

| Address (octal) | What |
|-----------------|------|
| 17774000 .. 17774777 | the module's window (a parameter): injected instructions with their branch-backs, the parked loop, the capture registers (served by `wb_dbg`, not by a slave) |
| vectors 14, 16 and the debug interrupt vector | overlaid by the module while debugging is armed; **a program that uses `BPT` or the T bit itself cannot run under the debugger** |

The module is a parameter of `wb_soc` (`DEBUG = 1`), off by default; the address of the window and the vectors are parameters.
**Why not 17773000:** 173000 (16 bit) is a **start address** of three of the CPUs (t11 boot select 110, f11 option E8, vm3 `bsel` in
`vm3_qbus.v`), a CPU booting in that mode would run into the window. Nothing in the cores uses 17774000 (searched: lsi, am4, vm1, vm2,
vm3, f11, t11).

## 7. The per-CPU facts

Measured in the sources of this repository (cpu11 at `d5bdd09`):

| CPU | Fetch indicator on the wrapper | Prefetch | Internal bus timeout | What the `halt` input does | T bit / `RTT` in the sources |
|-----|--------------------------------|----------|----------------------|----------------------------|------------------------------|
| vm1 | none (ports: `wbm_*`, `wbi_*`, `vm_sel`, CPU registers) | opcode prefetch in the microcode (`tplm1`) | yes (trap to 4) | HALT mode with an external ROM (readme) | RTL: T-bit/`BPT` trap through 14; `RTT` decoded |
| vm2 | none (ports: `wbm_*`, `wbi_*`, `wbi_una_o`) | PC2 prefetch (`VM2_CORE_FIX_PREFETCH`) | yes (trap to 4) | **HALT mode: address bit 16 of `wbm_adr_o` marks halt mode accesses** | RTL: `tbit`, `dc_rtt`, trace request `dc_rtt & (tbit \| psw[4])` |
| vm3 | none (extra outputs `vm_umap`, `vm_hltm`) | a prefetch pipeline (`pf_*` in `vm3_qbus.v`) | yes | **HALT mode: address bit 22 marks halt mode accesses, `vm_hltm` output** | RTL: `tbit`, `dc_rtt`, `dc_rtx` |
| lsi | none | microcoded fetch (unconfirmed) | yes | request into the microcode (`m_inrrq[3] = aclo_rq \| vm_halt`): console ODT | microcode: T bit mapped to the trace trap, `000006 rtt` handled by `rtx` |
| am4 | none | microcoded (unconfirmed) | yes | `irq[4] <= vm_halt`: microcoded ODT | RTL: `tbit` in `am4.v`, `RTT` in `am4_plm.v` |
| f11 | none (extra `wbi_una_o`, `vm_umap`) | unconfirmed | yes | `HALT` invokes ODT or exception 10 (the E7 option) | RTL: T bit in `dc_302.v`/`dc_303.v`; `RTT`: not found in the RTL (microcode ROM) |
| t11 | none (its `SEL` pins are not exported) | unconfirmed | **none**: the SoC acknowledges unmapped addresses with zero | `HLT` pin: supervisor exception | the DEC style test `t504.mac` checks the T bit and `RTT` |

**What is still to be verified in simulation, per CPU** (these are the exit criteria of stage 4): the order of the vector read and
the two stack writes of a trap and of the two reads of `RTT`; that `RTT` leaves a pending trace trap for after the next instruction;
the vm3 and f11 with the MMU on (the CPU's virtual view differs from the physical memory access of the master port); the prefetch
effect on the captured PC and **on the injected instructions** (each one at its own window address, completion by an executed write or
the branch-back fetch); that a write to the capture register and a fetch in the window behave as ordinary bus cycles on every CPU.

## 8. Risks

| Risk | Effect | Mitigation |
|------|--------|------------|
| no PDP-11 in GDB (section 2) | the translator has no GDB client yet | C2 interim, C1 as a project, the register layout is fixed here |
| the order of the trap's bus cycles differs between the models | the capture misreads PC and PSW on that CPU | the capture state machine accepts both orders, tested per CPU |
| a CPU that behaves differently with `RTT` or the T bit | step is wrong or loops on it | per CPU test; a different resume sequence for it |
| step-and-compare slows the program and does not step interrupt service routines | breakpoints in ISRs are missed, timing changes | documented; the fetch-tag option (4.4) as the later fix |
| a program at priority 7 cannot be interrupted | Ctrl-C does nothing | documented; HALT inputs as fallback |
| the module overlays vector 14/16 | a program using `BPT` or the T bit itself cannot run under the debugger | armed only while debugging; documented |
| t11 has no bus timeout | `m` at a bad address reads zero | documented, a warning above the RAM size |
| memory access is physical | on vm3/f11 with the MMU on it differs from the program's view | documented; the MMU is off in the SoCs |
| an access of the master port to an unmapped address | without an answer the module hangs (the CPU's bus timeout does not apply) | the module's own access timeout, an error to the host (section 4.2) |
| a new bus participant in `wb_soc` | timing, area (small), verification effort | parameter `DEBUG`, off by default; simulation per CPU |

## 9. Test plan and stages

```mermaid
flowchart LR
    S1["Stage 1<br/>host: RSP framing,<br/>translator, model of the<br/>debug module, unit tests"]
    S2["Stage 2<br/>wb_dbg RTL on the vm2:<br/>entry, registers, memory,<br/>step, resume (simulation)"]
    S3["Stage 3<br/>breakpoints, watchpoints,<br/>Ctrl-C (simulation),<br/>then the QA7 board"]
    S4["Stage 4<br/>per CPU simulation:<br/>vm1, vm3, lsi, am4, f11, t11"]
    S5["Stage 5 (separate)<br/>GDB port or own client"]
    S1 --> S2 --> S3 --> S4
    S1 -.-> S5
```

| Stage | Content | Done when |
|-------|---------|-----------|
| 1 | `rsp.py` (framing), `cpu11_gdb.py` against a Python model of the module (like `FakePanel`), a scripted test client, the optional C4 test against `gdb-multiarch` | unit tests pass, mutation check of the framing and of every packet handler (including `E01` for a full comparator set) |
| 2 | `wb_dbg` (window, overlay, capture, injection, master port), a testbench with a host model of the transport on `wb_soc` + vm2: `?`, `g`, `G`, `m`, `M`, `s` over 3 instructions, resume | all checks pass on the vm2; the only RAM the debugging changes is the trap frame below the program's SP; a read of an unmapped address returns an error, not a hang |
| 3 | comparators and step-and-compare, watchpoints, the debug interrupt, then `DEBUG` in the QA7 target `vm2_dbg`, channel 4, the bridge default 5, the board | breakpoints, watchpoints and Ctrl-C work on the board with the vm2 |
| 4 | the per CPU checks of section 7, one simulation per CPU, then a board run where a bitstream exists | every CPU passes the trap / `RTT` / step / memory test |
| 5 | decision of section 2 (C1 or C2) | separate plan |

I would ask before programming a board. Tests that need no hardware: framing, every handler, the model, the simulations.

## 10. What changes in the repository

| Item | Where |
|------|-------|
| debug module | `lib/wb_dbg/` (new core, RTL, testbench) |
| instance and the third interrupt request | `lib/soc/rtl/wb_soc.v` (`DEBUG`), `wb_vic` N = 3 |
| the per-CPU debug port | `lib/cpu_adapt/rtl/cpu_adapt_*.v` (a `dbg_*` port: trap order, prefetch, `RTT`, halt wiring) |
| channel 4 | `wb_soc` `N_CH` 5, `qa7_top` (`QA7_DEBUG`), the `de0` top; the bridge default |
| translator, framing, tests | `tools/rsp.py`, `tools/cpu11_gdb.py`, `tools/test_cpu11_gdb.py` |
| docs | this file, `docs/uart-mux.md` (channel 4), `docs/host-tools.md` |

## 11. Decisions needed from you

1. **Resolved by your review:** the debug logic is a hardware module (approach B), not a RAM stub. Confirm the reading: a module on
   the CPU's master path, with an RSP translator on the host.
2. **Where the logic lives.** You wrote "extending `cpu_adapt_*` with a debug module". This plan does that in the following form: one generic
   engine (`lib/wb_dbg`, instantiated once in `wb_soc` on the master path) **and a small `dbg_*` port in every `cpu_adapt_*`** that carries the
   per CPU parameters (section 4.1). The alternative is an engine with no adapter change, the parameters set in `wb_soc` (less to touch,
   but the CPU knowledge then sits in `wb_soc`). I recommend the adapter port, which is what you asked for. Confirm?
3. **Execution breakpoints:** hardware step-and-compare (exact, no core edit, program runs slower, ISRs not stepped) as the first
   version (recommended)? Or do you want the fetch-tag edit of the cores right away for full speed breakpoints?
4. **The native HALT mode of the vm2 and vm3:** ignore it in version 1 (recommended, it is CPU specific) or use it as the entry on those two?
5. **Number of comparators** (parameter): 4 as the default?
6. **Client:** is C1 (a PDP-11 port of GDB) wanted, now or later; is C2 (own command line client) acceptable as the interim?
7. **`target.xml` over `qXfer`:** offer it, or keep strictly to the listed packets?
8. **Order of the CPUs:** vm2 first (recommended), then the rest as section 9.
