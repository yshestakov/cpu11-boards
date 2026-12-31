# DMA for the SD card: plan and options

The plan of 2026-12-28 for taking the SD data off the CPU: where the time of a sector goes, four options (A the controller's own DMA, B a small copy engine, C a buffer window in block RAM, D no hardware) and a recommendation. It was carried out as D (multi-block CMD18 and `FIFOAS` in `SD.SYS`) and B ([wb-sdcopy.md](wb-sdcopy.md)); A and C were not built.
Numbers marked *measured* come from the tapes `sdtiming.s` and `sdrawspeed.s` on the Tang Nano 9K (f11, 22.5 MHz), those marked *estimate* are derived from them.

## 1. Why: where the time of a sector goes

Reading one 512 byte sector with a polled CMD17 (1-bit SD mode, f11, PSRAM RAM, 22.5 MHz, *measured* with `sdtiming_nano.lda`, 512 sectors per row):

| SD clock divider | drain of the FIFO | card + command wait | drain | total per sector | speed |
|---|---|---|---|---|---|
| 3 (what `SD.SYS` used) | `SWAB` loop (`FIFOA`) | 0.943 ms | 0.805 ms | 1.748 ms | 293 KB/s |
| 2 (the fastest; 1 gives the same) | `SWAB` loop (`FIFOA`) | 0.568 ms | 0.805 ms | 1.373 ms | 373 KB/s |
| 2 | `FIFOAS`, 2 words per pass | 0.569 ms | 0.418 ms | 0.987 ms | 519 KB/s |

- At divider 2 the **drain of the FIFO** (128 double words, two 16 bit bus reads each, stored into the PSRAM) was 59 % of the time. Its parts, *measured* with the third mode of
  `sdtiming` (the same 256 reads of `FIFOAS`, but `TST` instead of `MOV`: nothing is stored) and with `wb_sdio_tb` (clocks from the strobe to the ack):

  | part (per sector, f11, 22.5 MHz) | clocks | ms | share of the drain with `FIFOAS` |
  |---|---|---|---|
  | 256 FIFO reads, loop and instructions, no stores (mode 2) | 6990 | 0.311 | 74 % |
  | of which the bridge itself (7 clocks per 32 bit read: 5 for the low half, 2 for the high half; testbench) | about 900 | about 0.04 | about 10 % |
  | the stores into the PSRAM (mode 1 minus mode 2: 9476 - 6990) | 2486 | 0.110 | 26 % |
  | total drain with `FIFOAS` (mode 1) | 9476 | 0.421 | 100 % |

  So the **CPU's own time per access (about 24 clocks per FIFO read beyond the bridge's 3.5 on average: instruction fetch and the bus cycle of the f11)** is the largest part, the PSRAM stores
  a quarter, the bridge a tenth. The bridge is not the bottleneck; a faster bridge (a pipelined 32 bit read) would give at most 10 % of the drain.
- Dividers 4 and above are card-limited (the time grows by 0.75 ms per step); divider 2 is where the card clock stops being the limit and the command overhead (about 0.57 ms per
  sector: the command, the card's access time, the polling of CMD by the CPU) is.
- `BSWAP` (register 10 of `wb_sdio`, `docs/sdcard.md`) halved the drain: the CPU no longer swaps bytes and stores the high half first.
- The Nano 9K has the SD slot in **1-bit** mode only (DAT1 and DAT2 are not wired), so the card side cannot be widened (the QA7 with 4 bits is 3.8 times faster).

What is left after `BSWAP`: card + command 0.57 ms and drain 0.42 ms **in series**. The remaining ideas, in the order of effort:

| step | what | per sector (*estimate*) | speed (*estimate*) | cost |
|---|---|---|---|---|
| 0 (done) | divider 2, `FIFOAS` | 0.99 ms | 519 KB/s (*measured* by the tape) | done |
| 1 (code written, SIMH tested; on the board the register sequence by the tape only) | multi-block read, CMD18 with the two FIFOs: the card reads block n+1 while the CPU drains block n | *measured* by the tape `sdstream_nano.lda` (polled, one INT per block, f11 22.5 MHz): 16 sectors per CMD18 **0.530 ms per sector, 966 KB/s**; 4 sectors 0.604 ms, 848 KB/s; 2 sectors 0.741 ms, 691 KB/s (the estimate was 0.57 ms) | 966 KB/s for the tape; the handler (interrupt and fork per block) is *not yet measured on the board* | handler change only (`SD.SYS`: `SDMGO` / `SDMEV`, rt11/SD.MAC) |
| 2 | a DMA engine drains the FIFO into memory | the CPU is free; the sector time does not fall below the card side (about 0.57 ms) unless the command overhead falls too | about 0.9 MB/s (the same) | new hardware, section 3 |
| 3 | DMA with multi-block (CMD18) and no CPU in the loop | the card side only: below 0.57 ms (that figure includes the command and the card's access time; 4096 data bits in 0.57 ms is at least 7.2 Mbit/s, so the SD clock at divider 2 is at least 7.2 MHz: the formula "system clock / (4 x divider)" of `docs/sdcard.md` does not fit and was never checked on a scope) | an upper bound of about 1.2 MB/s, *not measured* | new hardware plus a handler that queues |

So **DMA does not raise the speed much beyond step 1; it frees the CPU** (about 0.4 ms per sector, 42 % of a 0.99 ms sector now) and lets the CPU run other jobs during a transfer
(the foreground job of RT-11 FB, the console). If the goal is only speed, steps 1 and the unrolled loops are enough. If the goal is the CPU time, or the transfer of a long file
without any interrupt per sector, DMA is the answer.

## 2. What existed on 2026-12-28 (before the engine)

```mermaid
flowchart LR
  CPU["cpu_adapt_f11 (master, wbm_gnt_i)"] --> IC["wb_intercon<br/>1 master -> N slaves"]
  IC --> PS["wb_psram<br/>cache 2 KB, write-back"]
  IC --> SD["wb_sdio bridge<br/>16/32 bit, CSR, BSWAP"]
  IC --> OTH["wb_uart, wb_vic, wb_timer, wb_pc11r, boot ROM ..."]
  SD --> CT["sdio_top (ZipCPU sdspi)<br/>FIFOA / FIFOB, OPT_DMA = 0"]
  CT --> CARD["microSD, 1 bit"]
  PS --> RAM["PSRAM 4 MB (HyperBus)"]
```

- **One bus master.** `wb_intercon` has one master port and N slaves (address decoder, data OR); the address and data are shared. The adapters have a grant input `wbm_gnt_i` (the
  CPU cores of cpu11 take a cycle only when it is high); `wb_soc` uses it to hold the CPU while the PSRAM misses (`MEM_GNT`). So **the hook for a second master exists on the CPU
  side**: withdraw the grant, run the DMA cycles, give it back. Nothing of that was built then (`wb_arb` was written two days later for option B, [wb-sdcopy.md](wb-sdcopy.md)).
- **The PSRAM** behind `wb_psram`: 16-byte lines, direct mapped, write-back, write-allocate, 128 lines (2 KB, BSRAM). A 16-bit access that hits is a few clocks; a miss behind a dirty
  line takes up to 65 clocks (`docs/psram.md`). A write of 512 bytes by a master is 32 lines; *estimate*: 32 x 65 clocks = 2100 clocks = 93 us per sector at 22.5 MHz, a quarter of the
  card time.
- **The controller** (`deps/sdspi`, fork of ZipCPU/sdspi) has an optional DMA (`OPT_DMA`, `sddma.v` with the gearboxes `sddma_rxgears.v` / `sddma_txgears.v`, registers 5 .. 7: the
  address and the length; `sdio_top.v` ports `o_dma_*` / `i_dma_*`, `DW = 64` by default, a Wishbone or AXI master). `wb_sdio` ties it off (`OPT_DMA = 1'b0`). It has not been
  elaborated here. *Unverified:* whether `DW = 16` or `32` works, how large it is in Gowin LUTs, how the 45 bit address of the port is meant to be used.
- **The chip is nearly full.** `f11_psram_sd_rom_22_5` after the `BSWAP` change (*measured*, `project.rpt.txt`): logic 7704 / 8640 (89 %), 7308 LUT / ALU (7215 before `BSWAP`,
  +93), **CLS 4142 / 4320 (95 %)**, BSRAM 61 %; the Fmax 34.7 MHz at the 22.5 MHz clock. Anything that adds a few hundred LUTs will not place on the f11 and probably not on the vm3
  (the largest cores); `wb_dbg` + PSRAM already does not fit on those two (`docs/psram.md`). **This is the main constraint on the DMA design**: a DMA engine has to be small or
  the DMA is built for the smaller cores (vm1, vm2, lsi, am4, t11) only.
- **The CPU cores** do not have a DMA request (the cpu11 replicas have no `DMR` / `DMG` of the original UNIBUS; `vm2_wb` has an output `vm_umap` that enables a DMA address translation of
  its own, which has not been looked at). Arbitration on the Wishbone side, with the grant, needs **no change of the cpu11 models** (this repo does not change cpu11 anyway); the
  CPU only sees a longer bus cycle, like a PSRAM miss. If a model should see the DMA as a real request (an RT-11 program waiting on `DMR`), that is a change in the cpu11 repo and
  nothing in the SD path needs it.

## 3. Options

### A. The controller's own DMA (`OPT_DMA = 1`) behind a width converter and an arbiter

```mermaid
flowchart LR
  CT["sdio_top OPT_DMA = 1<br/>o_dma_* (DW bits)"] --> DS["width converter<br/>DW -> 16 bit"]
  DS --> ARB["wb_arb<br/>CPU / DMA"]
  CPU --> ARB
  ARB --> IC["wb_intercon"]
```

- Needs: `OPT_DMA = 1` in `wb_sdio` (and the DMA registers 5 .. 7 in the bridge: they are 32 bit registers like the others, the high word is needed for an address above 64 KB), a
  converter from the DMA's data width to the 16 bit bus (or `DW = 16` if the controller allows it), a new `wb_arb` core, a grant path to the adapters.
- Gains: the controller's own multi-block logic (CMD18 streaming with both FIFOs, no CPU per block), **one command and one interrupt for a whole transfer**.
- Risks: the size (the LUT budget above: not measured, likely too large for the f11 and vm3), a 64 bit address and data path that is mostly unused, the least-known part of the
  fork (no test of the DMA exists in our bench), and the PDP-11 side: the DMA address is a **physical** 22 bit address while an RT-11 handler under XM (and the MMU CPUs, vm3 / f11)
  gets a virtual buffer address (the I/O of FB and SJ is below 56 KB and physical, XM is not): the handler needs the physical address (`.GVAL` / the `Q$BUFF` conventions of the XM
  handlers, not looked at).
- Effort (*estimate*): arbiter + testbench 2 to 3 days, bringing the DMA up in `wb_sdio_tb` (the model `mdl_sdio` and a memory model) 3 to 5 days, the handler 2 days, timing and
  place and route per CPU unknown.

### B. A small copy engine of our own (`wb_sdcopy`): FIFO to memory, no controller DMA

**Status (2026-12-28): written and simulated, see [wb-sdcopy.md](wb-sdcopy.md)** (register map, area of the builds: +295 .. +423 LUT, more than the 100 .. 200 estimated below; f11 and vm3 at 98 % CLS; not run on a board).

```mermaid
flowchart LR
  CT["sdio_top (OPT_DMA = 0)<br/>FIFOA / FIFOB"] -->|"32 bit read port, same as the bridge"| CP["wb_sdcopy<br/>address, count, 128 double words"]
  CP --> ARB["wb_arb"]
  CPU --> ARB
  ARB --> IC["wb_intercon"]
  CP -. "done: INT" .-> SD["wb_sdio CSR"]
```

- The engine does what the CPU loop does: after "block done" it reads the 32 bit words of the FIFO through the controller's own bus port (the same port the bridge uses; two users of
  it, so the bridge must yield while a copy runs) and writes 16 bit words with the byte order of the `FIFOAS` alias into the memory address of a register pair.
- Registers (in the free slots 12 .. 14 of the 16 register window, **not designed**, the register map is up to the owner): memory address (two words, 22 bit), word count, a
  control bit start / busy / done. The CSR gets a DMA-done source.
- Gains: small (a counter, an address register, a state machine: *estimate* 100 to 200 LUTs, the same order as `BSWAP`), works with the controller as it is, per sector the CPU only
  issues the command and starts the copy. Two sectors in flight (CMD18) with the two FIFOs is a second step.
- Costs: one interrupt (or a poll) per sector, not per transfer; the arbiter is the same as in A.
- Effort (*estimate*): engine + arbiter + testbench 3 to 4 days, handler 1 to 2 days.

### C. No bus master: a buffer window in block RAM

The controller (or the bridge) writes the sector into a 512 byte BSRAM that the CPU sees as memory (a `wb_mem`-like slave at an address in the I/O page or in the memory space),
and the CPU copies from it with `MOV (R0)+,(R3)+`, two instructions per word, no 32 bit sequence, no byte swap if the window is built in memory order. No arbiter, no DMA; the gain
over `FIFOAS` is small (the copy loop is the same speed as with `FIFOAS`, the bus access is the same) and the BSRAM budget is 39 % free. **Not recommended**: it solves
nothing `FIFOAS` did not.

### D. No hardware: the CPU only (steps 0 and 1 of section 1)

`FIFOAS`, the unrolled loop, divider 2 and a multi-block (CMD18) handler: **written** (2026-12-28, `SDMGO` / `SDMEV` / `SDMCP` of `rt11/SD.MAC`; docs/sdcard.md, section "CMD18 streams"). The tape does 966 KB/s, 2.6 times the first handler's 373 KB/s, with no new logic. The CPU stays busy during the transfer (the copy of a block takes 0.42 ms of the 0.53 ms).

## 4. Arbitration (A and B)

- **Priority.** The DMA master must not starve the CPU: a DMA cycle is at most a PSRAM miss (65 clocks), the CPU bus timers (vm2: 51 clocks) are covered by the grant (`MEM_GNT`)
  already. Options: fixed priority for the CPU with the DMA taking the cycles the CPU leaves (the CPU spends most of its time inside an instruction: the drain loop above is 8 instructions
  and 142 clocks per double word, about 18 clocks per instruction, so the bus is mostly free), or round robin per cycle.
- **Where the arbiter sits.** Before `wb_intercon` (two masters in, one out): `wb_arb` with `m0_*` (the adapter) and `m1_*` (the DMA), the grant `gnt_i` of the adapter is
  `m0_gnt`. The interconnect and all slaves stay as they are; only the PSRAM cache has to handle back-to-back accesses from both (it already handles the CPU's).
- **Byte selects and the T-11 / vm1 quirks** (vm1 has no bus timeout of its own, the T-11 has none: `DEFAULT_ACK`) are per adapter; the DMA master accesses only memory, so none of them applies.
- **Interrupt.** The DMA end is the existing `INT` of the CSR (the transfer end) or a new bit; the vector 0200, BR5 (`XIRQ`) stays.

## 5. Verification plan (for B; A needs more)

1. `wb_sdcopy_tb`: the controller model of `wb_sdio_tb` (`mdl_sdio`) and a memory model with random wait states; blocks read in both FIFO orders, aborted transfers, a write
   (CMD24) from memory; mutation checks of the byte order, the address increment and the count (as `wb_sdio_tb` does for `BSWAP`).
2. `wb_soc` simulation with the arbiter and the CPU running a loop that touches the same PSRAM lines as the DMA writes (data integrity, no lost writes, the cache's write-back).
3. The SIMH model of `wb_sdio` (fork `feat/pdp11-sdio-model`): the same registers, DMA writes to the simulated memory; `SD.SYS` runs against it before the board (`tools/simh/boot_test.sh`).
4. A timing tape (`sdtiming.s` mode 2) with the CPU free: how much of the CPU time remains (a counter loop that runs during the transfer).
5. The board: the f11 first (the largest, probably the hardest to place), then vm1 / vm2 / lsi / am4 / t11; vm3 last.

## 6. Recommendation

(Followed: D first, then B; A was not needed. The measured gain of D and B is in [sdcard.md](sdcard.md) and [wb-sdcopy.md](wb-sdcopy.md): the CPU time left during a stream, 7.6 % with the CPU copy and 69.9 % with the engine, on the f11 board.)

1. Do **D** first (multi-block in the handler). It is the largest gain per effort and needs no logic. Measure.
2. If the CPU time during a transfer matters, build **B** (small engine). Decide the register map with the owner first (`AGENTS.md`: no invented register maps), and check the LUT
   budget with a build of `vm2` and `f11` (the f11 is at 95 % CLS now).
3. Take **A** only if the multi-block, no-interrupt-per-sector transfer is wanted *and* the LUT budget allows the 64 bit DMA: elaborate `sdio_top` with `OPT_DMA = 1` for the Gowin
   first and read the report; it can be done in an afternoon without any other change.
4. The cpu11 models need no change for any of these; a hardware DMA request as in the original bus (`DMR` / `DMG`) would be a separate change in the cpu11 repo and is not needed here.

## 7. Open questions (for the owner), with the answers

Answered 2026-12-28: both the speed and the CPU time matter; the engine is built for all the CPUs (the f11 and vm3 fit, at 98 % of the CLS on the Nano 9K); the register map is the engine's own (section 3B, accepted, [wb-sdcopy.md](wb-sdcopy.md) section 2); `SD.SYS` stays FB / SJ only (no XM). The questions as they were asked:

- Is the goal speed, or the CPU time during a transfer? (Section 1 says: speed is mostly won without DMA.)
- Which CPUs must get the DMA? (If the f11 and vm3 are required, the LUT budget decides.)
- A register map for the engine (section 3B) or the controller's own registers (3A)?
- RT-11 XM: should `SD.SYS` support it (physical buffer addresses)? Today `SD.SYS` is FB / SJ only, XM is not supported.

## 8. Summary

| Option | What | State |
|--------|------|-------|
| D | multi-block reads as one CMD18, `FIFOAS` drain | built in `SD.SYS`: 373 to 519 KB/s raw, 966 KB/s with 16-sector streams |
| B | the copy engine of `wb_sdio` + `wb_arb` | built ([wb-sdcopy.md](wb-sdcopy.md)): the CPU has 69.9 % of its time left in a stream instead of 7.6 % |
| A | the controller's own DMA (`OPT_DMA = 1`) | not built (width converter, 64-bit port, LUT budget) |
| C | a buffer window in block RAM | not built |
