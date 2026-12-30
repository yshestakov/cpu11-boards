# wb_sdcopy: register map, implementation and test plan

Status (2026-12-28): **the engine is written (`COPY = 1` in `lib/wb_sdio/rtl/wb_sdio.v`, the arbiter `DMA = 1` in `lib/soc/rtl/wb_soc.v`) and tested in simulation
(`lib/wb_sdio/tb/wb_sdcopy_tb.v`, section 4.1); not tried on a board, no handler uses it yet.** Section 2 is the register map the owner accepted; section 6 holds the decisions. The area figures come from the fit probe (commit `2c9e051`, branch
`probe/sdcopy-fit`: a stub of this engine, vm2 +209, f11 +182, vm3 +164 LUT; no function, no testbench).

## 1. Scope

- The engine copies **one transfer of up to 256 double words (a sector is 128) from FIFOA or FIFOB of the controller to memory**, in the byte order of `FIFOAS`
  (`BSWAP = 1` is required; the first word of the block is the first word in memory). Reads from memory to the FIFO (writes to the card, CMD24) are **not** in this
  step: the card write is 6 ms per block anyway and the CPU is free during the card's programming time.
- It is a part of `wb_sdio` (parameter `COPY`, default 0: the targets without it do not change), not a new slave: it needs the controller's bus port and the CSR.
- Bus master: 16-bit write cycles only, `sel = 11`, to a memory address; a second master port `cp_*` of `wb_sdio` goes through a fixed priority arbiter of `wb_soc`
  (parameter `DMA`, default 0, needs `DEBUG = 0`), which is in front of `wb_intercon` (as in the probe).
- Not in scope: XM / address translation (the address is a physical 22-bit byte address), the 4-bit SD mode, the controller's own DMA (option A), CMD18 chaining by
  hardware (the handler issues the next block command as today).

## 2. Registers

The window of `wb_sdio` has 16 registers of 32 bits (low half at +0, high half at +2, base 17777400). 12, 13, 14 are free (the controller has nothing there; today
they read 0), 15 is the CSR. All three are served inside the bridge in one cycle, **never reach the controller** and do not touch the half-latches of the 32-bit
sequence (as the CSR: an interrupt handler may use them between the two halves of a FIFO access). Read-only bits read 0 where nothing is said; writes to them are ignored.

| Address | Name | Bits | Meaning |
|---------|------|------|---------|
| 17777460 | `CPADRL` (reg 12 low) | 15:1 | memory byte address, bits 15:1 (bit 0 reads 0). Written only when `BUSY = 0` (ignored otherwise, sets `ERR`) |
| 17777462 | `CPADRH` (reg 12 high) | 5:0 | memory address bits 21:16 |
| 17777464 | `CPCNT` (reg 13 low) | 7:0 | number of double words, 1 .. 255; **0 means 256** (a whole FIFO = 1 KB, see the note below). Written only when `BUSY = 0`. **Reads 0** (the readback of the remaining count was dropped) |
| 17777466 | (reg 13 high) | | reads 0 |
| 17777470 | `CPCTL` (reg 14 low), write | 0 | `GO`: 1 starts the copy (ignored with `ERR` set when `BUSY = 1` or the address is in the I/O page) |
| | | 1 | `FIFOB`: 0 FIFOA, 1 FIFOB (latched with `GO`) |
| | | 2 | reserved (`ABORT` was dropped; a copy is stopped only by the reset / INIT, or ends by itself) |
| 17777470 | `CPCTL`, read | 1 | the `FIFOB` bit of the last `GO` |
| 17777472 | `CPSTA` (reg 14 high), read | 15 | `BUSY` |
| | | 14 | `DONE`: the last copy ended; **cleared by `GO`**, by a write of 1 to this bit (the write of the high half, as the 32-bit sequence of the other registers) or by the reset |
| | | 13 | `ERR`: sticky; set by a bus timeout of the copy cycle, `GO` / address write while `BUSY`, `GO` with an address in the I/O page; cleared by a write of 1 to this bit or by the reset |
| 17777474 | CSR (reg 15), existing | 7 INT, 6 IE, 5 ERR, **4 CPINT** | bit 4 is new (`COPY = 1`): read = a copy ended or failed, write 1 clears; bit 7 stays the controller's, see 2.1 |

*Verified in `deps/sdspi/rtl/sdio/sdwb.v` (lines 360-362): each of FIFOA and FIFOB has `2**LGFIFO` bytes = 1 KB (`LGFIFO = 10`), so 256 double words fit one FIFO; the count 0 = 256 is
legal only for two consecutive blocks in one FIFO (CMD17 with a 1 KB window is not used by `SD.SYS`). *Option:* cap the count at 128 (one block), which saves a counter bit and removes a
case; **default of this draft: 8 bits, 0 = 256.***

`CPADR` after a copy points one past the last word written. The address, the count and the FIFO select are **not reset** (undefined until written); the reset and the INIT of the CPU
(`init_i`) clear `BUSY`, `DONE`, `ERR`, `CPINT`, and **stop a copy in progress** (the CPU's RESET instruction must not leave a bus master running; tested at 24 offsets).

### 2.1 Interrupt

Decided: **a dedicated CSR bit 4, `CPINT`**. It is set by the end of a copy (`DONE` or `ERR`), read as the state, cleared by a write of 1 (write the CSR with MOV, as for INT). The existing
bit 7 INT stays the controller's `o_int` only, so the handler logic "one INT per block" is unchanged and a block event and a copy event are independent. The enable is the existing
IE (bit 6); the request line and the vector are shared (0200, BR5): `irq_o` is one pulse on the rising edge of `(INT | CPINT) & IE`, and one more pulse after a CSR write that leaves the level high (the two events come close together: INT of the command and CPINT of the copy; without the second pulse an event that arrives between the read and the clearing write of the handler is never delivered, the f11 stop of [board-qa7.md](board-qa7.md)). The handler reads the CSR to see which bit is set.

### 2.2 Rules (hardware, so that a program cannot hang the bus)

1. **The controller has ONE read pointer for both FIFOs** (`fif_rdaddr`, `sdwb.v` lines 1966-1989): a read of FIFOA *or* FIFOB advances it, and it is reset to 0 by a command that
   asks for data, by bit 7 of a command word (`ERRB!200`), by a command that changes the FIFO select, and when no memory transfer is busy. Therefore, **while `BUSY = 1` a CPU
   access to register 0 (CMD, any write of its high half), 2, 3, 10 or 11 is a program error** (it moves or resets the pointer the engine uses); the hardware completes the
   access normally and sets `ERR` (a comparator on the register number: *optional*, see section 6). The handler order is therefore: **issue the next block command first,
   then `GO` for the block that has arrived** (the command resets the pointer to 0, which is what the engine needs), then no command until `DONE`. The next block takes
   about 0.5 ms and the copy about 0.13 ms, so this costs nothing in a stream. Reads of other registers (4 .. 9, 12 .. 15) are harmless.
2. The copy cycle waits for `cp_ack_i` at most 255 clocks **counted only while the arbiter has granted the bus** (a new input `cp_gnt_i` = `dma_own`; waiting for a
   busy CPU is not a timeout); a PSRAM miss behind a dirty line is 65 clocks. Then it ends with `ERR`, `BUSY = 0`.
3. The engine uses the controller's port **between** bridge accesses: it starts a FIFO read only when the bridge is idle and no CPU request is pending (as in the
   probe), so the CPU's wait for the bridge is at most one controller access (about 7 clocks).
4. The engine reads the same 32 bits the bridge would return for `FIFOAS` / `FIFOBS` (byte order of the word as in `wb_sdio`). It must **not** use `rd32` of the bridge: `rd32`
   holds the high half between the low-half read and the high-half read of a CPU access, and the bridge is idle in between (rule 3), so the engine would overwrite it.
   The engine therefore keeps all 32 bits in a hold register (`cw`, loaded when the controller acknowledges). A saving that was considered and **rejected (2026-12-29)**: the first 16-bit
   word straight from the controller's `sd_rdata`, only the second half in a 16-bit register. It is unsafe: `sd_rdata` is the shared read-data output of the controller and changes on every
   controller access, and during the two memory writes (up to about 65 clocks after a PSRAM miss) nothing stops one: a CPU read of `CMD`, `ARG` or `PHY` (only a write to `CMD` and the FIFO reads
   are flagged by `viol`), or the second master (`wb_sdsrv`), which takes the controller whenever `e_own` is low. The first word would be corrupted without any error.

### 2.3 Arbiter (`wb_soc`, `DMA = 1`)

- Fixed priority to the CPU. The grant condition is **`c_cyc = 0`**, not `c_cyc & c_stb` as in the probe: a read-modify-write of the CPU may hold `cyc` with `stb` low between its
  read and write, and the DMA must not enter there (case in 4.2). The DMA owns the bus from the clock after it sees `c_cyc = 0` until the acknowledge of its write; the CPU's request waits and its
  bus timer is held (`cpu_gnt` low), exactly as for a PSRAM miss. The CPU's added latency is at most **one write cycle**.
- Starvation of the DMA is possible if the CPU issues bus cycles back to back. The drain by the CPU loop of `SD.SYS` leaves gaps (about 18 clocks per instruction), so
  the engine progresses. *Open question:* add a counter that gives the DMA one cycle after N clocks of waiting (about 5 flip-flops), or leave it to the software
  (a DMA that waits just takes longer, the FIFO is not lost: the card holds the next block in the other FIFO and `SHDN` stops its clock).
- `DEBUG = 1` is not supported (the debug module owns the same point of the bus).

## 3. Area (measured, the real engine, 22.5 MHz, Gowin `project.rpt.txt`)

| Target | LUT/ALU before -> with the engine | Logic | CLS (of 4320), free | Fmax before -> with (22.5 MHz needed) |
|--------|-----------------------------------|-------|---------------------|---------------------------------------|
| vm2 | 5963 -> 6319 (+356) | 77 % | 3728 (86 %), 592 | 30.9 -> 23.3 MHz (margin 0.8); with `wb_arb` (rebuild 2026-12-29) 6276 LUT (+313), 3726 CLS (86 %), **29.5 MHz (margin 7.0)** |
| f11 | 7308 -> 7731 (+423); with `wb_arb` 7686 (+378) | 94 %; 8082 of 8640 (93 %) | 4254 (98 %), 66; with `wb_arb` 4245 | 34.7 -> 34.9 MHz; with `wb_arb` 34.8 |
| vm1 | with the engine 6005 | | CLS 3676 (85 %) | 34.1 MHz |
| lsi | with the engine 5860 | | CLS 3670 (84 %) | 34.7 MHz |
| am4 | with the engine 5105 | | CLS 3461 (80 %) | 30.8 MHz |
| t11 | with the engine 5790 | | CLS 3634 (84 %) | 29.6 MHz |
| vm3 | 7542 -> 7837 (+295); with `wb_arb` 7829 (+287) | 95 %; 8225 of 8640 (95 %) | 4276 (98 %), 44; with `wb_arb` 4271 | 25.9 -> 25.5 MHz; with `wb_arb` 24.5 (margin 2.0) |

**All resources of the three large builds** (`<cpu>_psram_sd_rom_cp_22_5`, the RAM is the embedded PSRAM behind `wb_psram` (4 MB die, cache, no image, programs come from `.lda` tapes), the GW1NR-9C of the Tang Nano 9K; `project.rpt.txt` section 3, the builds with the `wb_arb` module, 2026-12-29):

| Resource | f11 | vm3 | vm2 |
|---|---|---|---|
| Logic (of 8640) | 8082 (93 %) | 8225 (95 %) | 6672 (77 %) |
| LUT + ALU | 7686 (7044 LUT, 642 ALU) | 7829 (7176 LUT, 653 ALU) | 6276 (5641 LUT, 635 ALU) |
| SSRAM (RAM16) | 66 | 66 | 66 |
| Registers (of 6771) | 3829 (56 %) | 4086 (60 %) | 3231 (47 %) |
| CLS (of 4320) | 4245 (98 %) | 4271 (98 %) | 3726 (86 %) |
| BSRAM (of 26) | 61 % (12 SDPB, 1 pROM, 3 pROMX9) | 46 % (11 SDPB, 1 pROM) | 46 % (11 SDPB, 1 pROM) |
| IOLOGIC | 20 % (8 IDDR, 12 ODDR) | 20 % | 20 % |
| I/O ports | 15 (14 buffered) | 15 | 15 |
| PLL | 1 of 2 | 1 of 2 | 1 of 2 |
| DSP, DCS, DQCE, OSC, User Flash | 0 | 0 | 0 |
| Fmax (22.5 MHz needed) | 34.8 MHz | 24.5 MHz | 29.5 MHz |

The f11 and vm3 are at the limit of the fabric: CLS is 98 % (75 and 49 slices free). The f11 uses more BSRAM (about 16 blocks) than the others (12); the three `pROMX9` blocks that the vm2 and vm3
do not have are probably its microcode ROM (not checked). The engine's cost was compared for logic and CLS only (above), not for BSRAM. The engine writes to the PSRAM through the same cache path as the CPU,
so part of the CPU time that `sdcpuload` does not give back (about 30 % at 16-sector streams) is probably the cache misses its writes cause (not measured separately).

The rows vm1, lsi, am4 and t11 are the new `cp` targets (2026-12-29, built at 22.5 MHz, no engine-less build compared; lsi, am4 and t11 are loaded in the paragraph after vm1). **vm1 on the board (SRAM, 2026-12-29):** `sdcopy` A .. F 0000, `PN 001F`, OK; `sdcpuload` `CHK 0000`, 179 clocks per iteration idle, 16-sector streams 302.8 ms with the CPU copy (7.1 % left) and 227.4 ms with the engine (69.7 % left), 4-sector streams 343.0 ms (21.4 %) and 259.1 ms (77.2 %).
**lsi, am4 and t11 on the board (SRAM, 2026-12-29, one run each; the first `sdcopy` run of the lsi printed nothing after the load and was repeated):** `sdcopy` A .. F 0000, OK on all three (`PN` 0020, 0020, 0013); `sdcpuload` `CHK 0000` on all three. CPU time left with the CPU copy / engine in 16-sector streams (time for 256 KB): lsi 8.5 % / 69.1 % (256.4 / 225.5 ms), am4 8.0 % / 65.4 % (260.5 / 223.7 ms), t11 6.3 % / 65.6 % (378.6 / 235.9 ms, the slowest core: the engine shortens the stream by 38 %); 4-sector streams: lsi 25.1 % / 78.2 %, am4 24.4 % / 77.3 %, t11 18.1 % / 74.4 %. All seven CPUs have now run both tapes with the copy engine.

The rows "with `wb_arb`" are the rebuilds of 2026-12-29 after the arbiter became a module (same logic; the f11 build was loaded on the board (SRAM, 2026-12-29) and the tapes `sdcopy` (A .. F 0000, `PN 001F`, OK) and `sdcpuload` (CHK 0000; 16 sectors: CPU copy 7.6 % left, engine 69.9 %; the clocks equal the earlier runs within 0.01 %) were rerun with the same results; the vm3 build was loaded too (2026-12-29): `sdcopy` A .. F 0000, `PN 002A`, OK; `sdcpuload` `CHK 0000`, 109 clocks per iteration idle, 16-sector streams 244.6 ms with the CPU copy (8.1 % left) and 218.8 ms with the engine (68.4 % left), 4-sector streams 286.0 ms (26.3 %) and 250.5 ms (78.7 %); the vm2 6276 LUT / 29.5 MHz is the build after the split).

The real engine is **larger than the stub** of the fit probe (+164 .. +209 LUT): about 300 .. 420 LUT, because it has the timeout, the I/O page check, the CMD / FIFO access check,
`CPINT`, `DONE` / `ERR` with write-1-to-clear, and a 32-bit hold register. All three still place and meet 22.5 MHz, but the f11 and vm3 are at 98 % CLS and the vm2 lost 7.6 MHz of Fmax **in the first build** (23.3 MHz; the rebuild with the arbiter as a module `wb_arb`, same logic, reaches 29.5 MHz: the difference is placement, not understood):
the critical path of the vm2 starts at the address register of the engine (`cadr`), goes through the address multiplexer of the arbiter (`dma_own ? dma_adr : c_adr`) and the address decode,
and ends at the reset of the CPU's bus timeout latch (a half-clock path). The CPU's own address does not have that multiplexer level in the build without the engine.
**Timing paths of the `wb_arb` builds (2026-12-29, `project.timing_paths`):** the engine address register `g_cp.cadr` is still the start of the worst listed paths of the vm2 (12 of 25: `cadr` -> address mux and decode of `wb_soc` -> the PSRAM ack -> the bus timeout `tend` of the CPU), but the path is logically false (while the engine owns the bus the CPU gets no ack: `m0_ack_o = bus_ack_i & ~own`, and `cpu_gnt` is held low) and the vm2 has 7 MHz of margin. The worst paths of the vm3 (24.5 MHz, the tightest) and of the f11 (34.8 MHz) are inside the CPU core (`soc/cpu/cpu_0/...`); none of the listed paths starts at the engine address. So the engine address does not limit any target now.

**Ways to get smaller or faster (not done; each needs a decision):**
- The 16-bit hold register of rule 4 (first word straight from `sd_rdata`) instead of the 32-bit `cw`: about 16 flip-flops and a multiplexer. **Decided 2026-12-29: not done, and not safe**: `sd_rdata` can change while the first word waits for the memory ack (rule 4); it would need the CPU and the host stalled from the controller during both writes.
- Take the engine's address out of the CPU's decode path (a separate decode for the engine's cycle, or a two-clock engine cycle): it removes the multiplexer level on the false path of the vm2. **Decided 2026-12-29: not done**: the vm2 has 7 MHz of margin and the vm3 and f11 are limited inside the CPU core, so it would gain nothing now. How, if it is needed later: the engine drives the RAM slave directly (memory only; its own check that the address is RAM, no ack otherwise as today) and the intercon sees only the CPU, its strobe held off while the engine owns the bus; the cheap alternative is a false-path constraint from `cadr` to the CPU's timeout logic in the Gowin timing file.
- Drop the readback of `CPADR` (the tests use it; a handler does not need it): the 16-bit read multiplexer. **Decided 2026-12-29: keep it.** It saves about 16 LUT (an estimate, about 0.2 % of the f11 / vm3; both fit with 75 and 49 CLS free). `CPADR` is the only way to see on a board that the engine ran and where it stopped (`EXAMINE` is not available under RT-11 here), and `wb_sdcopy_tb` checks it (`CPADRL` after the load and after the copy, `A + 512`) for some of its mutations. Dropping it would need the testbench changed and its 19 mutations rerun. Reconsider only if a target stops fitting.

## 4. Test plan

### 4.1 Unit: `lib/wb_sdio/tb/wb_sdcopy_tb.v` (Icarus, `--target=sim`, no board)

**Implemented (2026-12-28).** Run: `lib/wb_sdio/tb/run_copy_tb.sh` (Icarus, no fusesoc; about 10 minutes) or `fusesoc run --target=sim_copy yshestakov:wb:wb_sdio`; the mutations:
`lib/wb_sdio/tb/wb_sdcopy_mut.py -j 3` (19 mutations of the engine; each must end with `FAIL`, run with `+ff`: it stops at the first case that fails). The cases below are
numbered as in the testbench; 5b, 5c and 9 were added after the first mutation run (the mutations `engine takes the port with a CPU request pending`, `DONE not cleared by GO` and
`CPINT lost when a clear collides` were not caught before). The testbench ends with counters that make it non-vacuous (memory writes, clocks of grant, program-error cases, timeouts, INIT cases at
every state of the engine, random copies). Measured: the longest wait of a CPU access to the bridge during a copy is 7 clocks. Not covered by the unit test: the arbiter of `wb_soc` (4.2), the handler (4.3).


Environment: `wb_sdio_tb` with `COPY = 1`, `BSWAP = 1`, `CSR = 1`; the card model `mdl_sdio`; a **memory model on `cp_*`** with a random number of wait states
(0 .. 70 clocks, seeded) and a write log (address, data, time); a **CPU model** issuing random reads and writes to the CSR, `CPSTA` and a mix of other registers during
the copy; a **reference** (the same block read through `FIFOAS` by the CPU path in a second run, which the existing testbench already proves).

| # | Case | Pass criterion |
|---|------|----------------|
| 1 | one sector from FIFOA to memory, no wait states | 256 writes, addresses `A, A+2, ...`, data equal the reference, `DONE` set, `CPINT` (CSR bit 4) set and the request pulse given when IE = 1, `CPADR = A + 512`, `BUSY` falls with the last ack |
| 2 | the same from FIFOB, and CMD18 with FIFOA then FIFOB back to back (the second `GO` on the interrupt of the first) | data of both blocks equal; the pointer of the other FIFO is not disturbed |
| 3 | random wait states of the memory (0 .. 70) | as 1; the number of writes is exactly `2 * CPCNT`; no write without an ack of the previous one (checked every clock) |
| 4 | count 1, 2, 255 and 0 (= 256), partial block, then the remaining double words by the CPU through `FIFOAS` | the rest of the data equals the reference; nothing beyond the count is written |
| 5 | CPU traffic during the copy to the registers that are allowed (4 .. 9, 12 .. 15, CSR reads and writes; **not** 0, 2, 3, 10, 11, see rule 1) | no CPU access is lost or duplicated; **the CPU's ack latency never exceeds 7 + one memory write (assertion)**; CSR reads are never blocked longer than that |
| 6 | the rules of 2.2: `GO` while `BUSY`, address in the I/O page, a CMD write or a read of FIFOA / FIFOB (registers 2, 3, 10, 11) during `BUSY` (if the check is kept: the controller's pointer then **is** disturbed, the test only requires `ERR`), a write to `CPADR` while `BUSY` | `ERR` set, nothing else changes; `ERR` cleared by the write of 1; the copy in progress is not disturbed by the rejected `GO` |
| 7 | memory never acknowledges | `ERR` after 255 clocks, `BUSY = 0`, the engine can be started again |
| 8 | `ABORT` and `INIT` / reset during the copy at every state of the engine (a loop over the start offset, 0 .. 20 clocks) | no write after the clock of the abort; `BUSY = 0`; the next copy is correct |
| 9 | interrupt: IE = 0 / 1, INT write-1-to-clear colliding with the end of the copy in the same clock | the end of the copy is never lost (the same rule as for `o_int`); no double INT |
| 10 | random: 2000 seeds of (count, FIFO, address, wait states, CPU traffic) | scoreboard compare of every written word; zero errors |

Non-vacuity (as for `BSWAP`): count the writes, the collisions with CPU requests, the memory waits > 0 and the aborts at the end of the run; **mutations that must be
caught**: byte order of the word, address increment by 1, `GO` ignoring `BUSY`, the first write dropped, the ack of the previous write not awaited, the count off by one,
INT lost in the collision of case 9, `ERR` timeout missing.

### 4.2 Arbiter: `lib/wb_common/tb/wb_arb_tb.v`

**Implemented (2026-12-28).** The arbiter of `wb_soc` is the module `lib/wb_common/rtl/wb_arb.v` (a refactor of the code that was inline in `wb_soc`; same logic) and is tested alone:
`fusesoc run --target=sim_arb yshestakov:wb:wb_common`. Master 0 (the CPU: single accesses and read-modify-write with `cyc` high and `stb` low between the two) and master 1 (the engine: two
writes in a row with `cyc` and `stb` held) against a slave with a random latency (0, 3, 20 clocks), 5 gaps of the CPU (0 .. 20 clocks). Checked: the bus carries what the owner drives
(address, data, `we`, `sel`, `cyc`, `stb`), an acknowledge goes only to the owner, master 1 never gets the bus while master 0 has a cycle open (the read-modify-write is not split), the CPU
waits at most the slave latency + 5 clocks for the grant, neither master starves (at least 100 cycles each in every row). Measured, even with gap 0 (the CPU's `cyc` stays high between its
cycles most of the time) both masters make progress: the engine's longest wait is 12 clocks (latency 0), 21 (latency 3), 71 (latency 20); the CPU's longest wait for the grant is 3, 6 and 23 clocks.
7 mutations of `wb_arb` are caught (grant on `stb` only, acknowledge to both masters, grant never released, address / data / `we` / `sel` not multiplexed).
Not tested: the CPU adapters' own `cyc` / `stb` behaviour (the testbench's master 0 is a model) and the bus timer hold (`cpu_gnt`); the whole `wb_soc` with a CPU and the engine is the board test (4.4).

Plan text from before the implementation, kept for the items not done:

A CPU stub that issues requests with a programmable gap (0 .. 20 clocks) and a DMA stub that writes continuously:
- a CPU read-modify-write (`cyc` high, `stb` low between the two accesses; the models of vm1 .. t11 differ: check each adapter's `wbm_cyc_o`) is never split by a DMA cycle;
- the CPU request is never delayed by more than one DMA cycle (assertion on the clock count), the bus timer input `bus_gnt_i` is low exactly while the DMA owns the bus;
- the DMA makes progress when the gap is >= 2 clocks; with gap 0 the starvation is *measured* and written down (it decides the open question of 2.3);
- `DMA = 0`: the nets are identical to today (the existing `wb_soc` simulations and the 55 / 40 line comparisons still pass: the regression for "default off").

### 4.3 Handler and tapes (SIMH, then board)

1. **SIMH model** (`/home/yu/work/simh`, `pdp11_sdio.c`, branch `feat/pdp11-sdio-copy` of the fork): **written (2026-12-28)**: registers 12 .. 14, CSR bit 4 `CPINT`, the copy as an event of a
   second unit of the device (one double word per `CPDELAY` events, default 2), the ERR rules of 2.2 (GO / `CPADR` / `CPCNT` while BUSY, CMD write or FIFO read while BUSY, I/O page,
   address beyond the memory), INIT stops it; registers `CPADR CPREM CPFB CPBUSY CPDONE CPERR CPINT CPDELAY NCP NCPW NCPERR` (`deposit` / `examine`). Differences from the RTL:
   the model has a read pointer per FIFO (the controller has one shared pointer: the handler order of 2.2 is what makes both work), reads the FIFO word at once (no bridge arbitration),
   and counts 0 = 256 double words from a 512-byte FIFO (the controller's FIFO is 1 KB). Not modelled: the timeout (a bus that never answers), CMD24 (read only engine).
   Test: the tape `lib/soc/tst/sdcopy.s` (`sdcopy_nano.lda`, cases A .. F: 128 double words against the CPU read, one double word between guard words, the interrupt, GO while BUSY,
   I/O page, RESET during a copy): `pdp11 tools/simh/bare.ini lib/soc/tst/sdcopy_nano.lda card.img` prints `A 0000 ... F 0000 PN <polls> OK`; passes at `CPDELAY` 0, 2 and 50;
   three mutations of the model (halves swapped, GO while BUSY not an error, the event not cancelled by RESET) are caught after case F got its memory check (the first version missed the last).
   **Board (2026-12-29, f11, `f11_psram_sd_rom_cp_22_5`, 22.5 MHz, SRAM load):** all six cases pass (`A 0000 .. F 0000`, `PN 001F`: the CPU polled 31 times while the engine copied 128 double words; the
   data equal the CPU's own read of the sector, GO while BUSY gives ERR with the copy going on, the I/O page address gives ERR without a copy, RESET stops the engine, the end of a copy gives one interrupt
   at vector 0200 with CPINT). The bitstream is the build of the commit with the inline arbiter (before `wb_arb` was split out; same logic). The first two runs of the tape failed in case C because of the
   tape: the boot ROM starts the program at priority 7 (case C needs `psw0`), and cases A and B left INT set with IE = 1, a stale request that `wb_soc` latches. The other six CPUs were not tried
   (the `cp` targets of vm1, lsi, am4 and t11 were added later; vm1 ran on the board, see below).
   **`SD.SYS` with `SDCPY = 1` on the board (2026-12-29, f11, same bitstream):** RT-11FB boots from the card, `COPY *.* NL:` 4.1 s (twice) against 4.6 s with the CPU copy loop of the same
   bitstream family (`BSWAP` build, divider 2) and 6.5 s with single sectors; `COPY` + `DIFFERENCES/BINARY` of `RT11FB.SYS` (93 blocks, read by streams) no differences. The gain is small (11 %): the card
   (about 0.57 ms per sector at divider 2) is again the limit, not the copy; the point of the engine is the CPU time that the copy no longer takes, which the tape `sdcpuload` measures (4.3 item 4). `SDIO_STATS` does not print the copy counters yet.
   **Other CPUs (2026-12-29, SRAM, the `cp` bitstreams, the same `SYS.DSK` v4):** vm1, vm2, vm3, lsi and am4 boot RT-11FB from the card, `SHOW DEVICES` lists `SD Resident 177400 200`, `COPY *.* NL:` takes 4.1 s (vm1, lsi) or 3.7 s (vm2, vm3, am4), `COPY SY:RT11FB.SYS X.TMP` + `DIFFERENCES/BINARY` find no differences, `X.TMP` is deleted again and the free blocks are 15349 on all five (as on the f11). One run per CPU; the CPU-copy time of each CPU was not measured, so the gain over the CPU loop is known for the f11 only. The t11 was not run (it does not boot RT-11).
2. **`SD.SYS` option `SDCPY`** (**written and tested on the SIMH model, 2026-12-29**, see `rt11/README.md`; the text below is the plan it followed, the differences: the interrupt routine counts the INT and CPINT events and queues the fork block once, a copy error rolls the block back and the sectors are read singly, the last block's CMD12 goes out before the copy GO): the block event `SDMEV` issues the next block command and the copy `GO` for the arrived block; the copy-done INT replaces the CPU copy
   loop (`SDMCP`). Partial blocks and the odd buffer addresses stay with the CPU loop (the engine needs a word-aligned memory address, count in double words).
   The SDT cases (`PR0`, `PR300`, `PR257`), `sd_test.sh sdt|fs`, `boot_test.sh`, `scan_cases.py` and the fault injection runs of `mb_faults.sh` must give the same result as without it. **Done 2026-12-29 on the SIMH model (`SDCPY=1`):** `sd_test.sh sdt|fs` (earlier), `boot_test.sh` (`fb`, `fbnoclk`, `sj`, `fbscan` ok, the engine did 133 copies = 17024 double words, 0 ERR events) and `scan_cases.py` (18 of 18 ok); the fault-injection runs of `sd_test.sh` (`-n`, `-s`, `badcrc`, `CPFAILN`) were done earlier.
3. **Tape `sdcopy.s`** (board, read only): the engine copies 16 and 512 sectors, a CPU read of the same sectors is the reference (`CHK 0000`), error cases of 2.2 (`GO` while `BUSY`,
   I/O page address) print their `CPSTA`.
4. **Tape `sdcpuload.s`** (`lib/soc/tst/sdcpuload.s`, `sdcpuload_nano.lda`; **run on the f11 board 2026-12-29**, bitstream `f11_psram_sd_rom_cp_22_5`, 22.5 MHz, SRAM; run twice, the results agree): the figure the owner asks for, **how much CPU time is left during a stream.**
   The CPU waits for each event of the stream (INT of the controller, and CPINT with the engine) in a work loop that counts its iterations (register operations, a store and a load of the PSRAM, one poll of the
   CSR; 202 clocks per iteration when nothing else runs, measured as the 64 CMD17 waits "IDLE" before and after). 512 sectors (256 KB) are read in streams of 16 and of 4 sectors (CMD18, polled, IE = 0, the order of
   `SD.SYS`: next command or CMD12, then the copy GO, then wait); the CPU copy takes the blocks out of `FIFOAS` / `FIFOBS`, the engine takes them with `CPCTL`. Left = ITER / ITERidle * WAITidle / CLK:

   | stream | mode | time for 256 KB | rate | CPU time left |
   |---|---|---|---|---|
   | 16 sectors | CPU copy | 289.7 ms | 0.90 MB/s | 7.6 % |
   | 16 sectors | engine | 228.6 ms | 1.15 MB/s | 69.9 % |
   | 4 sectors | CPU copy | 331.1 ms | 0.79 MB/s | 22.5 % |
   | 4 sectors | engine | 262 ms | 1.00 MB/s | 79.0 % |

   The engine takes the copy off the CPU: with 16-sector streams the CPU has 9 times the time left (7.6 % to 69.9 %) and the stream takes 21 % less time. The prediction above (CPU copy 20 %, engine 75 to 80 %) was
   too optimistic for the CPU copy of long streams (the copy plus the command traffic need 92 % of the CPU at this clock) and about right for the engine; what the engine does not give back (30 % at 16
   sectors) is the command traffic, the polls, and the cache misses of the PSRAM that the engine's writes cause. `CHK 0000`: the 16 sectors of both modes are identical. The SIMH model passes the same tape
   (`CHK 0000`; its timer is not modelled, the counters mean nothing there). One caveat: the work loop polls the CSR and writes to the PSRAM like a program; a program that only computes from the cache
   would have more time left in both modes.
5. **Board regression** as for the CMD18 run (`cpu_session.sh`): boot, `SDSCAN`, `COPY` + `DIFFERENCES`, `COPY *.* NL:` time on f11, vm2 and vm3 (the largest cores first).

### 4.4 Build checks

`fusesoc --target=lint`, the existing `gw_batch.sh` builds of `<cpu>_psram_sd_rom_cp_22_5` for f11, vm3, vm2: LUT / CLS / Fmax (acceptance: **f11 and vm3 at or below the probe, Fmax at
least 22.5 MHz with the margin of the probe**), and the old targets unchanged byte for byte in LUT count (default off).

## 5. Order of work and effort (estimate)

1. Owner decisions (section 6) and this draft reviewed.
2. `wb_sdcopy` inside `wb_sdio` + `wb_sdcopy_tb` (cases 1 .. 10 and the mutations): 2 to 3 days.
3. Arbiter test (4.2): 1 day.
4. Builds for f11, vm3, vm2 (4.4): half a day of machine time.
5. SIMH model and `SDCPY` handler (4.3 items 1, 2): 2 days.
6. Board tapes and regression (4.3 items 3 .. 5): 1 day.

## 6. Decisions

Decided by the owner (2026-12-28):
1. The register map of section 2 is accepted (addresses 17777460 .. 17777472, bit positions, 0 = 256).
2. **A dedicated `CPINT` bit in the CSR** (bit 4: read = the copy ended, write 1 clears; sets with `DONE` or `ERR`; IE of bit 6 enables it; the INT of bit 7 stays the controller's).
3. *(open: the optional items, section 6.1)*
4. Memory to FIFO (CMD24 writes): **nice to have, omitted if it does not fit the FPGA.** The first version is read only (FIFO to memory); bit 3 of `CPCTL` is reserved for a direction bit later.
5. **Build for the vm3** (the probe already fits there with 57 CLS left; the real engine is measured, section 4.4).
6. `CPINT` shares the controller's vector (0200, BR5).
7. The count is **256 double words at most** (8 bits, 0 = 256), as drafted.

### 6.1 The optional items (open; recommendation of the draft)

Each item protects against a failure that the rest of the design does not catch. Costs are guesses to be replaced by builds.

| Item | What it does | What happens without it | Cost | Recommendation |
|------|--------------|-------------------------|------|----------------|
| **Timeout** (255 clocks while granted) | ends a copy whose memory write never gets an ack, with `ERR` | the DMA owns the bus for ever: the CPU is frozen until the board is reset. In `wb_soc` every address acks (`ACK_UNMAPPED`) and the PSRAM always answers, so it should not happen; it would if a bad address met a build with `ACK_UNMAPPED = 0`, or after a PSRAM fault | 10 .. 15 LUT | **keep**: the failure is a dead system, not a wrong byte |
| **I/O-page check** (address in 17760000 .. 17777777 refused) | a `GO` aimed at the device registers sets `ERR` and writes nothing | the engine would store sector data over the UART, the CSR or the PSRAM controller registers | 3 LUT | **keep**: cheap, protects the hardware from a wrong buffer address |
| **CMD / FIFO-access check** (rule 1) | `ERR` when the CPU writes CMD or reads FIFOA / FIFOB while `BUSY` | the access is not stopped (nothing can stop it) and the shared read pointer is moved: the sector in memory is silently wrong. Only a handler bug triggers it | 8 .. 12 LUT | **keep for the first build** (it turns a silent data error into `ERR` while the handler is written and tested); remove if the vm3 does not close |
| **`ABORT`** | stops the copy after the current write | the handler waits for the end of the copy (at most about 0.13 ms) before it recovers from an error; a reset or INIT still stops it | 3 LUT, one test case | **drop**: the wait is short, and it removes a state transition to test |
| **`CPCNT` readback** (remaining count while `BUSY`) | the CPU can see how far the copy is | `CPCNT` reads 0; the handler does not need the progress (on `ERR` it repeats the block with the CPU loop). `CPADR` still reads back (needed by the tests) | about 8 LUT (read mux) | **drop** |
| **Starvation counter** (a DMA that waited N clocks gets one cycle) | guarantees progress when the CPU issues bus cycles back to back | the copy takes longer; no data is lost (the next block waits in the other FIFO, the card clock is stopped by `SHDN`). The arbiter test of 4.2 *measures* whether it is a real problem, with CPU gaps of 0 .. 20 clocks | 6 .. 10 LUT | **decide after the arbiter test**; not built in the first version |

Facts still **unverified** (to settle before the RTL): whether the read pointer reset by a command that does not ask for data (e.g. CMD12, a status read) can fall inside a copy
(rule 1 forbids CMD writes during `BUSY`, but the controller's own *internal* resets, e.g. `dma_busy`-related, were not traced); whether every `cpu11` adapter keeps `cyc` low between
bus cycles, except for the read-modify-write case (adapter headers not yet read for this); the Fmax effect on the vm3 of a real engine (the probe gave 24.1 against 25.9 MHz before).


## The QA7 (DDR3) with the copy engine (2026-12-29)

The targets `<cpu>_ddr3_sd_rom_cp` of the QA7 ([board-qa7.md](board-qa7.md), "RT-11 from the microSD card on the DDR3 targets") use the same `wb_sdio` and `SD.SYS` `SDCPY`. vm1, vm2, vm3, lsi and am4 boot RT-11FB from the card and pass `COPY` + `DIFFERENCES/BINARY`;
the **f11 stops or crashes in `COPY *.* NL:` when the card runs at 25 MHz** (not isolated: the engine, the DDR3 with the f11, or the interrupt path; the Nano 9K f11 with the same handler passes, so it is not the handler alone; open). The copy times are 0.6 .. 1.3 s for about 4500 blocks, the same order as the Nano 9K.
