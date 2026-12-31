# GDB remote debugging of the PDP-11 SoCs: plan (revision 2), implemented

Status: **implemented (2026-12-17; this note revised 2026-12-20)**: the debug module works on all seven CPUs in simulation and on the QA7 ([wb-dbg.md](wb-dbg.md)), and according to the board documents on the DE0 and the Tang Nano 20K as well ([board-de0.md](board-de0.md), [board-nano20k.md](board-nano20k.md)), the host side is [gdb-host.md](gdb-host.md), and the PDP-11 port of GDB (C1) is [gdb-port.md](gdb-port.md); this document is the plan they were built from (some details changed, they are recorded there). Revision 2 follows the review comment on revision 1: the debug logic is a
**module in the FPGA fabric attached to the CPU adapters**, with an RSP translator on the host in front of it, and it should
make hardware breakpoints on memory accesses possible. Revision 1 (a monitor resident in the target's RAM) is kept as an
alternative in [section 3](#3-approaches). The decisions this plan needs are in [section 11](#11-decisions).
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
    AD -- "CPU master port" --> DBG
    DBG -- "master port to the bus" --> IC
    IC --> RAM
    IC --> IO
    DBG -. "debug interrupt request" .-> VIC
    VIC -. "vector, request" .-> AD
    DBG <-- "debug transport (register bus)" --> CH
    CH <-- "921600 / 460800 baud link" --> HOST
```

**Decision (review of this PR):** one `wb_dbg` instance in `wb_soc`, on the master path after the adapter; **the adapters are not changed**.
The few facts that differ between the CPUs (section 7) are parameters of the module, set by `wb_soc` from the `WB_SOC_CPU` choice.
Nothing in a core is edited.

### 4.2 Blocks

| Block | Job |
|-------|-----|
| bus snooper and overlay | watches every CPU bus cycle; while debugging is armed it **overlays** reads of vector 14/16 (the `BPT` / trace trap vector) with its own entry address and PSW, and it serves fetches and reads in its window (17774000 .. 17774777, free in the I/O page, see section 6) |
| injection engine | a small ROM and capture registers in the window: the instructions that read and write R0..R5, SP, and the parked loop `BR .` |
| trap frame capture | it **snoops** the CPU's writes and keeps a history of the last two (address and data); the writes **pass through to RAM**. Which two writes are the frame depends on the CPU: with `TRAP_PUSH_FIRST` = 1 (the CPU pushes PSW and PC, then reads the vector) the frame is the last two writes **before** the read of vector 14/16, with 0 (it reads the vector first) the **next two writes after** it. The parameter is set per CPU by `wb_soc` and **verified in simulation on every CPU** (section 7). The two pops of the later `RTT` are served **by sequence, not by address**: after the injected `RTT` has been fetched, the first data read outside the window is PC and the second is PSW (the host may have moved SP with `G`, and prefetches go to window addresses so they do not confuse this); this is where the T bit is set for a step. This also avoids a hazard of absorbing the writes: a program's own read of location 14 would silently drop its next two writes |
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
    Note over C,R: the program runs until a trace trap, a BPT or a debug interrupt enters the module
    C->>D: reads vector 14 and 16 (overlay: entry in the window, PSW 340)
    C->>R: writes PSW, PC onto the stack (the module snoops and keeps them, the vector reads come before or after, depending on the CPU)
    D-->>C: fetch from the window: BR . (parked)
    H->>D: command: read R0 (register interface)
    D-->>C: injected instruction: move R0 to the capture register
    C->>D: write to the capture register
    D-->>H: R0
    H->>D: command: write R3 = value
    D-->>C: injected instruction: load the value into R3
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

**What had to be verified per CPU** (the exit criteria of stage 4; **done for all seven CPUs, in simulation and on the QA7**, the results are in [wb-dbg.md](wb-dbg.md), "The seven CPUs side by side"; **not done: the MMU on** for the vm3 and f11): the order of the vector read and
the two stack writes of a trap (sets `TRAP_PUSH_FIRST`) and of the two reads of `RTT`; that `RTT` leaves a pending trace trap for after the next instruction;
the vm3 and f11 with the MMU on (the CPU's virtual view differs from the physical memory access of the master port); the prefetch
effect on the captured PC and **on the injected instructions** (each one at its own window address, completion by an executed write or
the branch-back fetch); that a write to the capture register and a fetch in the window behave as ordinary bus cycles on every CPU.

## 8. Risks

| Risk | Effect | Mitigation |
|------|--------|------------|
| no PDP-11 in GDB (section 2) | the translator has no GDB client yet | C2 interim, C1 as a project (**done**, [gdb-port.md](gdb-port.md)), the register layout is fixed here |
| the order of the trap's bus cycles differs between the models | the capture takes the wrong two writes as the frame on that CPU | the per CPU parameter `TRAP_PUSH_FIRST`, verified by a simulation test on every CPU (stage 2 for the vm2, stage 4 for the others) |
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
    S5["Stage 5 (done)<br/>GDB port (C1)"]
    S1 --> S2 --> S3 --> S4
    S1 -.-> S5
```

| Stage | Content | Done when |
|-------|---------|-----------|
| 1 | `rsp.py` (framing), `cpu11_gdb.py` against a Python model of the module (like `FakePanel`), a scripted test client, the optional C4 test against `gdb-multiarch` | unit tests pass, mutation check of the framing and of every packet handler (including `E01` for a full comparator set) |
| 2 | `wb_dbg` (window, overlay, capture, injection, master port), a testbench with a host model of the transport on `wb_soc` + vm2: `?`, `g`, `G`, `m`, `M`, `s` over 3 instructions, resume | all checks pass on the vm2; the only RAM the debugging changes is the trap frame below the program's SP; a read of an unmapped address returns an error, not a hang |
| 3 | comparators and step-and-compare, watchpoints, the debug interrupt, then `DEBUG` in the QA7 target `vm2_dbg`, channel 4, the bridge default 5, the board | breakpoints, watchpoints and Ctrl-C work on the board with the vm2 |
| 4 | the per CPU checks of section 7, one simulation per CPU, then a board run where a bitstream exists | every CPU passes the trap / `RTT` / step / memory test |
| 5 | decision of section 2 (C1 or C2) | **done (2026-12-17)**: C1, the PDP-11 port of GDB, see [gdb-port.md](gdb-port.md) |

**Status 2026-12-20: stages 1 to 5 are done** (stage 1: [gdb-host.md](gdb-host.md); stages 2 to 4: [wb-dbg.md](wb-dbg.md); stage 5: [gdb-port.md](gdb-port.md)). The board runs were made as the stages came, after asking.
Tests that need no hardware: framing, every handler, the model, the simulations.

## 10. What changes in the repository

| Item | Where |
|------|-------|
| debug module | `lib/wb_dbg/` (new core, RTL, testbench) |
| instance and the third interrupt request | `lib/soc/rtl/wb_soc.v` (`DEBUG`), `wb_vic` N = 3 |
| channel 4 | `wb_soc` `N_CH` 5, `qa7_top` (`QA7_DEBUG`), the `de0` and `nano20k` tops; the bridge default |
| translator, framing, tests | `tools/rsp.py`, `tools/cpu11_gdb.py`, `tools/test_cpu11_gdb.py` |
| docs | this file, `docs/uart-mux.md` (channel 4), `docs/host-tools.md` |

## 11. Decisions

Answered in the review of this PR:

| # | Question | Decision |
|---|----------|----------|
| 1 | hardware module or RAM stub | **hardware module**: a module on the CPU's master path with an RSP translator on the host |
| 2 | where the logic lives | **one `wb_dbg` in `wb_soc` after the adapter, adapters unchanged**; CPU specific facts are parameters set by `wb_soc` |
| 3 | execution breakpoints | **hardware step-and-compare** (exact, no core edit, the program runs slower, interrupt service routines are not stepped) |
| 4 | the native HALT mode of the vm2 and vm3 | **ignored for now** |
| 5 | number of comparators | **4** |
| 7 | `target.xml` over `qXfer` | **provided** (`qSupported` then advertises `qXfer:features:read+`; register names `r0`..`r5`, `sp`, `pc`, `ps`, architecture name `pdp11`, which a GDB port would define) |
| 8 | order of the CPUs | **vm2 first** |

**6. The client: decided.** C1 (a PDP-11 port of GDB) **later**, the light RSP client (C2) in the meantime; stage 1 provides it (`tools/cpu11_dbg.py`). **C1 was done on 2026-12-17** ([gdb-port.md](gdb-port.md)).

## 12. Appendix A: the client in detail (decision 6)

**Would a light-weight Python client follow the GDB protocol?** It does if it is built as a **real RSP client**: it connects to
`cpu11_gdb.py` over TCP and uses the same packets GDB would (`qSupported`, the `target.xml` transfer, `?`, `g`, `G`, `m`, `M`, `c`, `s`,
`Z1`..`Z4`, `0x03`). It is then **a client of the GDB protocol, not GDB**: no symbols, no expressions, no backtrace, but the server is
exercised over the same wire format a GDB would use, and the client can be thrown away the day a GDB port exists. The other way, a
client that calls the debug module's transport directly (`dbg_link.py`), is simpler and a little faster, but then nothing tests the RSP
side and a real GDB would be the first to try it.

```mermaid
flowchart LR
    subgraph NOW["now: interim"]
        PY["cpu11_dbg.py<br/>light client: regs, x, step, cont,<br/>break, watch, load, disasm"]
    end
    subgraph LATER["later: C1"]
        GDB["pdp11-aout-gdb<br/>(a PDP-11 port, separate project)"]
    end
    SRV["cpu11_gdb.py<br/>RSP server, TCP :3333"]
    PY -- "RSP" --> SRV
    GDB -- "RSP" --> SRV
    SRV --> DM["wb_dbg, board"]
```

What the light client could offer, at about 300 to 500 lines on top of the same framing code:

| Command | How |
|---------|-----|
| `regs`, `reg r3 = 0o1000` | `g` / `G` |
| `x 1000 16`, `x/w`, `x/b`, `dump file` | `m` (the I/O page only on request) |
| `load prog.lda` or `prog.bin 0o1000` | `M` blocks (the repository already reads absolute loader files for the paper tape reader) |
| `break 1000`, `watch 177564 w`, `delete n` | `Z1` .. `Z4` (E01 when the four comparators are used) |
| `step`, `cont`, Ctrl-C | `s`, `c`, `0x03` |
| `disasm [addr] [n]` | reads the memory with `m` and calls **`pdp11-aout-objdump`** (a binary, `-m pdp11 -D`), which is in the docker image and not installed on this machine |
| `next` (step over `JSR`) | a breakpoint after the `JSR`, needs the instruction length |

Left out on purpose: expressions, symbols and source lines (they need the GDB port, or a symbol reader added to the client later:
`pdp11-aout-nm` gives the symbols of an a.out).

**Why a PDP-11 GDB (C1) is a separate project:** besides the target description it needs the breakpoint instruction, a frame unwinder for
`gcc-pdp11` code (the prologue analysis), the disassembler hook (opcodes already supports PDP-11) and a build of GDB with
`--target=pdp11-aout`. Estimate: some weeks of part time work, mostly the unwinder; not measured.

## 13. Appendix B: ODT and the HALT mode of the CPUs

**What exists, from the sources:**

| CPU | Console debugger | How it is entered |
|-----|------------------|-------------------|
| lsi | **ODT in the microcode** (`lsi/rom/doc/odt.md`): examine, deposit, registers, go, proceed; no single step | `HALT` instruction, a double bus error, the `HALT` input low (`vm_halt`), a power-up option, a serial BREAK |
| am4 | microcoded ODT | `HALT` input (`irq[4] <= vm_halt`) and the instruction |
| f11 | ODT, or exception 10 (option E7) | `HALT` |
| vm3 | **no ODT; a HALT mode with an external ROM** | `HALT` instruction, the `HALT` input, a double error in kernel mode (test `vm3/tst/haltm.mac`); a halt stack at `100000`, vector 160, a halt-mode debug register at `177710`, left with `RTI` or `RTT` |
| vm2 | HALT mode, its bus cycles are flagged by the address MSB; the core keeps a copy of the PC (`cpc`) | the `HALT` input (`vm_halt`) |
| vm1 | no internal ODT, "special HALT mode and external ROM" (readme); `HALT` and double error take the vectors `160002` and `160006` | `HALT` |
| t11 | none found | the `HLT` pin raises a supervisor exception |

**Does it make sense to write an ODT-like firmware for the HALT mode of the vm1 and vm2 (and vm3)?** Yes, as a **separate, optional
project**, for two reasons that are independent of the GDB work:

1. **A console monitor for the CPUs that have none.** The lsi, am4 and f11 give ODT for free on the console (channel 0); the vm1, vm2
   and vm3 would get the same experience (`/` examine, `<CR>` close, `$` registers, `P` proceed, `G` go) from a ROM in PDP-11 code,
   about 1 KB, assembled with `pdp11-aout-as` and served by a small ROM slave. The command set can follow `odt.md`. It needs a way to reach
   the ROM in the SoC (for the vm2 and vm3 the address MSB of `wbm_adr_o` marks a halt-mode access, for the vm1 the vectors at 160002
   and 160006 lead into the I/O page) and a trigger (the `HALT` input from a panel key or a serial break).
2. **A second debug backend for the module.** In HALT mode the CPU does not use the program's stack or vectors, and it is entered by an
   NMI-like request, so it works **at priority 7 and with the stack in ruins**, which the trap-vector method cannot do. `HALT` also gives
   a software breakpoint without the vector 14 overlay (the host writes `000000` instead of `BPT`). That is decision 4, ignored for now;
   the register map and the transport of `wb_dbg` do not change if this backend is added later.

**What stays unknown, and has to be learned before such a firmware is written:** the exact entry sequence of the vm1 and vm2 (the vm3 is
documented by its test), which registers are saved where, whether `RTT` leaves halt mode on each CPU, how the vm1's ROM is mapped. The
vm1 documentation is a Russian PDF (`vm1/doc/1801vm1.pdf`); the model itself is the reference.

**How this relates to the GDB work:** it does not block it. A `HALT` instruction in a program on lsi, am4 or f11 drops the CPU into the
microcoded ODT on channel 0 and the debug module cannot park it there (the CPU does not execute instructions); the stop is visible as
"the program stopped and the console shows `@`". Handling that case in the translator (a stop reply) is a later refinement.
A cheap addition for those CPUs: a **break key** (a virtual key of the panel wired to the `HALT` input, as the DE0 already does with SW2)
enters ODT from the host.

## Summary

The plan (revision 2) was implemented: the debug module `wb_dbg` in the fabric ([wb-dbg.md](wb-dbg.md)), the RSP translator and light client on the host ([gdb-host.md](gdb-host.md)) and the PDP-11 port of GDB ([gdb-port.md](gdb-port.md)); stock GDB has no PDP-11, so the port is four patches on upstream `binutils-gdb`. Revision 1 (a monitor in the target's RAM) was kept only as an alternative.
