# `wb_dbg`: the debug module, transport and registers (specification, stage 0)

Status: **specification; stage 2 (`lib/wb_dbg/rtl/wb_dbg.v`) implements the parts marked below on the vm2, simulated with the real core. Comparators, RUN, HALT/Ctrl-C and `TRAP_PUSH_FIRST = 0` are not built yet.**
the Python model in the tests) and the future RTL. The design and the decisions are in [gdb-plan.md](gdb-plan.md); this document fixes
the details the plan leaves open. Everything marked **to be refined in simulation** may change when the RTL meets the CPUs; the
**transport frames and the register map** are meant to stay.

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
| 100 | the **parked loop**: the word `000777` (`BR .`) |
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

`lib/wb_dbg/rtl/wb_dbg.v`, inserted in `wb_soc` by the parameter `DEBUG = 1` (ports `dbg_rx_*`, `dbg_tx_*`; no mux channel yet).
Test: `fusesoc run --target=sim_vm2_dbg yshestakov:wb:wb_soc` (testbench `lib/soc/tb/wb_soc_dbg_tb.v`, program `lib/soc/tst/dbg_vm2.mem`),
64 checks, 8 s. The testbench is a host that speaks the frames; it drives the real vm2 core.

| Built | Not built (later stages) |
|-------|--------------------------|
| frames, `ID`, `READ_REG`, `WRITE_REG`, `READ_MEM`, `WRITE_MEM`, status codes, idle resync | comparators and registers 0x10..0x20, `RUN` |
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
