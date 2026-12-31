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
The program sits at `LOAD + 0344 - length`, directly below the loader, and may be at most **214 bytes** (even; 226 without the
restore stub below).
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

(vm3, f11: loader at 077744.) All seven images have run in simulation (the vm3, lsi, am4, f11 through the vector 24); vm2, vm3 and am4 also on the QA7 board. The t11 starts like the vm1 (`JMP` at address 0 with BSEL = 5, `start_i` = 5). The images are `lib/soc/tst/boot_<cpu>.mem`, made by `tools/boot_loader.py mem` (the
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
| the program | a 12 byte **restore stub**, then the user code; ends exactly at `LOAD + 0343`, just below the loader |
| the first 6 bytes of the loader | they land on the start of the loader and restore what the program overwrote |
| `0373` | the pointer now points to the low byte of the final `BR` |
| branch offset | replaces the `BR` offset so that it jumps to the first program byte |

**The loader is not reusable after a load, and the stub fixes that.** The pointer operand of `MOV #n,R2` stays at 0375 and the
final `BR` stays pointed at the program, so a second start would store the leader bytes over the loader's own `BR` and
its CSR address and never find the reader (the first board test passed, the repeated ones failed, which is how this was
found). The tape's program therefore starts with `MOV #0352,@#xx7752` and `MOV #000765,@#xx7774`, which put both back;
the user code follows the stub at the address `LOAD + 0344 - length` (the stub does not change it). A reset can then
load again, any number of times and with different tapes. `boot_loader.py tape --no-restore` leaves the stub out.

`tools/boot_loader.py tape code.bin --mem-kb 16 -o tape` makes such a tape from a binary; it prints the address the
code must be assembled for (it depends on the length). `lib/soc/tst/boot_test.s` is a small example.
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

With the **read-ahead FIFO** (`wb_pc11r` `FIFO_AW > 0`, [bootrom.md](bootrom.md)) the device asks for batches of tokens and the CPU takes its bytes from a FIFO, which brings a load of 10 KB from 9.4 s to 0.65 s;
the token `02` then means "rewind the tape" (sent after every reset), and the host answers the tokens before it first.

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

## T-11: restart after a reset can deadlock (also seen on the board)

**Fixed in `t11_wb`** (cpu11 repository, `t11/hdl/wbc/rtl/t11_wb.v`, not yet committed there): DCLO aborts the Wishbone cycle at once
(`wbm_cyc_o` is negated) and the core is restarted cold; RAS/CAS are not looked at, since there is no DRAM to refresh. The deadlock
(the core waits for a CAS that it does not issue while BCLR is asserted) is caught by a supervisor: if BCLR is not cleared within
`RESTART_CLKS` (2048) clocks after DCLO, another 8-clock DCLO is given. Pin-level scan: 0 of 40 DCLO phases stuck with the original
test program (14 of 40 before) and 0 of 30 with `BR .` (18 of 30 before); `sim_t11` is identical to the old SoC; `sim_boot_t11` passes two
loads with both the WAIT and the `BR .` tapes. On the board (`t11_boot`, `BR .` tape) 52 of 52 resets loaded the tape. The text below describes the cause that was found before the fix.


The pin-level T-11 model can **deadlock in its start sequence when a DCLO catches the CPU in a spinning loop**: the chip
issues no CAS (data strobe) while its BCLR output is asserted, and after such a restart BCLR is never cleared. It depends
on the phase in which DCLO arrives: in the pin-level test bench a `BR .` loop deadlocks, `WAIT` and some other loops restart
fine (the original T-11 test program restarts too). The bootstrap test therefore uses a variant of the test program that ends
in `WAIT`, which has no bus activity when the reset comes (`boot_test_wait.s`, tape `boot_test_wait.tape`); with the
`BR .` ending the second load of the t11 never starts. This is a property of the model, the adapter and the SoC are not
involved (the same happens without them); nothing was done to the CPU.

The cause, from the pin-level test bench: a DCLO that arrives **while the T-11 is in a bus cycle** deadlocks its start sequence (the
microcode issues a bus cycle before it clears BCLR, and the core issues no CAS while BCLR is asserted); one that arrives while the CPU
executes internally restarts it. Scanning the DCLO arrival time against a `BR .` loop (a bus cycle every 12 clocks) gave 6 stuck
phases out of every 12. On the QA7 board: 7 of 12 resets failed with the `BR .`-ending boot test program, none with the
`WAIT`-ending one (a CPU that waits makes no bus cycles), and about one reset in ten with the t11 test program (`tools/board_link_test.py
--program t11` repeats a reset and reports the attempts). A user of the t11 board sees a dead CPU after a reset that is cured by another
reset. A fix would apply DCLO only while the CPU's bus is idle (the wrapper `t11_wb` has no output for that yet); it is not done.

## Verification

| Test | Result |
|------|--------|
| `wb_pc11r`, `--target=sim yshestakov:wb:wb_pc11r` | 36 checks, 0 errors; four deliberate breakages are caught |
| tape format, byte-level model in `tools/boot_loader.py`, `tools/test_boot_loader.py` | 7 tests: 16 and 32 KB, code of 2, 44 and 214 bytes: the final branch lands on the stub, the code is at the right address, the stub leaves the loader as it was, without it the loader is damaged, the limits, the images |
| vm2 SoC, `--target=sim_boot_vm2 yshestakov:wb:wb_soc` | 9 checks, 0 errors: the image starts the loader at 037744, the loader pulls the 69 byte tape over channel 1 (**69 request tokens, one per byte**), the loaded program prints `LOADED`, CR LF and `@`; then the PDP-11 is reset over the link (`ESC FE`) and the same happens a **second time**; no drops, no framing errors. With the old tape (no stub) the second load fails |
| vm1 SoC, `--target=sim_boot_vm1` | the same two loads, see [verification.md](verification.md) |
| vm3 SoC, `--target=sim_boot_vm3` | the same two loads in the 32 KB layout (loader at 077744, tape `boot_test32.tape` for that layout): 9 checks, 0 errors |
| t11 SoC, `--target=sim_boot_t11` | the same two loads (JMP at 0, BSEL 5): 9 checks, 0 errors. The tape is `boot_test_wait.tape`, see below |
| am4 SoC, `--target=sim_boot_am4` | the same two loads, started through the vector 24: 9 checks, 0 errors |
| f11 SoC, `--target=sim_boot_f11` | the same two loads in the 32 KB layout: 9 checks, 0 errors |
| lsi SoC, `--target=sim_boot_lsi` | the same two loads; the lsi starts through the vector 24 (boot mode 11): 9 checks, 0 errors |
| QA7 board, `vm3_boot` and `am4_boot` | the same board test: 10 loads in a row and two tapes alternating on each (vm3 in the 32 KB layout) |
| QA7 board, `vm2_boot` | `tools/board_boot_test.py`: 10 loads in a row pass; a second program, then the first, then the second again, all on the same loader |
| Python tape service, `tools/test_cpu11_mux.py` | 5 tests: one byte per token, several at once, escape bytes, end of tape, `SIGHUP` rewind and reload |

On the board: the target `vm2_boot` of [board-qa7.md](board-qa7.md) was loaded and `tools/board_boot_test.py` passes (see the table above).

Not tested: the f11 and t11 on hardware, programs near the 214 byte limit on hardware or in simulation, a DEC absolute loader, `.lda` files.

## Summary

| Question | Answer |
|----------|--------|
| What | the classic PDP-11 bootstrap loader at the top of the RAM reads a tape from the PC11 reader at 177550 (`wb_pc11r`, channel 1 of the link; the host script serves the tape) and starts the program on it; start conventions and the tape format are above |
| Superseded for new targets | by the boot ROM [bootrom.md](bootrom.md): an absolute (`.lda`) loader that does not modify itself, so it also loads a RAM that is empty at the start (DDR3, SDRAM, PSRAM) |
| Known problem | the T-11 can deadlock after a reset that catches it in a bus cycle: fixed by a supervised cold restart in `t11_wb` (52 of 52 resets of `t11_boot`) |
