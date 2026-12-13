# Bootstrap loader and the paper tape reader

The PDP-11 side of loading programs: the classic
[PDP-11 Bootstrap Loader](https://gunkies.org/wiki/PDP-11_Bootstrap_Loader) sits at the top of the RAM, reads a
tape from the **PC11 high-speed reader at 177550** and starts the program on it. The reader is
[`wb_pc11r`](#the-reader-wb_pc11r), channel 1 of the [multiplexed link](uart-mux.md); the host script serves the tape
from a file.

```mermaid
flowchart LR
    FILE["tape file<br/>(.lda or a bootstrap tape)"] --> TOOL["cpu11_mux.py run --lda FILE"]
    TOOL <-- "channel 1<br/>serial link" --> MUX["wb_uart_mux"]
    MUX <--> RDR["wb_pc11r<br/>PRS 177550, PRB 177552"]
    RDR <-- "Wishbone" --> CPU["PDP-11 CPU"]
    BOOT["RAM: bootstrap loader<br/>at the top of memory"] --> CPU
```

## Memory layout

The loader is 14 words (28 bytes) at the top of the RAM, the loaded program goes just below it.

| RAM | Loader (`START`) | Buffer start (`LOAD`) | Used by |
|-----|------------------|-----------------------|---------|
| 16 KB (0..037777) | **037744** .. 037777 | 037400 | vm1, vm2, lsi, am4, t11 |
| 32 KB (0..077777) | **077744** .. 077777 | 077400 | vm3, f11 (the board RAM of those) |

The loader's last word holds the reader CSR address: **177550** here (the page also lists 177560, the console reader).
The program sits at `LOAD + 0344 - length`, directly below the loader, and may be at most **226 bytes** (even).
Larger programs are loaded in two steps: first a bigger loader, usually the DEC Absolute Loader, which then reads
`.lda` files (below).

## Start conventions

All RAM images have the loader at the top and make the CPU start it. How the CPU takes its start address differs;
the generated images follow what the working test images of cpu11 (`xen/tst/*.mem`) already do for each CPU:

| CPU | Image content | Why |
|-----|---------------|-----|
| vm1 | `000137 037744` at address 0 (`JMP @#037744`) | the vm1 executes the instruction at the start address, 0 |
| t11 | `000137 037744` at address 0 | same, BSEL start address 0 |
| vm2 | PC = 037744, PSW = 000340 at words 0 and 1 | the vm2 reads PC and PSW from the start address |
| vm3, lsi, am4, f11 | the same pair at 0 **and** at 024/026 | these start through the vector 24 in boot mode "load vector 24"; the pair at 0 covers a start from 0 |

(vm3, f11: loader at 077744.) Only **vm1 and vm2** have been run so far; the other five images are generated from the
same rules but untested. The images are `lib/soc/tst/boot_<cpu>.mem`, made by `tools/boot_loader.py mem` (the
script `lib/soc/tst/build_boot_test.py` makes all of them). The earlier PI calculation images (`vm1.mem`, `vm2.mem`)
stay for the regression runs.

## The tape format of the loader

The loader modifies itself: its `MOV #n,R2` holds the pointer, every byte is stored at `LOAD + R2` and the operand is
incremented. So the tape is:

```mermaid
flowchart LR
    A["leader<br/>0351 bytes"] --> B["offset N<br/>1 byte"] --> C["program<br/>L bytes, even"] --> D["first 6 bytes<br/>of the loader"] --> E["0373"] --> F["branch offset<br/>1 byte"]
```

| Part | What it does |
|------|--------------|
| leader (0351, any number) | each one stores 0351 into the pointer, which becomes 0352 again, so the loader waits |
| `N = 0343 - L` | stored into the pointer: the next byte goes to `LOAD + N + 1` |
| the program | ends exactly at `LOAD + 0343`, just below the loader |
| the first 6 bytes of the loader | they land on the start of the loader and restore what the program overwrote |
| `0373` | the pointer now points to the low byte of the final `BR` |
| branch offset | replaces the `BR` offset so that it jumps to the first program byte |

`tools/boot_loader.py tape code.bin --mem-kb 16 -o tape` makes such a tape from a binary; it prints the address the
program must be assembled for (it depends on the length). `lib/soc/tst/boot_test.s` is a small example.
The script was cross-checked with a byte-level model of the loader and with the Verilog simulation below.

## The reader (`wb_pc11r`)

| Register | Address | Bits |
|----------|---------|------|
| PRS | 177550 | 11 busy, 7 done, 6 interrupt enable (stored only: **no interrupt is raised yet**), 0 reader enable (write); error (15) is always 0 |
| PRB | 177552 | the byte read; reading it clears done |

Writing PRS with bit 0 set starts a read (ignored while busy) and clears done. This is what `INC @PRS` of the loader does.

**Pull protocol on channel 1.** The link drops bytes when a FIFO is full, so the host must never send a tape byte
nobody asked for. When software starts a read and no byte is waiting, the device sends one **request token** (the byte
`01`) to the host; the host answers with **one** tape byte; the device then sets done.
At the end of the tape the host stops answering and the reader stays busy, like a reader without tape.

```mermaid
sequenceDiagram
    participant S as PDP-11 loader
    participant R as wb_pc11r
    participant M as wb_uart_mux
    participant H as cpu11_mux.py
    S->>R: INC @PRS (start)
    R->>M: request token 01 (channel 1)
    M->>H: ESC 81, 01
    H->>M: next tape byte (channel 1)
    M->>R: byte
    R-->>S: PRS done, PRB = byte
    S->>R: MOVB PRB (clears done)
    Note over S,H: one round trip per byte
```

Speed: one USB round trip per byte (about a millisecond, an estimate that has not been measured), so some hundreds of bytes per second.

## Host side

```sh
# make a bootstrap tape of a program and serve it
python3 tools/boot_loader.py tape prog.bin --mem-kb 16 -o prog.tape
.venv/bin/python tools/cpu11_mux.py run /dev/ttyUSB0 --link-dir /tmp/cpu11 --pidfile /tmp/cpu11.pid --lda prog.tape
kill -HUP $(cat /tmp/cpu11.pid)         # reload the file and rewind, for the next load
kill -USR1 $(cat /tmp/cpu11.pid)        # warm reset: the PDP-11 starts the loader again
```

With `--lda FILE` channel 1 is served by the script (it is no longer a PTY). Any file can be served; the name
`--lda` is for the DEC absolute loader format (`.lda`), which a **DEC Absolute Loader program on the PDP-11** has
to interpret. That loader is not part of this repository: the bootstrap loader reads it (if it fits, or a bigger loader
reads it), then the absolute loader reads the `.lda` file from the same reader. Writing a small absolute loader is
a possible next step.

## Verification

| Test | Result |
|------|--------|
| `wb_pc11r`, `--target=sim yshestakov:wb:wb_pc11r` | 36 checks, 0 errors; four deliberate breakages are caught |
| tape format, byte-level model in `tools/boot_loader.py` | 16 and 32 KB, programs of 2, 100 and 226 bytes: the final branch lands on the first program byte, the loader start is restored |
| vm2 SoC, `--target=sim_boot_vm2 yshestakov:wb:wb_soc` | 6 checks, 0 errors: the image starts the loader at 037744, the loader pulls the 57 byte tape over channel 1 (**57 request tokens, one per byte**), the loaded program prints `LOADED`, CR LF and `@`; no drops, no framing errors |
| vm1 SoC, `--target=sim_boot_vm1` | see [verification.md](verification.md) |
| Python tape service, `tools/test_cpu11_mux.py` | 5 tests: one byte per token, several at once, escape bytes, end of tape, `SIGHUP` rewind and reload |

Not tested: real hardware, the other five CPUs, programs near the 226 byte limit in simulation, a DEC absolute loader.
