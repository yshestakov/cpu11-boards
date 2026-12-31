# Verification

How each block was checked, how to repeat it and what the checks do not cover. Everything runs in
Icarus Verilog through FuseSoC (`--target=...`), except the Python tests.

## Methods

**Lock-step comparison** for the ports of existing blocks (`wb_rst`, `wb_uart`, `wb_vic`): the test bench
instantiates the port and the original from cpu11 (`1801bm1:cpu11:wbc_lib`), drives both with the same
stimulus and compares *all outputs every clock* with `!==` (so `X` differences count too).

```mermaid
flowchart LR
    STIM["stimulus<br/>directed or random"] --> NEW["port<br/>(wb_*)"]
    STIM --> REF["original<br/>(wbc_*)"]
    NEW --> CMP{"outputs equal<br/>every clock?"}
    REF --> CMP
    CMP --> RES["errors counter<br/>PASS / FAIL"]
```

**Mutation checks**: after a test passes, the block is broken on a temporary copy (a threshold, a bit, a
command code, a counter) and the test must fail. This found two vacuous checks (a resync that was not
observable, stale bytes that a PTY had flushed) which were fixed. The mutated copies are not kept in the repository.

**Counts, not only equality**: tests count the events they exercise (resets, received bytes, interrupts,
drops) and fail if there are too few, so a test cannot pass by doing nothing.

**Cross checks across languages**: the Verilog stress test of the multiplexer dumps the bytes on the wire and
the per-channel data it expected; the Python decoder must recover exactly those data.

## Commands and results

| Block | Command | Result recorded |
|-------|---------|-----------------|
| `wb_rst` | `--target=sim yshestakov:wb:wb_rst` | 488994 clock comparisons with the original, 0 errors; 3 power resets and 4 warm resets exercised; 13 directed supervisor checks pass |
| `wb_uart` | `--target=sim yshestakov:wb:wb_uart` | 18842 comparisons, 0 errors; 11 bytes sent and received over 6 frame formats, test mode, break, disabled transmitter, reset |
| `wb_uart_vc` | `--target=sim_vc yshestakov:wb:wb_uart` | 27 checks, 0 errors: registers equal to `wb_uart`, pacing exactly 1000 clocks per character at the test baud, stall, overrun, interrupts, loopback |
| `wb_vic` | `--target=sim yshestakov:wb:wb_vic` | 240016 comparisons, 0 errors, N = 2 and N = 5 with random requests, abandoned cycles and resets |
| `wb_uart_mux` | `--target=sim yshestakov:wb:wb_uart_mux` | 51 checks, 0 errors: framing, commands, drops both ways, framing error, resync, 420 random bytes both ways without a drop |
| `wb_sdio` | `--target=sim`, `sim_cap`, `sim_copy`, `sim_async_s`, `sim_async_f`, `sim_copy_async_s`, `sim_copy_async_f` of `yshestakov:wb:wb_sdio` | the register path, the CSR and `ERR`, the interrupt (`strand`), `BSWAP`, multi-block, 4-bit; the SD clock counted (`wb_sdio_cap_tb`); the copy engine (`wb_sdcopy_tb`); the async clock domain with a slower and a faster controller clock; 0 errors |
| `wb_arb` | `--target=sim_arb yshestakov:wb:wb_common` | the arbiter of `wb_soc`: 7 mutations caught |
| `wb_sdsrv` | `--target=sim` and `sim_async_s|f` of `yshestakov:wb:wb_sdsrv` | 4677 frames, 0 errors; `tools/test_sdsrv.py` |
| `wb_ddr3_cc` | `--target=sim_cc yshestakov:wb:wb_ddr3 --WBP=<ps>` (xsim of the MIG model) | PASS at 7 SoC clock periods, 4 mutations caught |
| `wb_sdram_sdc`, `wb_sdram_sdc_cc` | `--target=sim`, `--target=sim_cc yshestakov:wb:wb_sdram_sdc` (the Micron model) | random accesses, byte writes, aborted requests, refresh; `_cc` with four SoC clocks that are no ratio of the 100 MHz of the controller, 0 errors; 2 mutations caught |
| `wb_psram`, `wb_spiflash`, `wb_dbg` | `--target=sim` of each core | see [psram.md](psram.md), [spiflash.md](spiflash.md) (74 commands, 10 of 13 mutations caught), [wb-dbg.md](wb-dbg.md) |
| Python tools | `.venv/bin/python -m unittest tools/test_cpu11_mux.py` | 24 tests (22 without the Verilog dumps): codec, bridge, pid file, tape service (`--lda`), the board boot test script |
| `wb_soc` (vm2) | `--target=sim_vm2 yshestakov:wb:wb_soc` | the 40 console lines are identical to the old `wbc_vm2` SoC (`wbc_lib --target=cpu_vm2`); both then wait for a key until the 5 ms limit. Repeated after `MUX` was added: the same 40 lines, `Time limit reached` at the end |
| regression after the display register parameters of `wb_soc` | `sim_vm1`, `sim_vm2`, `sim_lsi` | all three still print the same console lines as the old SoCs (55, 41 and 41 lines) |
| regression after `wb_arb` became a module of `wb_soc` (2026-12-29) | `sim_vm2`, `sim_vm1`, `sim_lsi` (3 at a time, 8 to 30 minutes; the vm1 run is stopped by hand after its output: it waits for the time limit) | the console text is the same as before: vm2 40 `tty:` lines (`**Press zero to start PI calculation..**`), lsi 40, vm1 54 (`**VM1 cpu, 16K**`, the PI prompt); lsi and vm1 compared line by line with the same targets built from the commit before the refactor (`52135c0`): identical. The counts of 41 and 55 above are one more than these `tty:` counts of the log (the same on the old commit), a different way of counting. `DMA = 0` in these targets: the arbiter itself is tested by `wb_arb_tb` and `wb_sdcopy_tb`, and `DMA = 1` runs on the boards (`sdcopy`, `sdcpuload`, `SD.SYS` `SDCPY`) |
| `wb_soc` (t11) | `--target=sim_t11 yshestakov:wb:wb_soc` | the 54 console lines (`Interrupt test...`, `T-11 started, echo test...`, the stop mark) are identical to the old `wbc_t11` SoC (`wbc_lib --target=cpu_t11`, timer tick 200 us): exercises the coded-priority conversion, the internal-vector timer, IREQ/IVEC and the unmapped-address acknowledge |
| DE0 top (vm2, 100 MHz, stand-in PLL), pins as a user sees them | `fusesoc run --target=sim_vm2 yshestakov:boards:de0` | 18 checks, 0 errors; 4 of 4 mutations of `de0_top.v` caught; **not compiled by Quartus, not on a board** |
| virtual panel in the SoC, vm2 | `--target=sim_vm2_panel yshestakov:wb:wb_soc` | 16 checks, 0 errors: INFO (8 LEDs, 6 keys, vm2, 100 MHz, qa7), LED nibbles, virtual key 0 resets the SoC and is reported, release reported |
| bootstrap loader, t11 | `--target=sim_boot_t11 yshestakov:wb:wb_soc` | two loads, 9 checks, 0 errors, with the WAIT-ending tape; with the `BR .` ending the second load deadlocks in the T-11 model (see [bootloader.md](bootloader.md)) |
| bootstrap loader, vm3 and am4, QA7 board | `tools/board_boot_test.py` | 10 loads in a row and two tapes alternating on each, see [board-qa7.md](board-qa7.md) |
| `wb_soc` (am4) | `--target=sim_am4 yshestakov:wb:wb_soc` | the 55 console lines are identical to the old `wbc_am4` SoC (`wbc_lib --target=cpu_am4`), microcode ROM `mc.rom` |
| `wb_soc` (f11) | `--target=sim_f11 yshestakov:wb:wb_soc` | the 41 console lines are identical to the old `wbc_f11` SoC (`wbc_lib --target=cpu_f11`), 32 KB RAM, ROMs `000.rom`, `001.rom`, `002.rom` |
| bootstrap loader, am4 and f11 | `--target=sim_boot_am4`, `--target=sim_boot_f11` | the same two loads each (f11 in the 32 KB layout): 9 checks, 0 errors |
| `wb_soc` (vm3) | `--target=sim_vm3 yshestakov:wb:wb_soc` | the 41 console lines are identical to the old `wbc_vm3` SoC (`wbc_lib --target=cpu_vm3`), 32 KB RAM |
| bootstrap loader, vm3 | `--target=sim_boot_vm3 yshestakov:wb:wb_soc` | two loads in the 32 KB layout, started through the vector 24: 9 checks, 0 errors |
| `wb_soc` (lsi) | `--target=sim_lsi yshestakov:wb:wb_soc` | the 41 console lines are identical to the old `wbc_lsi` SoC (`wbc_lib --target=cpu_lsi`), with the microcode ROM `all_22b.rom` of the lsi core |
| bootstrap loader, lsi | `--target=sim_boot_lsi yshestakov:wb:wb_soc` | the same two loads, started through the vector 24 (boot mode 11): 9 checks, 0 errors |
| `wb_soc` (vm1) | `--target=sim_vm1 yshestakov:wb:wb_soc` | the 55 console lines are identical to the old `wbc_vm1` SoC (`wbc_lib --target=cpu_vm1`): the banner `VM1 cpu, 16K` and the PI prompt. Includes the CPU register block through the slave port of the adapter |
| `wb_pc11r` | `--target=sim yshestakov:wb:wb_pc11r` | 36 checks, 0 errors; four deliberate breakages caught |
| bootstrap loader, vm2 | `--target=sim_boot_vm2 yshestakov:wb:wb_soc` | 9 checks, 0 errors: loader image, 69 request tokens for the 69 byte tape over channel 1, the loaded program prints `LOADED` and `@`; reset over the link and the **same load a second time**. With the old tape (no restore stub) the second load fails (watchdog), as it did on the board |
| bootstrap loader, vm1 | `--target=sim_boot_vm1 yshestakov:wb:wb_soc` | the same two loads, with `JMP @#037744` at address 0 as the start: 9 checks, 0 errors |
| bootstrap loader, QA7 board | `tools/board_boot_test.py` | 10 loads in a row, then two different tapes alternating, see [board-qa7.md](board-qa7.md) |
| QA7 board, f11 and t11 | `board_link_test.py` (`--program t11`), `board_boot_test.py` | f11: link test, 1 MB echo, 100 digits of PI, loader loads (first, 10 in a row, alternating tapes) all passed; t11: link check passed (a reset repeated up to 6 times, mostly 1 attempt), loader loads with the WAIT tape passed, with the BR . tape 7 of 12 resets failed (the model quirk) |
| `tools/boot_loader.py` | `python3 -m unittest tools/test_boot_loader.py` | 7 tests: the listing, the byte-level model, the restore stub, the limits, the images |
| `wb_soc` (vm2, `MUX = 1`) | `--target=sim_vm2_mux yshestakov:wb:wb_soc` | 10 checks, 0 errors, 126 console characters on the link, identical to the console register text; see below |
| `wb_arb` | `--target=sim_arb yshestakov:wb:wb_common` | CPU model (single and read-modify-write) and engine model against a slave of 0 / 3 / 20 clocks latency, CPU gap 0 .. 20: bus content, acknowledge to the owner only, no split read-modify-write, CPU wait <= latency + 5, no starvation; PASS; 7 mutations caught |
| copy engine of `wb_sdio` | `lib/wb_sdio/tb/run_copy_tb.sh` (about 10 min), `lib/wb_sdio/tb/wb_sdcopy_mut.py -j 3` | 10 cases (one sector, CMD18 with FIFOA and FIFOB, wait states, counts 1 .. 256, CPU traffic, program errors, timeout, INIT at every state, CPINT, 150 random copies): PASS, 0 errors; 19 mutations, all caught; see [wb-sdcopy.md](wb-sdcopy.md) |
| other blocks | `--target=lint` | elaborate with Icarus; `wb_gpio`, `wb_mem`, `wb_common`, all `cpu_adapt_*` |

To run the Python cross check against the Verilog dumps, run the multiplexer test first, then:

```sh
CPU11_MUX_SIM_DIR=<build-root>/yshestakov_wb_wb_uart_mux_0.1.0/sim-icarus \
   .venv/bin/python -m unittest tools/test_cpu11_mux.py
```

## SoC with the console over the link (`sim_vm2_mux`)

The test bench `lib/soc/tb/wb_soc_mux_tb.v` has a host model (the serial blocks of `wb_uart_mux` and an
escape decoder) and checks, over a 4 ms run:

1. the console text arriving on channel 0 of the link equals what the program wrote to the console
   register (it may lag by up to three characters before the reset);
2. typing `0` on channel 0 (the receive path and the interrupts) makes the program answer with its next prompt, `Enter the number of PI-digits fo calculate:`;
3. `ESC 0xFE` (warm reset request over the link) restarts the program, the banner appears a second time on
   the link and on the console register, and the texts agree again after the reset;
4. no framing errors on the link, nothing on channels 1 and 2.

```mermaid
sequenceDiagram
    participant T as test bench (host model)
    participant S as wb_soc MUX=1
    S-->>T: console text on channel 0 (banner)
    T->>S: "0" on channel 0
    S-->>T: console text continues
    T->>S: ESC FE (warm reset request)
    Note over S: wb_rst reset, the program restarts
    S-->>T: banner again
    Note over T: compare the link text with the console register text
```

**Result** (4 ms of simulated time, about 10 minutes): `checks=10 errors=0 link_chars=126 tty_chars=126 resyncs=1`, `PASS`.
The text on the link is

```
**Press zero to start PI calculation..**       <- after power-up
**Enter the number of PI-digits fo calculate: <- after "0" was typed on channel 0
**Press zero to start PI calculation..**       <- after ESC FE (warm reset over the link)
```

(the program's own wording and line breaks, shown here with its CR LF as `**`). The link text is equal to the console
register text before and after the reset, there is one `ESC FF` marker, no framing errors and nothing on channels 1 and 2.

What this shows: the PDP-11 console runs over the multiplexed link at the emulated 115200 baud pacing, the receive path
(host byte, `wb_uart_mux`, `wb_uart_vc`, RBUF, interrupt, program) works, and the reset request command restarts the
program. What it does not show: a long input (the program was not given a number of digits, so the PI calculation did not
run), more than one channel at a time inside the SoC, or any behaviour of the link on real hardware. The test was not
mutation checked (each run takes about 10 minutes).

## Not covered

- No test on hardware: the serial link timing, the USB-UART behaviour and the board clocks are untested.
- `wb_uart`: only the default 100 MHz `REFCLK` and a divisor of 0; no reception of an external bitstream; no parity error from a bad frame.
- `wb_uart_vc`: `PACE = 0` is untested; interrupt timing is only checked for presence, not against `wb_uart`.
- `wb_vic`: priorities below 4 are not generated, vectors are in the original layout only.
- `wb_rst`: scaled-down widths and times, not the full-size counters.
- The Python encoder is checked by its own tests and as the inverse of the decoder, not replayed through the Verilog decoder.
- All seven SoCs run in simulation; only vm2, vm3 and am4 have run on the board. The old vm3 SoC's debug register at 177710 is not implemented. The old vm3 SoC has a HALT-mode debug register at 177710 (`halt_rq`, `evnt_rq`); it is not in `wb_soc` (the PI test does not use it).
- The reader interrupt (PRS bit 6) is stored but raises nothing; the bootstrap loader polls. A DEC absolute loader and `.lda` files were not tried: only the bootstrap tape format was, with a small test program.

## Summary

Every block has a test bench that runs in Icarus Verilog through FuseSoC (`--target=sim...`); ports of existing blocks run in lock step against the original and compare all outputs every clock; every test counts the events it exercises and fails if there are too few; after a test passes the block is broken on a temporary copy and the test must fail (mutation checks); the host tools have Python tests, cross checked against the Verilog wire dumps. The hardware checks are in the board documents; what is not covered is listed in "Not covered" above.
