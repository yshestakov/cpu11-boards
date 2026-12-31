# `wb_dbg`: the debug module, transport and registers

`wb_dbg` is the debug module attached to the CPU adapters: registers, memory, single step, hardware breakpoints and watchpoints over channel 4 of the serial link, for the RSP server `tools/cpu11_gdb.py`. It is implemented (`lib/wb_dbg/rtl/wb_dbg.v`), simulated and run on all seven CPUs (vm1, vm2, vm3, lsi, am4, t11, f11) of the QA7, the DE0 ([board-de0.md](board-de0.md)) and the Tang Nano 20K ([board-nano20k.md](board-nano20k.md)): registers, memory, step, `BPT`, four comparators, `RUN`, `HALT`, data watchpoints of a free running program through the debug interrupt, the `tools/board_dbg_test.py` soak and a GDB session. **Not done:** the MMU (the vm3 and f11 with the MMU on) and hardware runs of hours.

This document began as the specification and is now also the record of the build. It is the contract between the host side (the RSP server `tools/cpu11_gdb.py`, the light client, `dbg_link.py`, the Python model used by the tests)
and the RTL: the transport frames and the register map were fixed before the RTL and are described in sections 1 to 5; the sections from "Stage 2" on record what was built and measured in each stage, in the order it happened (so a
sentence such as "not built" or "not tested" in an early section is the state of that day, and a later section says what changed). The design and the decisions are in [gdb-plan.md](gdb-plan.md). Details marked
**to be refined in simulation** were refined in the stage sections; the **transport frames and the register map** are meant to stay.

## 1. Overview

```mermaid
flowchart LR
    GDB["GDB or own client"] <-- "RSP / TCP" --> TR["cpu11_gdb.py<br/>RSP translator"]
    TR -- "calls" --> LK["dbg_link.py<br/>frames, retry, timeouts"]
    LK <-- "mux channel 4<br/>(frames, section 2)" --> TP["wb_dbg: transport<br/>frame parser"]
    TP --> RG["registers<br/>(section 3)"]
    TP --> MP["master port<br/>(memory, timeout)"]
    RG --> CT["control FSM<br/>park, inject, resume,<br/>step-and-compare"]
    CT --> BS["bus snooper / overlay<br/>(CPU master path)"]
    CMP["4 comparators"] --> CT
    BS --> CMP
```

## 2. Transport (mux channel 4)

Request and response frames, the host is always the initiator, one request at a time (no pipelining):

```
request:   STX  cmd  len  payload[len]  cks
response:  STX  st   len  payload[len]  cks
```

| Field | Size | Meaning |
|-------|------|---------|
| `STX` | 1 | `0x02` |
| `cmd` / `st` | 1 | command (section 2.1) / status (section 2.2) |
| `len` | 1 | payload length, 0..64 |
| `cks` | 1 | two's complement of the sum of all bytes from `cmd` to the end of the payload: the sum of `cmd`, `len`, the payload and `cks` is `0` modulo 256 |

All multi-byte numbers in payloads are **little endian**. The mux channel is transparent for every byte value (the escape byte 0x10 is
handled by `wb_uart_mux`), `STX` may appear inside a payload, so the parser is **length driven**.

**Resynchronisation.** A byte stream can lose bytes (a full channel FIFO drops bytes). The device parser returns to "wait for `STX`" when
(a) a frame has a bad checksum, or (b) **no byte arrives for 4 ms** inside a frame. A bad frame gets no response; the host times out
(**100 ms** for a register command, **250 ms** for a memory command) and **repeats the request, up to 3 times**; because every command is
idempotent the repeat is safe (a repeated `WRITE_MEM` writes the same bytes to the same addresses; `RESUME` and `STEP` are not repeated
blindly, see 2.3). The host also **drains** the channel before the first request after a timeout.

### 2.1 Commands

| `cmd` | Name | Request payload | Response payload |
|-------|------|-----------------|------------------|
| `0x01` | `READ_REG` | `a:1` | `value:4` |
| `0x02` | `WRITE_REG` | `a:1, value:4` | - |
| `0x03` | `READ_MEM` | `addr:3, count:1` (1..64) | `count` bytes |
| `0x04` | `WRITE_MEM` | `addr:3, data[1..60]` | - |
| `0x7F` | `ID` | - | `"DBG1", version:1, ncomp:1, flags:2` |

`addr` is a **22 bit physical byte address** (the Wishbone address of the SoC: I/O page = 17760000 .. 17777777). `READ_MEM` and `WRITE_MEM`
use the module's own bus master and need the CPU **parked** (status `ST_BUSY` otherwise). The module accesses aligned words where it can
and uses byte selects for an odd start or end; an access to the I/O page is a real bus access with its side effects.

### 2.2 Status codes

| `st` | Name | Meaning |
|------|------|---------|
| `0x00` | `OK` | done |
| `0x01` | `ST_BADCMD` | unknown command or bad length |
| `0x02` | `ST_BUSY` | the CPU is not parked (a memory or register command needs it) |
| `0x03` | `ST_BUSERR` | **the module's access timeout expired**: no slave answered (an unmapped address) |
| `0x04` | `ST_NOCPU` | an injected instruction did not complete in time (the CPU is not responding as expected) |
| `0x05` | `ST_BADREG` | unknown register address, or a write to a read-only register |

### 2.3 Which commands may be repeated

`READ_REG`, `READ_MEM` and `ID` have no side effect on the CPU (a `READ_MEM` of a device register in the I/O page does, and the translator
does not repeat those). `WRITE_REG` and `WRITE_MEM` set the same value again. **`CTRL` writes that start the CPU (resume, step, run) are
never repeated after a timeout:** the host reads `STATUS` first and decides.

## 3. Registers

32 bit, addressed by an 8 bit number. "RO" read only, "RW" read and write.

| `a` | Name | Access | Content |
|-----|------|--------|---------|
| `0x00` | `ID` | RO | `0x44424731` (the ASCII of "DBG1" as one number; the `ID` **command** returns the ASCII bytes) |
| `0x01` | `CTRL` | RW | bit 0 `ENABLE` (the module overlays the trap vector, it can park the CPU); bit 1 `HALT` (write 1: raise the debug interrupt, Ctrl-C); bit 2 `RESUME` (write 1: resume the program from the frame, T = 0); bit 3 `STEP` (write 1: resume with T = 1, stop after one instruction); bit 4 `RUN` (write 1: resume with T = 1 and compare, section 4); bit 5 `CLEAR` (write 1: forget the stop). Bits 2..5 are commands, they read as 0. |
| `0x02` | `STATUS` | RO | bit 0 `PARKED` (the CPU is in the window, registers and memory commands work); bit 1 `RUNNING`; bits 4:2 `REASON` (0 none, 1 halt request, 2 step done, 3 `BPT`, 4 breakpoint comparator, 5 watch comparator); bit 5 `BUSY` (an injection is in progress); bits 15:8 the index of the comparator that stopped the CPU; bit 31 `TIMEOUT` (the last bus access of the master port timed out) |
| `0x03` | `PC` | RW | the program's PC from the captured frame (after a `BPT` stop it is the address of the `BPT`, section 4.2) |
| `0x04` | `PSW` | RW | the program's PSW from the frame, **with the T bit hidden when the module set it** |
| `0x05` | `SP` | RW | the program's SP, **corrected for the trap's push** (the CPU's SP + 4 after an entry) |
| `0x08`..`0x0D` | `R0`..`R5` | RW | a read **injects** `MOV Rn,@#capture`, a write injects `MOV #value,Rn` (section 4.1); needs `PARKED` |
| `0x10 + 2i` | `CMP_ADDR[i]`, i = 0..3 | RW | comparator address, 22 bit byte address |
| `0x11 + 2i` | `CMP_CTRL[i]` | RW | bit 0 enable; bits 2:1 type (0 execution, 1 write, 2 read, 3 access); bits 7:4 `log2` of the length in bytes (0 = 1 byte, 1 = 2 bytes, ... up to 5 = 32 bytes), the address is compared aligned to that length |
| `0x20` | `HIT_ADDR` | RO | the address of the last access that fired a data comparator |
| `0x21` | `FRAME_PSW_RAW` | RO | the PSW as pushed by the CPU (for tests: T bit visible) |
| `0x22` | `FRAME_SP_RAW` | RO | the CPU's SP as seen by the injected `MOV SP,@#capture` (for tests) |

A `STATUS` read is always allowed. `CTRL` command bits are accepted only in the states in the table below, otherwise the write is
ignored and `STATUS` is unchanged:

| State | `PARKED` | `RUNNING` | commands accepted |
|-------|----------|-----------|-------------------|
| disabled (`ENABLE` = 0) | 0 | 0 | `ENABLE` |
| running | 0 | 1 | `HALT`, `CLEAR`, `ENABLE` = 0 |
| parked | 1 | 0 | `RESUME`, `STEP`, `RUN`, `CLEAR`, all register and memory commands |

## 4. The mechanism behind the registers

All of this is **to be refined in simulation**; it is here so that the host side knows what the registers mean.

### 4.1 The window

17774000 .. 17774777 (a parameter, `DBG_WIN`; 17773000 is avoided: it is a start address of the t11, f11 and vm3). The module serves the
CPU's reads and fetches there and takes its writes:

| Offset (octal) | Content |
|----------------|---------|
| 000 | the **capture register**: a write by the CPU stores the data (word), the module signals completion of a register read |
| 400 | the **parked loop**: the word `000777` (`BR .`) |
| 200 + 020 k | injection slot k (k = 0 .. 7, rotating): the injected instruction, its operand word, and a branch back to the parked loop. A fresh slot for every injection, so a word the CPU prefetched but did not execute does no harm. |

Injected instructions: read `Rn` = `MOV Rn,@#capture` (`010037 + n * 0100`, then the address word, then `BR` back); write `Rn` = `MOV #value,Rn`
(`012700 + n`, then the value word, then `BR` back); resume = `RTT` (`000006`). **Completion** is something only an executed instruction
does: the write to the capture register (read), the fetch of the branch back (write).

### 4.2 Entry and frame

`ENABLE` overlays the **reads of vector 14 and 16** with the entry PC (the parked loop) and the PSW `0340`, and the same for the **debug
interrupt vector** (`DBG_VEC`, default 0310) which `HALT` raises through the VIC at priority 7. The module snoops the CPU's writes and keeps the last two
(address, data); the writes pass through to RAM. **Which two writes are the frame depends on the CPU**, a parameter `TRAP_PUSH_FIRST` (set by `wb_soc` per CPU,
**verified by a simulation test on every CPU**): 1 = the CPU pushes PSW and PC and then reads the vector, the frame is the last two writes **before** the vector
read; 0 = it reads the vector first, the frame is the **next two writes after** it. A **`BPT` stop** is told from a trace stop: the module did not set T for a
step and the word at PC - 2 (read through the master port) is `000003`; the module then reports PC - 2.

The two pops of `RTT` are served **by sequence, not by address**: after the injected `RTT` has been fetched, the first data read outside the window is the
PC and the second the PSW. (The host can move SP with a `WRITE_REG SP`, so the pop addresses are not the recorded write addresses; prefetches go to window
addresses and do not disturb the sequence.) This is where T is set for a step or a run.

### 4.3 Step, run (step-and-compare), free run

- `STEP`: resume with T = 1; the next trace entry parks the CPU, `REASON` = 2.
- `RUN`: resume with T = 1; **on every trace entry** the module compares the PC with the **execution comparators** and the data
  comparators' flag; no match: it resumes **by itself** (an injected `RTT`), a match: it parks the CPU, `REASON` = 4 or 5.
- `RESUME` (free run): T = 0; stops by `BPT`, a watch comparator (through the debug interrupt, at the next instruction boundary below priority 7),
  or `HALT`.
- Interrupt service routines are **not stepped** in `RUN` (their PSW has T = 0): a breakpoint inside one is not hit.

## 5. Parameters of the module

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `DBG_WIN` | `22'o17774000` | base of the window |
| `DBG_VEC` | `12'o310` | vector of the debug interrupt |
| `N_CMP` | 4 | comparators |
| `MEM_TIMEOUT` | 1024 | clocks, access timeout of the master port |
| `PARK_TIMEOUT` | 4096 | clocks an injected instruction may take before `ST_NOCPU` |
| `HAS_RTT` | 1 | the CPU decodes `RTT` (set by `wb_soc` per CPU, see the plan, section 7) |
| `TRAP_PUSH_FIRST` | 1 | 1 = the CPU pushes PSW and PC before it reads the vector, 0 = after (set by `wb_soc` per CPU, verified in simulation) |


## Stage 2: what is built and what was measured (vm2)

*Historical: the right column of the table is what stage 2 did not have yet; every item of it was built in the stages below.*

`lib/wb_dbg/rtl/wb_dbg.v`, inserted in `wb_soc` by the parameter `DEBUG = 1` (ports `dbg_rx_*`, `dbg_tx_*`; no mux channel yet).
Test: `fusesoc run --target=sim_vm2_dbg yshestakov:wb:wb_soc` (testbench `lib/soc/tb/wb_soc_dbg_tb.v`, program `lib/soc/tst/dbg_vm2.mem`),
64 checks, 8 s. The testbench is a host that speaks the frames; it drives the real vm2 core.

| Built | Not built (later stages) |
|-------|--------------------------|
| frames, `ID`, `READ_REG`, `WRITE_REG`, `READ_MEM`, `WRITE_MEM`, status codes, idle resync | free-run watchpoints by the debug interrupt (a watchpoint needs RUN) |
| R0..R5 by injected `MOV`, PC, PSW, SP (written by an injected `MOV #,SP` at resume) | `HALT` (the debug interrupt): debugging starts at the first `BPT` |
| memory through the own bus master (byte lanes, bus timeout -> `ST_BUSERR`) | `TRAP_PUSH_FIRST = 0`, other CPUs |
| `RESUME`, `STEP` (T bit in the second pop), `CLEAR`, reasons `STEP` / `BPT` | |

**Measured on the vm2** (bus trace of `BPT`, `RTT` with T, trap by T): the trap pushes PSW (SP-2) then PC (SP-4) and only then reads vectors 14
and 16, so `TRAP_PUSH_FIRST = 1` holds; the RTT pops PC from SP, PSW from SP+2; with T set in the popped PSW exactly one instruction runs
and the trap goes through vector 14, with the frame PC after that instruction; the CPU prefetches one word past the instruction, so everything
in the window answers `BR .` unless it is a slot.

Mutation check of the RTL: 24 breakages (frame order, T bit, pop order, SP arithmetic, byte lanes, checksum, idle resync, lengths, CLEAR,
capture, bus error, park checks, read data path, ...), all caught after the testbench got four more checks; one case, the rotation of
the injection slots, cannot be seen on the vm2 (it has no instruction cache) and is kept for the other CPUs.


## Stage 3a: comparators and RUN (vm2, simulated)

Built: `CMP_ADDR` / `CMP_CTRL` (registers 0x10..0x17), `HIT_ADDR` (0x20), `ID.ncomp` = 4, `CTRL.RUN`, `CTRL.HALT` **while a RUN is going**, reasons `HALT` 1,
`BREAK` 4, `WATCH` 5, `STATUS[15:8]` = the comparator. Tests: `sim_vm2_dbg` (105 checks), and `tools/test_dbg_cosim.py` runs the real host software
against the RTL (`sim_vm2_dbg_cosim`, `tools/dbg_cosim.py`).

How a RUN works: T = 1 in every resume; at every trace entry the module (1) stops when `HALT` was asked, (2) stops on a data hit (reason 5, `HIT_ADDR` = the address of
the cycle), (3) stops when the PC matches an execution comparator (reason 4), (4) if the PC is the previous PC + 2 reads the word at the previous PC through
the master port and stops with reason 3 when it is `BPT` (the PC is the address of the `BPT`), (5) otherwise resumes by itself. A word `000003` that is the
operand of a two word instruction is not taken for a `BPT` (tested: `MOV #3,R3`).

Decisions and limits that are **not obvious**:

- **A data comparator needs RUN** (**superseded: a watchpoint also works in free run, see "Watchpoints in free run" below**). In stage 3a a watchpoint was evaluated at the trace entries and `cpu11_gdb.py` used `RUN` for `c`
  whenever any comparator was set; an execution comparator still needs RUN.
- **The address of a `BPT`** is reported as the PC (the frame PC - 2), in free run and in RUN, as the Python model and the stop replies assume. A host that
  continues from there executes the `BPT` again (the debugger removes it or moves the PC first); a `STEP` from there steps over the `BPT`, the stop reason is `STEP`.
- **Hits on the trap's own pushes are dropped**: a write hit counts only when it is not one of the last two writes of the program (the frame the trace trap
  pushed); a watch on the stack frame therefore sees the program's pushes, not the module's. An *interrupt* in a RUN pushes its frame in the same way, and
  that one is not recognised (a watch on the stack can fire on it).
- **A read comparator also fires on instruction fetches**: no wrapper has a fetch indicator.
- **The comparators are physical addresses.** The execution compare maps the 16 bit PC (I/O page at 160000) and does not know a CPU MMU.
- **Interrupt service routines are not stepped** (their PSW has T = 0): a breakpoint inside one is not hit; a data hit inside one is, at the next trace entry.
- **The reason of a stepped `BPT`** is `STEP` (the module cannot tell).
- The comparator registers can be written only while the CPU is parked as the other registers; the host clears them at attach.

**What the simulation found that the stage 2 tests had not**: the `RTT` pop state changed when the cycle started, so the acknowledge cycle of the second pop was no longer
local: the module passed it to the bus (a harmless stray read of the stack) and a read comparator on the stack counted it. Fixed: the state changes when the
acknowledge cycle ends.

Mutation check of this stage: 26 breakages, all caught or equivalent: a hang counts as caught (the testbench has a time limit); two mutations
(the sticky hit not cleared at the start of a RUN, and not consumed at its stop) hide each other, and the `~local_hit` in the data compare is redundant with
`cs == CS_PASS`.


## Stage 3b/3c: HALT by the debug interrupt, channel 4, the board target

**HALT of a free running program.** `CTRL.HALT` in free run raises a request to the VIC (priority 7, vector `DBG_VEC` = 0310, source 0 of the VIC so it wins ties); the
module overlays the reads of 0310/0312 like those of 14/16 and the stop reason is `HALT` with the PC the program was interrupted at (no `- 2`). **Measured on the vm2 with
the same bus trace as for `BPT`**: the interrupt pushes PSW (SP-2) then PC (SP-4) and reads the vector afterwards, so `TRAP_PUSH_FIRST = 1` for it as well. The request is
dropped when the VIC acknowledges it or the CPU is parked. In a RUN `HALT` is a flag checked at the next trace entry (no VIC).
**Limit:** the interrupt is taken only when the program runs below priority 7 (the PSW is the program's; the test program of the testbench has priority 7 from its
start word, the host lowers it with `WRITE_REG PSW` before the resume). A program at priority 7 cannot be stopped in free run; a RUN can. The vm2 has no PSW on the bus
(`177776` times out), so a program cannot lower its priority with a store: the start word, `MTPS` or an `RTI`/`RTT` do.

**Channel 4.** With `MUX = 1` and `DEBUG = 1` `wb_soc` has 5 channels of `wb_uart_mux`: channel 3 is the panel (unused without `PANEL`), channel 4 the debug module.
Test: `sim_vm2_dbg_mux` (the host side of the link in the testbench: select channel 4, ID, enable, wait for the `BPT`, registers, ESC bytes in the data in both directions).
`tools/cpu11_mux.py run --channels 5` creates the fifth PTY ("debug"); the default stays 4, so existing 4-channel bitstreams work as before. **A channel the FPGA does not
have must not be used**: the hardware ignores the selection and the bytes go to the channel selected before.

**Board.** `boards/qa7/qa7.core` target `vm2_mux_dbg` (`QA7_DEBUG=1`) with the image `lib/soc/tst/dbg_demo_vm2.mem`: a counting loop (`INC R0`, `MOV R0,@#3000`) at priority 0, to
attach to with `cpu11_gdb.py` (the attach uses `HALT`). (The DE0 and the Tang Nano 20K got the module later, see [board-de0.md](board-de0.md) and [board-nano20k.md](board-nano20k.md).) It works on the hardware, see below.

How the pieces fit on a board: `cpu11_mux.py run --channels 5 --link-dir D ...` -> `cpu11_gdb.py --dev D/debug` -> `cpu11_dbg.py` (or a GDB once the PDP-11 port of
GDB exists). The mux, the panel and the debug channel can be used at the same time.


## Test on the QA7 board (2026-12-16)

Bitstream `vm2_mux_dbg` (Vivado 2023.2, 95 MHz, WNS +0.194 ns, WHS +0.049 ns, the RAM image read), the bridge `cpu11_mux.py run --channels 5`, `cpu11_gdb.py --dev /tmp/cpu11/ch4`,
the light client (`rsp_client.py`). The CPU runs the counting loop of `dbg_demo_vm2.mem`; the attach stops it by the debug interrupt. All of it passed:

| Test | Result |
|------|--------|
| `ID`, enable, HALT of the running loop, registers, memory, 3-instruction step, hardware breakpoint, write watchpoint (`tools/cpu11_dbg.py`) | as expected, R0 and PC consistent |
| 10 `c` + Ctrl-C, 5 breakpoint stops with R0 counting every iteration, a write watchpoint (stops after the store, memory = R0), 64 bytes memory write/read, register write | all ok |
| soak: 300 Ctrl-C stops at random moments (including the 50 Hz line clock interrupts), 200 breakpoint stops, 40 random memory blocks of 1..1024 bytes | 0 bad |

**What the board found that the simulations had not**
1. **A 64 byte read did not arrive.** Its response is a frame of 68 bytes; a multiplexer channel has a 64 byte FIFO that drops what does not fit, and the module wrote the frame in 68 clocks while the
   link drains one byte per 10 us. Fix: `TX_GAP`, the module paces its bytes at one link byte time (`wb_soc` sets it with `MUX = 1`). The mux testbench now reads 64 bytes (it fails without the gap).
2. **The first image had no handler for the 50 Hz line clock interrupt (vector 100)** and the program, running at priority 0, jumped into zeroed memory and trashed the RAM. The demo image now has an `RTI` there.
   Any program that runs below priority 7 on the SoC needs a vector 100.

Not tested (as of 2026-12-16; the other CPUs and the soaks came in the sections below): the console (channel 0) and the panel at the same time as the debug channel on the board, other CPUs, long runs (hours), temperature.


## Stage 4: other CPUs

### vm3 (simulated; the bitstream was run on the board later the same day, see "The vm3 on the QA7 board")

`sim_vm3_dbg` (the same 115 checks as the vm2, image `lib/soc/tst/dbg_vm3.mem`: start vector 24/26) and `sim_vm3_dbg_cosim` (the 5 scenarios of the real host software against the RTL) pass.

**What was different, measured with the bus trace**

| | vm2 | vm3 |
|-|-----|-----|
| order of a trap | push PSW, push PC, read 14, read 16 | **read 16, push PSW, push PC, read 14** |
| debug interrupt | same as the trap | same as the trap (checked by the HALT tests) |
| start | vector 0/2 | vector 24/26 (`boot_i` = 11) |
| RAM | 16 KB | 32 KB (`MEM_AW` 14) |
| window 17774000, injection, RTT pops, T bit, `BPT` check | works | works unchanged |

The module had waited for the read of 16 after the read of 14 to leave the "vector" state, so on the vm3 it never parked. It now needs only the first fetch at the parked loop
(`CS_VEC`, `CS_ENTER`); the frame is still the last two writes before the read of 14, which is the last vector read on both CPUs. Nothing else had to change:
the frame rule `TRAP_PUSH_FIRST = 1` holds for the vm3 as well, the parameter `TRAP_PUSH_FIRST = 0` has not been needed by any CPU so far.

Limits of the vm3: with the MMU **on** the program's addresses are virtual: the PC compared by an execution comparator and the addresses the translator sends are not translated
(the comparators and the memory commands are physical); the stage 3a limits (watch needs RUN, reads count fetches) apply. The MMU was not tested. QA7 target `vm3_mux_dbg`
(75 MHz, image `dbg_demo_vm3.mem`) was built and tested on the board, see the section after this one.


### The step that did not execute (found on the vm3 board, 2026-12-16)

On the vm3 board 79 of 200 breakpoint stops in the counting loop repeated the previous R0: after a `STEP` the PC was unchanged and the instruction had not run
(R0 and the word at 3000 unchanged, reason `STEP`). A raw link test (RUN to 1010, STEP, 120 times) showed 54 such steps; the bus trace of a simulation with a 10 us line clock
reproduced it, the vm2 loop with a slow clock did not.

**Cause.** The line clock interrupt (vector 100) is latched while the program is parked at priority 7 and is taken at the first instruction boundary after the resume. The handler
ends with `RTI`, which restores the PSW *with T set*, and the trace trap follows at once, **before the stepped instruction**: PSW 0320 popped, fetch of the instruction, read of
vector 102, two pushes, read of 100, the handler, `RTI`, the trace trap with the same PC. **The event interrupt of the vm3 is not masked by the priority bits** (7:5 = 6 in the
popped PSW did not stop it), so a step cannot be protected by raising the priority; a first attempt that did so was removed. (`RTT`, which the module uses, inhibits the trace
trap for one instruction; `RTI` does not.)

**Fix, in the module.**
- *STEP:* the module counts pairs of back-to-back writes of the program since the resume (`pair_cnt`: only a trap or an interrupt entry writes twice in a row; the frame of the trace
  trap itself is the first pair). A trace entry with a second pair **and** the PC where the step started means an interrupt took the entry before the instruction: the module
  steps again by itself (`RS_STALL`, T stays set, the host sees no stop). A step into `BR .` still stops after one execution.
- *RUN:* a first trace entry with no progress from the resume PC is not compared (`first_entry`), so continuing from a breakpoint address does not stop there again at once.
  Limit: a breakpoint on a one-instruction self loop at the very address the run starts at is skipped once.
- A stepped `EMT`/`TRAP`/`BPT` runs the handler free (the vector's PSW has T = 0): the step stops after the `RTI` if the handler returns with T, else control is lost until a `BPT`
  or `HALT`. Not changed.

**Tests.** `sim_vm2_dbg_loop` and `sim_vm3_dbg_loop` (the board demo image, a line clock interrupt every 10 us, the real host software): 25 breakpoint stops count R0 +1 each, 24 steps
each execute one instruction (PC sequence 1010, 1014, 1006), 10 Ctrl-C stops. The vm3 failed the breakpoint and step tests before the fix (`R0 304 after 304`), both CPUs pass after it.
The 115 checks of both CPUs and the 5 scenarios of the co-simulation pass as before.

A simulation reads **X** from a register the program never wrote, which breaks the checksum of the response; the demo images initialise R0..R5 (`dbg_demo_vm2.mem`, `dbg_demo_vm3.mem`),
and `dbg_cosim.py` keeps the raw X lines (`XTX` in its log) for the diagnosis.

### The vm3 on the QA7 board (2026-12-16)

`vm3_mux_dbg`, Vivado 2023.2, 75 MHz, WNS +0.191 ns, WHS +0.026 ns, the RAM image read, no critical warning; the bridge `--channels 5`.

| Test | Result |
|------|--------|
| the first bitstream (without the step fix): 10 Ctrl-C, watchpoint, 64 byte memory, registers; 300 Ctrl-C and 40 memory blocks of the soak | ok |
| the same: 5 / 200 breakpoint stops with R0 counting | **79 of 200 bad** (the step that did not execute) |
| after the fix: RUN to 1010 + STEP, 120 times (raw link) | 0 anomalies (54 before) |
| after the fix: the GDB protocol test and the soak (300 Ctrl-C, 200 breakpoint stops, 40 memory blocks) | all ok, 0 bad |


### t11 (simulated and tested on the QA7 board; the module did not change)

`sim_t11_dbg` (113 checks: the 115 of the vm2 without the bus error test, see below), `sim_t11_dbg_cosim` (5 scenarios of the real host software) and `sim_t11_dbg_loop` (the board demo, a line clock interrupt
every 10 us: breakpoint stops count R0, every step executes an instruction, Ctrl-C) pass. QA7 target **`t11_mux_debug`** (75 MHz, `QA7_DEBUG=1`, image `dbg_demo_t11.mem`; the older target `t11_mux_dbg` is the UART-state-on-LEDs one):
Vivado 2023.2, WNS +0.475 ns, WHS +0.071 ns, the RAM image read, no critical warning.

What the T-11 does differently, and how the module copes:

| T-11 | Effect |
|------|--------|
| it starts at the address of the `BSEL` pins (5 = 0) with PSW 340, no start vector | the images have code at 0 (`JMP @#1000`, the demo `JMP @#1020`, the vectors from 4) and lower the priority with an `RTT` (the host does it with `WRITE_REG PSW` before a resume) |
| **no bus timeout**, `wb_soc` acknowledges every address (`ACK_UNMAPPED`) | a memory command to a hole reads zeros and drops writes, **`ST_BUSERR` and `E02` never happen on the t11** (the testbench skips that check) |
| it reads the destination of a `MOV` before writing it (`R 3010`, then `W 3010`) | a **read** comparator sees that read; a pure write watch (`Z2`) is not affected |
| the debug interrupt is a priority-7 request through the coded pins with VEC, the vector comes in the acknowledge cycle that cannot be stalled | works unchanged: the request is dropped at the VIC acknowledge, the reads of 0310/0312 are overlaid like any vector |
| the line clock is a priority-6 request with the internal vector 100 | the demo needs an `RTI` there, as the others |
| trap order: pushes first, then vector reads (as the vm2) | no change |

**Does the vm2 or the t11 need the step retry?** To find out the retry was switched off in a build and the step test of the loop scenario run on both: it **passes on the vm2 and the t11 without it**
(10 us line clock); only the vm3 failed. So the stalled step (the previous section) has so far been seen only on the vm3; the retry is harmless on the others and is kept for all.

QA7 board tests, `t11_mux_debug`: ID, image intact, 5 halt/resume cycles across line clock interrupts; RUN to 1010 + STEP 120 times (raw link): 0 anomalies; the GDB protocol test (10 Ctrl-C, 5 breakpoint stops with R0
counting, write watchpoint, 64 byte memory, register write): all ok; soak 300 Ctrl-C stops, 200 breakpoint stops, 40 random memory blocks: 0 bad.


### f11 (simulated and tested on the QA7 board) and how it differs from the vm3

`sim_f11_dbg` (115 checks), `sim_f11_dbg_cosim` (5 scenarios), `sim_f11_dbg_loop` (3 scenarios, a line clock interrupt every 10 us) pass; QA7 target `f11_mux_debug` (100 MHz, the three microcode ROMs and the
counting loop; Vivado WNS +0.103 ns, WHS +0.031 ns, no critical warning) passes the whole board test: 0 of 120 anomalies in RUN + STEP, the GDB protocol test, 300 Ctrl-C stops, 200 breakpoint stops, 40 memory blocks.
The f11 is the DEC F-11 replica (PDP-11/23 chip set: data, control and MMU chips, microcode in three ROMs, floating point microcode), the vm3 the 1801BM3. They have the same address mapping in the adapters, the
same 32 KB RAM in these SoCs and the same start from the vector 24/26 (`boot_i` = 11).

| Measured | vm3 | f11 |
|----------|-----|-----|
| start-up reads | vector 26 (PSW), then 24 (PC) | **24 (PC), then 26 (PSW)** |
| a `BPT` / trace trap | read 16, **push PSW, push PC**, read 14, fetch | **read 14, read 16, then push PSW, push PC**, fetch |
| where the trap frame is | the two writes before the vector read | the two writes **after** the vector read |
| a trace entry before the instruction after a line clock `RTI` (a stalled step, section "The step that did not execute") | yes, without the retry the step stalls | **yes, the same** (the step test fails without the retry) |
| the debug interrupt, comparators, `RUN`, `RTT` with T, the window in the I/O page | work | work |

(The vm2, vm1, t11, lsi and am4 did not stall without the retry in the same test.) So the f11 behaves like the vm3 for interrupts, and differs from it only in the order of its bus cycles in a trap.

**What the f11 changed in the module.** The f11 is the first CPU that pushes **after** the vector read (the design called it `TRAP_PUSH_FIRST = 0`), and no per-CPU parameter was needed: the module remembers the two writes before the read
of vector 14 and counts the writes between that read and the first fetch of the parked loop; with two writes the frame is those, otherwise the remembered ones. Two things depend on that order and were adapted:
the write hits of the data comparators (on a CPU that pushes first the two newest writes in the pipeline are the frame and are dropped, on the f11 they are the program's and are **promoted** to a hit) and the pair counter of the step retry
(the trap's own pair is counted in the second case only). Without the second change a write watchpoint never fired on the f11 (9 of the 115 checks failed). The vm1, vm2, vm3 and t11 results did not change.

### vm1 (simulated and tested on the QA7 board; the first vm1 on this board)

`sim_vm1_dbg` (115 checks), `sim_vm1_dbg_cosim` (5 scenarios), `sim_vm1_dbg_loop` (3 scenarios, a line clock interrupt every 200 us, the vm1 needs about 20 us per loop iteration) pass. New QA7 target `vm1_mux_debug`
(50 MHz, `QA7_CPU_REGS=1`, `QA7_CPU_ID=1`; Vivado WNS +4.48 ns, WHS +0.029 ns, about 3800 LUTs and 4 block RAMs, the image read) passes the whole board test (0 of 120, the GDB protocol test, soak 0 bad).

| vm1 | |
|-----|-|
| it starts at address 0 with PSW 340 (priority 7) and reads its start options at 177716 first | the test images have code at 0 |
| 1801BM1 has the basic instruction set; `000006` as the module's `RTT` resume works | steps, run and resume work with T; the step does not stall without the retry |
| microcoded, slow: 20 us a loop iteration, an interrupt needs some 10 us | the loop tests use a 200 us line clock, the harness needs timeouts in minutes (`attach_timeout`) |

**Why the first demo image took no interrupt on the vm1.** With an image that reached its loop by a `JMP` the vm1 took **no interrupt at all**, neither the line clock nor the debug interrupt, in the simulation (1.3 ms) and on the board
(18 s); with an image that lowers the priority by an `RTT` it takes both. The reason is simple: **the vm1 resets with PSW 340**, and the `JMP` image never lowered the priority. (This was first misread as an unexplained property of the vm1;
the misreading came from the tests: the vm1 reaches its first `BPT` before the host has enabled the module, that `BPT` pushes `0340`, and the trap through the still-zero RAM vectors loads PSW 0, so the `BPT` the module caught later showed PSW 0.
The test image of the vm1 now waits long enough, 128 iterations of about 21 us, for the module to be enabled before the first `BPT`, and every CPU is checked against `0340`.) A program that runs at priority 7 cannot be stopped in free run by
the debug interrupt, on any CPU; a `RUN` can.

### What the demo images learned (all CPUs)

An image that starts at priority 0 can take an interrupt that is already pending before the first instruction has set SP: on the f11 the line clock pushed onto an uninitialised stack, overwrote its own start vector at 24/26, trapped to
4 and stayed there. **The demo images now start at priority 7, set up, and lower the priority with an `RTT`** (`CLR -(SP)`, `MOV #loop,-(SP)`, `RTT`), clear R0..R5 (a simulation reads X from a register the program never wrote, which corrupts the
checksum of a response), and handle the line clock (vector 100: `RTI`). The bitstreams of the vm2 and vm3 that were tested earlier on the board were built with the older images (it did not matter at 50 Hz); rebuilding gives the new ones.


### am4 and lsi (simulated and tested on the QA7 board; the module did not change)

Both are LSI-11 replicas with microcode ROMs (the lsi the original DEC microcode, the am4 an "M4" re-implementation). Both start from the vector 24/26, have one vectored interrupt request line (`irq_i[7]`, which is where the priority 7 of the debug
interrupt goes) and a 16 bit address with the I/O page; the T bit and `RTT` exist as on any LSI-11. They run the image of the vm3 unchanged.

| | am4 | lsi |
|-|-----|-----|
| testbench `sim_<cpu>_dbg` | 115 checks | 115 checks |
| co-simulation (5 scenarios) / loop (3 scenarios, line clock every 200 us) | pass / pass | pass / pass |
| QA7 target | `am4_mux_debug`, 85 MHz, WNS +0.258 ns, WHS +0.044 ns, 3130 LUTs, 6 block RAMs, ROM `mc.rom` | `lsi_mux_debug`, 75 MHz, WNS +1.008 ns, WHS +0.046 ns, 3703 LUTs, 5 block RAMs, ROM `all_22b.rom` |
| board: ID, image, halt/resume, RUN + STEP x120, GDB protocol test, soak (300 Ctrl-C, 200 breakpoints, 40 memory blocks) | all ok, 0 bad | all ok, 0 bad |
| speed | about as fast as the vm2 | slower (a co-simulation takes about 10 times longer than the am4's) |

Measured: both **push PSW, push PC, then read vectors 14 and 16**, the order of the vm2. The bus error check passes on both (they have a bus timeout, unlike the t11). The lsi reads address 4 twice during its power-up, before it
starts from the vector 24. **Neither needs the step retry**: with the retry disabled the step test passes on both (like the vm2 and the t11).

### The seven CPUs side by side (what was measured)

| | start | trap order (reads of vectors / pushes) | stalled step without the retry | bus timeout | board bitstream |
|-|-------|---------------------------------------|-------------------------------|-------------|-----------------|
| vm1 | address 0, PSW 340 | pushes, 14, 16 | no | yes | 50 MHz |
| vm2 | vector 0/2 | pushes, 14, 16 | no | yes | 95 MHz |
| vm3 | vector 24/26 (26 read first) | 16, pushes, 14 | **yes** | yes | 75 MHz |
| lsi | vector 24/26 | pushes, 14, 16 | no | yes | 75 MHz |
| am4 | vector 24/26 | pushes, 14, 16 | no | yes | 85 MHz |
| t11 | BSEL 5: PC = 0, PSW 340 | pushes, 14, 16 | no | **no** (every address is acknowledged) | 75 MHz |
| f11 | vector 24/26 (24 read first) | 14, 16, **then pushes** | **yes** | yes | 100 MHz |

The two CPUs that stall a step (vm3, f11) are the two with an MMU; whether that is the reason was not examined. The retry is harmless on the others and stays on for all.

(The last column is the clock of the first board run of each CPU. The best clocks with and without `wb_dbg` that were found afterwards are in the table of [board-qa7.md](board-qa7.md).)


## Watchpoints in free run (the debug interrupt)

A data comparator no longer needs the program to be stepped. In **free run** (`RESUME`, T = 0, the program at full speed) the module watches the cycles of the program; the **first** hit
of a data comparator raises the debug interrupt (the same request as `HALT`, priority 7, vector 0310) and the CPU stops at its next instruction boundary below priority 7 with reason `WATCH`,
`STATUS[15:8]` = the comparator and `HIT_ADDR` = the address of the cycle. `cpu11_gdb.py` uses `RESUME` for `c` when only data comparators are set and `RUN` when an **execution** comparator is set
(a `RUN` evaluates both). The RTL: `fr_v` / `fr_idx` / `fr_addr` hold the first hit; the entry through the debug vector reports `WATCH` when `fr_v` is set and `HALT` otherwise.

What decides which cycles count: the program's own cycles in the state "running" only, not those of the module, not the window and the vector reads, and **not the pushes of the debug interrupt itself**: hits are ignored from the
request until the entry has ended (a request pending: the CPU has not taken it yet; `entering`: the request was acknowledged and the CPU pushes its frame). A hit while a request is pending is ignored: the first hit wins. This
matters on the CPUs that acknowledge before they push (vm3, t11, am4, lsi; mutation tested), the `~dbg_irq_o` condition covers the vm2 whose pushes come before the acknowledge.

**Limits.**
- **The CPU must take the interrupt.** A program at priority 7 (inside an interrupt service routine, or one that never lowered the priority) runs on until it drops below 7, and a hit during that time is reported late. A host
  that debugs such a program uses `cpu11_gdb.py --watch-run` (every watchpoint evaluated by stepping, slow but exact). The same holds for `HALT` / Ctrl-C of a free run.
- **The stop is not at the store.** The CPU finishes the instruction and takes the interrupt at its own boundary; the PC is **after** the instruction that hit and **not necessarily the next one** (below). GDB reports a
  watchpoint after the access as well, so this fits, but a program that changes `R0` in the next instruction shows the changed value.
- **One hit per stop**: a second hit before the stop is lost (the first one is reported).
- Read comparators count instruction fetches (no fetch indicator), as before; execution comparators are not evaluated in free run.
- The interrupt of a stopped free run is taken with the program's PSW priority < 7; priority 6 line clock and the debug interrupt are arbitrated by the CPU.

**Latency measured in the testbench loop** (write watch on `MOV R2,@#3010`; the stop PC is the instruction boundary at which the CPU took the interrupt):

| | vm1 | vm2, t11, f11, am4, lsi | vm3 |
|-|-----|--------------------------|-----|
| instructions executed after the store | 0 | 1 | 2 |

On the boards (loop `INC R0; MOV R0,@#3000; BR`) the stop PC was 1014 on the vm1 (right after the store) and 1006 on the other six (after the `BR`): one instruction later, as in the simulation, the vm3 being the exception (two later in the
simulation).

**Tests.** `sim_<cpu>_dbg` (127 checks; 125 on the t11): a write watch stops with reason 5, comparator 0, `HIT_ADDR` 3010, the loop counted once more on the second stop; a read watch on a fetch (index 1);
a write watch on the frame of the interrupt followed by `HALT` stops with `HALT`, not `WATCH`. Co-simulation (`LoopTests.test_free_run_watchpoint_counts_every_iteration`, 12 stops with R0 +1 each) on all seven CPUs through the real
host software. Host: the translator chooses `RESUME` for a watchpoint, `RUN` for a breakpoint or with `--watch-run` (`test_cpu11_gdb.py`). Mutation check of the new logic on the vm2 testbench: 5 of 7 mutants caught, one (the pushes of the interrupt
counted) only on the CPUs that acknowledge first (vm3, t11, am4, lsi), one (a hit during a step) has no observable effect (the trace entry clears the request).

**Board.** `tools/board_dbg_test.py [--soak]` (attach, 10 Ctrl-C stops, 5 breakpoint stops, a free run watchpoint, memory, registers; the soak: 300 Ctrl-C, 200 breakpoint stops, **100 free run watchpoint stops with R0 + 1
each time**, 40 memory blocks) passed on **all seven CPUs** (bitstreams rebuilt with the new module): worst slack WNS / WHS in ns: vm1 +4.868 / +0.040, vm2 +0.130 / +0.032, vm3 +0.421 / +0.025, lsi +0.869 / +0.072, am4 +0.158 / +0.038, t11 +0.432 / +0.039, f11 +0.213 / +0.060, at the clocks of the earlier sections, no critical warning.

## The vm1 clock: 50 MHz was a first choice, 100 MHz works (2026-12-18)

`vm1_mux_debug` was the first vm1 target on this board and used 50 MHz (the original cpu11 project builds the vm1 at 125 MHz). Nothing measured 50 MHz as a limit,
so the clock was raised with the same SoC and debug module (QA7, Vivado 2023.2, strategy `Performance_ExplorePostRoutePhysOpt`):

| Clock | Target | WNS / WHS (ns) | Critical path | Result |
|-------|--------|----------------|---------------|--------|
| 50 MHz | `vm1_mux_debug` | +4.868 / +0.040 | | all board tests pass |
| **100 MHz** | `vm1_mux_debug_100` | **+0.367 / +0.036** (0 failing endpoints) | `cpu/wb_ios_reg` -> `dbg/sticky_a_reg` CE, 9.3 ns, 76 % routing | **board test and soak pass** (300 Ctrl-C stops, 200 breakpoint stops, 100 free run watch stops, 40 memory blocks: 0 bad) |
| 125 MHz | (removed) | -0.735 / +0.035 (110 failing) | `cpu/wb_adr_reg[15]` -> `dbg/wh0_v_reg` D, 8.6 ns | fails |
| 125 MHz, strategy of the 100 MHz targets | (removed) | -0.495 / +0.071 (99 failing) | `dbg/cmp_ctrl_reg` -> `dbg/wh0_v_reg` D | fails |

**The speed scales with the clock.** The demo loop (`inc r0`, a few instructions) was measured on the board through the debug interface: stop, read R0, run for a fixed time, stop,
read R0 again (two durations, so the stop latency cancels; short runs, because R0 is 16 bits wide): **1,000,000 iterations/s at 50 MHz, 1,999,000 at 100 MHz**, so the vm1 runs clock for clock
(50 clocks per iteration), nothing in the SoC slows it down.

**What limits the clock is the debug module, not the vm1.** The failing and the tightest paths are all in `wb_dbg`: the address comparators (`wh0_v`: the write-hit flag of
comparator 0, fed from the CPU's `wb_adr` and the comparator registers) and the `sticky_a` enable. The original project, which has no debug module, met 125 MHz. The ceiling with the
current RTL is about 105 MHz (9.3 ns path); 125 MHz would need the comparator path pipelined (one more clock of latency in the hit detection, which changes the stop position and so needs the
simulation and the board regression again). Not done.

**vm1 at 125 MHz without the debug module** (target `vm1_mux`, the vm1 test program as image: flag `image_vm1`, new in `wb_soc.core`; the clock of the original cpu11 project):
WNS +0.054 ns, WHS +0.060 ns (+0.041 / +0.071 ns after the panel memory record of 2026-12-19), 0 failing endpoints, no critical warning; the critical path is inside the vm1 (`mj_reg`). The margin is thin. On the QA7 board `tools/board_link_test.py` passes
(echo of 20000 random bytes, warm and power reset over the link, the PI program with 30 and with 200 digits). This confirms that the limit above is the debug module.

Not rebuilt at the new clock when this section was written: the other CPUs (they kept the clocks of the earlier sections). The clocks of all seven CPUs with and without `wb_dbg` were explored afterwards, see the table of [board-qa7.md](board-qa7.md).

## Summary

| Question | Answer |
|----------|--------|
| What | the debug module `wb_dbg`: transport frames on mux channel 4 (sections 2), a register window (3), the mechanism (4: stop through the CPU's own debug path, step, run by step-and-compare, free run with the debug interrupt), parameters (5) |
| Where it runs | all seven CPUs on the QA7, the DE0 and the Tang Nano 20K; with the PSRAM on the Nano 9K only on the CPUs that fit ([psram.md](psram.md)) |
| What it costs | clock on the QA7 for the vm1 (125 to 100 MHz) and the f11 (115 to 110 MHz): the failing paths are the comparators; about 3800 LUTs and 4 block RAMs on the vm1 QA7 target |
| Not done | the MMU, runs of hours |
