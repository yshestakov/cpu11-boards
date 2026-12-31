# GDB remote debugging, the host side (stage 1)

Stage 1 of [gdb-plan.md](gdb-plan.md): everything on the host that needs no hardware. When this stage was written the debug module itself (`wb_dbg`, specified in
[wb-dbg.md](wb-dbg.md)) did not exist; its place is taken by a Python model, so the server, the client and the link are tested and
can be tried with `--demo`. **The module was built in the later stages and runs on all seven CPUs ([wb-dbg.md](wb-dbg.md)); the model stays as the test double and for `--demo`.**

```mermaid
flowchart LR
    CL["cpu11_dbg.py<br/>light client (REPL)"] -- "RSP / TCP" --> SRV
    GDB["gdb-multiarch<br/>(see below)"] -. "RSP / TCP" .-> SRV
    subgraph SRV_["cpu11_gdb.py"]
        SRV["GdbServer<br/>acks, resend, Ctrl-C"] --> TR["Translator<br/>packets to module operations"]
    end
    TR --> LK["dbg_link.py<br/>frames, retry, drain"]
    LK -- "mux channel 4<br/>(stage 3)" --> HW["wb_dbg in the FPGA<br/>(stage 2)"]
    LK -- "socket pair" --> MD["dbg_model.py<br/>module + tiny CPU"]
```

## Files

| File | Content |
|------|---------|
| `tools/rsp.py` | RSP framing: `$data#cs`, escaping, run-length decoding, ack/nack, the interrupt byte; pure code |
| `tools/dbg_link.py` | the transport of the module (`wb-dbg.md`, section 2): frames, the register and memory commands, retry, drain, the register numbers |
| `tools/dbg_model.py` | the module and a tiny CPU in Python (a dozen instructions), with fault injection on the link |
| `tools/cpu11_gdb.py` | the RSP server and the translator, `target.xml` |
| `tools/rsp_client.py` | the RSP client library (acks, resend, stop replies) |
| `tools/cpu11_dbg.py` | the light command line client |
| `tools/test_rsp.py`, `test_dbg_link.py`, `test_cpu11_gdb.py`, `test_cpu11_dbg.py` | 67 tests |

## Try it without hardware

```sh
.venv/bin/python tools/cpu11_gdb.py --demo --listen 127.0.0.1:3333 &    # the model runs a small loop
.venv/bin/python tools/cpu11_dbg.py 127.0.0.1:3333
(pdp11) regs
(pdp11) step 3
(pdp11) x 1000 6
(pdp11) watch 2000
(pdp11) cont
stopped (signal 5), write watchpoint at 002000
```

Numbers are octal (`0x` for hex). With a board (after stages 2 and 3): `cpu11_gdb.py --dev /tmp/cpu11/ch4`, the PTY of mux channel 4.

## What the server does

| Packet | Behaviour |
|--------|-----------|
| `qSupported` | `PacketSize=1000;qXfer:features:read+;hwbreak+` |
| `qXfer:features:read:target.xml:off,len` | the description, architecture `pdp11`, registers `r0`..`r5`, `sp`, `pc`, `ps` (16 bit), in chunks |
| `?` | the last stop reply (`S05` after attaching) |
| `g` / `G` | R0..R5, SP, PC, PSW, 36 hex digits, low byte first; `G` with another length is `E01` |
| `m` / `M` | the 16 bit addresses of the program, 64 byte requests to the module; the I/O page 160000..177777 (physical 17760000..) is refused with `E05` unless `--allow-io`; past 64 KB `E01`; an address nothing answers `E02` |
| `c [addr]`, `s [addr]` | `s` steps; `c` runs with `RESUME`, or with `RUN` (step and compare) when a hardware breakpoint is set; the server watches for `0x03` while the target runs |
| `Z1`..`Z4`, `z1`..`z4` | a comparator each (4 in all): `E06` when none is free, `E01` for a length that is not a power of two up to 32, an unaligned address, or a `z` that matches nothing |
| `D` | detach: resume the program, close |
| everything else, including `Z0` | the empty packet `$#00` (GDB then writes `BPT` itself, which the module supports) |

Stop replies: `S05` (step, `BPT`, breakpoint), `S02` (Ctrl-C), `T05watch:ADDR;`, `T05rwatch:ADDR;`, `T05awatch:ADDR;` (a data comparator),
`T05hwbreak:;` (only to a client that sent `hwbreak+`).

Errors: `E01` bad request, `E02` bus error, `E03` the CPU is not stopped, `E04` no answer from the module or the CPU, `E05` I/O page
without `--allow-io`, `E06` no free comparator.

## The GDB question (decision 6): what a real GDB does

A test (`RealGdbSmokeTest`) runs `gdb-multiarch` against the server: it sends `qSupported`, fetches the **whole `target.xml`**, parses it,
and its only complaint is `Target description specified unknown architecture "pdp11"`. That is exactly the gap a PDP-11 port of GDB (C1)
would fill; the register layout and the stop replies are already what such a port would use. Until then the light client is the tool.

## Tests and what was checked

`.venv/bin/python -m unittest tools/test_rsp.py tools/test_dbg_link.py tools/test_cpu11_gdb.py tools/test_cpu11_dbg.py`: framing (known packets,
escaping, run length, cut and merged streams, bad checksums), the link codec and the link against the model with lost and damaged responses and
late responses, the server end to end (attach, registers, memory, step, software and hardware breakpoints, watchpoints of the three kinds, a full
comparator set, Ctrl-C, a request while the target runs, detach, nack and resend, the empty replies) and the client.
**A mutation check** broke the code 24 ways (checksum, escaping, the interrupt byte, retries, draining, comparator limits, register order, stop
replies, the I/O page, resend and others): 24 of 24 are caught, after two gaps it found were closed (stale bytes on the link, and comparators left over
from an earlier session). One mutation (the order of the register writes of `G`) has no visible effect and was dropped.

## Against the RTL (stage 3a)

`tools/test_dbg_cosim.py` runs this software (`DebugLink`, `Translator`, `GdbServer`, `RspClient`) against the real `wb_dbg` and the vm2 core in a
simulation (`tools/dbg_cosim.py` steps `sim_vm2_dbg_cosim` and gives the link a file descriptor). Five scenarios: registers and memory at the `BPT`,
step and free run to the next `BPT`, a hardware breakpoint (and a `000003` operand that is not a `BPT`), a write watchpoint, Ctrl-C of a RUN. They pass.
The module reports 4 comparators in `ID`, the translator takes that number. `c` uses `RUN` (single stepping with compare) when an execution comparator (a hardware breakpoint) is set, and the full speed
`RESUME` when only watchpoints are set: a hit raises the debug interrupt and stops the CPU (wb-dbg.md, "Watchpoints in free run"). `--watch-run` forces stepping for a program that runs at priority 7 and cannot take the interrupt.
The attach and Ctrl-C use the same interrupt; `tools/board_dbg_test.py` is the test on a board.

## What stage 1 does not do

- there is no RTL: the model's tiny CPU stands in for a PDP-11 and for the module's mechanism; nothing here says that `wb_dbg` will work on any of
  the seven CPUs (stage 2 and stage 4 show that);
- `cpu11_dbg.py disasm` needs `pdp11-aout-objdump` (not installed on this machine, it is in the docker image);
- a connection that ends while the target runs leaves it running.

## Summary

The host side of the GDB work: the RSP server `tools/cpu11_gdb.py`, the light client `tools/cpu11_dbg.py`, the link `dbg_link.py` and a Python model of the debug module for the tests and for `--demo`. It was written before the module existed and now runs against the real module on all seven CPUs ([wb-dbg.md](wb-dbg.md)); the model stays as the test double.
