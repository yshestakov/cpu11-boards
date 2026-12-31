# The embedded PSRAM of the Tang Nano 9K (`lib/wb_psram`)

The GW1NR-9C of the Tang Nano 9K has two dies of 32 Mbit PSRAM in the package. They are **Winbond W955D8MBYA HyperRAM** dies (x8, 1.8 V, HyperBus: CK / CK#, CS#, RESET#, RWDS and DQ[7:0]
per die, double data rate, up to 166 MHz). The Gowin "PSRAM Memory Interface HS" IP (IPUG525) could not be used here: its generated Verilog is an encrypted netlist that the installed `gw_sh`
(1.9.8.11) does not read (`EX3937 Instantiating unknown module '~psram_top.PSRAM_Memory_Interface_HS_Top'`, also for the example project of Gowin) and the IDE that makes it cannot be run on this host.
So the controller was **written from the datasheet** of the die (`W955D8MBYA`, revision A01-001, in `~/work/sipeed/w955d8/`); the open source controller
[zf3/psram-tang-nano-9k](https://github.com/zf3/psram-tang-nano-9k) (Apache-2.0) was read only as an independent cross check of the pin names and the Gowin DDR primitives, nothing was copied.
No vendor IP is needed.

```mermaid
flowchart LR
    SoC["wb_soc<br/>(MEM_EXT = 1, 16 bit Wishbone)"] --> C["wb_psram<br/>cache: 2**CACHE_AW lines of 16 bytes,<br/>write-back, victim buffer, image copy"]
    C --> E["psram_hb<br/>HyperBus transaction engine<br/>(CA, latency, burst of 8 words)"]
    E -- "fabric form: one value per edge" --> P["psram_io_gw<br/>ODDR / IDDR + tristates<br/>CK from clk_ps (+90 degrees)"]
    P --> M["die 0: W955D8MBYA<br/>4 MB (die 1 not used)"]
```

## What the controller does

- **One die, 4 MB**: DQ[7:0], RWDS[0], CK[0] / CK#[0], CS#[0], RESET#[0]; the second die is kept deselected (CS# high, CK idle). 4 MB are the 22-bit physical space of the PDP-11.
- **One clock** for the SoC and the memory (`wb_clk_i`, 22.5 .. 31.5 MHz in the targets; the latency of 3 clocks of CR0 is for up to 83 MHz by the datasheet, the Fmax of the vm2 is the limit); the clock of the memory CK is the same clock shifted by 90 degrees
  (`CLKOUTP` of the rPLL, `NANO9K_PLL_PSDA "0100"`), so the edges of CK are in the middle of the data bits. No clock domain crossing.
- **Start** (datasheet 11.2.4, 11.2.5): RESET# low for 1024 clocks, 170 us (tVCS 150 us), a register write of **CR0 = `h8FEF`** (50 ohm, **latency 3 clocks, fixed latency** = always two latency counts, wrapped burst 32 bytes),
  a read of **ID0** (`h005F`: Winbond, 32 Mbit; `id_o`; the panel LED "memory ready" and the `calib` flag of the host tool need it), then the image (`MEMF`, `IMG_WORDS` words of the program) is copied into the array
  line by line and `ready_o` goes high; until then the SoC is held by `ext_ready`.
- **Transactions** (`psram_hb`): CA of three clocks (`CA[47]` read, `CA[46]` register space, `CA[45]` linear burst, `CA[33:16]` and `CA[2:0]` the word address), `2 * lc` clocks of latency, then
  the words, one per clock, the first byte of a word (bits 7:0, the even byte address) on the rising, the second on the falling edge of CK. Fixed latency means RWDS is always high in the CA phase and the
  controller never looks at it; during a write RWDS is the byte mask (high = not written). A cache line is one burst of **8 words (16 bytes)**: 3 + 6 + 8 clocks plus the end of the transaction, `tCSM` (4 us) is
  never near; CS# stays high 3 clocks between transactions (tRWR 36 ns).
- **Cache** (`wb_psram`, the structure of `wb_sdram_gw`): direct mapped, write-back, write-allocate, 16-byte lines (`CACHE_AW` 7: 128 lines, 2 KB in BSRAM), a miss reads the line
  (the request is answered when its word arrives) and writes a dirty victim in the background; a request dropped by the master (a bus timeout of the CPU) is not answered and a dropped write is not done.
  The ports and statistics (`lat_max`, `cnt_slow`, `cnt_hit`, `cnt_miss`, `cnt_evict`) are those of `wb_sdram_gw`. The registers of the memory are accessed only at the start.

## The pins (`psram_io_gw`)

The pins are "virtual" ports with names the Gowin tool knows (`O_psram_ck[1:0]`, `O_psram_ck_n`, `O_psram_cs_n`, `O_psram_reset_n`, `IO_psram_rwds[1:0]`, `IO_psram_dq[15:0]`); no `.cst` entries.
Facts found with a probe design on the board (not kept in the repository) (31.5 MHz) and kept in the design:

- an `ODDR` and an `IDDR` on one pin must have the same clock (`CK0012 ... different control net`), so DQ, RWDS and CS# are driven and sampled on `clk` and only CK uses `clk_ps`;
  the sampling point relative to CK is therefore set by the phase of `clk_ps`: 90 and 135 degrees read and write correctly, 180 reads (pairs shifted by a clock), 45, 0 and 270 degrees failed (the 270 degree case, `1100`, was not understood further). 90 is used;
- the samples come late: the byte that the FPGA itself drives on DQ is seen on the `IDDR` five clocks after the register that holds it. The first byte of a read word is `q1` (falling edge) of a clock,
  the second `q0` of the next one, the word is complete 7 clocks after the position of its beat (`RD_OFF = 7`; a register read answers one clock earlier); **these values (`PAIR` 1, `RD_OFF` 7, CK 90 degrees) were measured at 22.5 .. 36 MHz and are not constants: from 40.5 MHz up (to 49.5 MHz, the highest tried) the pairing is the other one, see below**;
- the read of ID0 gives `h005F`, CR0 reads back `h8FEF`, writes and reads of 8-word bursts agree.

The testbench (`--target=sim`, Icarus; `fusesoc` needs `make`, otherwise run `iverilog -g2005 tb/gowin_io_models.v tb/hyperram_x8.v rtl/psram_io_gw.v rtl/psram_hb.v rtl/wb_psram.v tb/wb_psram_tb.v` in `lib/wb_psram`)
uses `tb/hyperram_x8.v`, a model of the die written from the datasheet (CA decoding, latency counts, RWDS, masks, registers, **and the checks tCSM, tRWR, tVCS, CK idle level, a CA cut short**), a model of the
`ODDR` / `IDDR` with the extra pipeline of the board (`NPIPE = 3`) and `tb/wb_psram_tb.v`: ID and CR0, the image, 15000 random 16-bit and byte accesses with 8 cache lines (4500 misses, 1700 write-backs),
the whole 4 MB, dropped requests: **PASS**. The timing in the model is the datasheet's, the extra pipeline is the measured one, so the testbench proves the logic, not the delays of the pads.

## Results on the board

`boards/nano9k` target `psram_test_31_5` (no CPU: `wb_psram` + `wb_hostmem` on channel 0 of the link, `tools/ddr3_test.py --id PS --clock 31.5 --mem-bytes 0x400000 suite`):

```
spot checks over the 4 MB          OK    (21 addresses, 8 words each, one per address bit)
sequential 1M words (2 MB)         OK    errors 0   write 7.2 MB/s   read 7.4 MB/s     (limited by the host link)
stride 8 words (a miss per word)   OK    errors 0   write 0.9 MB/s (2.1 us/word)  read 1.9 MB/s (1.0 us/word)
stride 4096 words (8 KB: conflicts) OK   errors 0
sequential 1M words at the top     OK    errors 0
final: 3670326 hits, 1179674 misses, 589838 write-backs, longest access 65 clocks (2.06 us)
```

With the vm2 (`boards/nano9k` targets `vm2_psram_<MHz>` and `vm2_psram_mem_<MHz>`, RAM window 64 KB, 2 KB cache, the program is copied from `test.mem` into the PSRAM at the start):

| target | clock | Fmax of the build | result on the board |
|---|---|---|---|
| `vm2_psram_22_5` | 22.5 MHz | 26.2 MHz | `board_link_test.py --chunk 32` 9/9 |
| `vm2_psram_27` | 27 MHz | 27.2 MHz | link test 9/9 |
| `vm2_psram_mem_22_5`, `vm2_psram_mem_27` | 22.5, 27 MHz | 29.3, 28.3 MHz | the memory test prints `MWVOK` (27 MHz: 6 runs of 6 after 5 warm and one power reset; 22.5 MHz one run) |
| `vm2_psram_31_5`, `vm2_psram_mem_31_5` | 31.5 MHz | 28.6 / 23.1 MHz | **the timing report is below the clock, but both run**: link test 9/9, `MWVOK` 9 of 9 (8 warm resets and a power reset). The report is pessimistic for this build; not a margin to rely on |
| `vm1_psram_22_5`, `vm1_psram_27`, `vm1_psram_31_5`, `vm1_psram_36` | 22.5 .. 36 MHz | 42.2, 43.1, 42.5, 39.7 MHz | link test 9/9 (31.5: the first try died on the bridge, the second passed) |
| `vm1_psram_mem_22_5`, `vm1_psram_mem_31_5` | 22.5, 31.5 MHz | 41.6, 41.0 MHz | `MWVOK` (one run each) |
| `vm1_psram_40_5` | 40.5 MHz | 43.5 MHz | link test 9/9 **with the capture of 40.5 MHz** (`PAIR 0`, CK 135 degrees; see "The read capture depends on the clock" below). With the settings of 31.5 MHz it fails: the CPU prints nothing |

The panel (`cpu11_panel.py info`): `memory PSRAM 4 MB, window 64 KB, clock 27 MHz`, `cache 2 KB, 128 lines of 16 bytes, BL 8` (memory type 4 of the memory record, [panel.md](panel.md)).

The longest access, a miss behind a dirty line, is 65 clocks; the bus timers of the CPUs (vm2: 51 clocks) are covered by `MEM_GNT` (the grant of the CPU is withdrawn while the memory has not answered, the timer stands still).

## Speed of the RAM measured with `wb_timer` (vm1, 2026-12-25)

`lib/soc/tst/vm1_psrambench.s` (built by `lib/soc/tst/build_bench.sh` with `pdp11-aout-as` / `-ld` of the `binutils-pdp11-cross` package and `mkmem.py`; image flag `image_vm1_psrambench`)
runs on the vm1 and reads the counters of `wb_timer` (`NANO9K_TIMER`, 17777500: clock cycles and bus cycles of the CPU, one atomic read each) before and after each loop; the targets are
`vm1_psram_bench_22_5`, `_31_5` and `_36`. It prints `<test> <clock cycles> <bus cycles>` in hex. 24576 words (48 KB, `020000 .. 0157776`) in each test, cache 2 KB (128 lines of 16 bytes):

| test | what | clock cycles | bus cycles | clk / bus cycle | clk / data word |
|---|---|---|---|---|---|
| N | register moves only (loop and instruction fetch) | 362802 | 39961 | 9.08 | - |
| H | read, in a 512 byte loop, all hits | 557971 | 58777 | 9.49 | 22.7 |
| R | read sequentially, a miss every 8 words | 640349 | 58393 | 10.97 | 26.1 |
| V | write, in the same 512 byte loop, all hits | 851996 | 58777 | 14.50 | 34.7 |
| W | write sequentially (a line is read, the previous dirty one written back) | 965227 | 58393 | 16.53 | 39.3 |
| S | read one word of every line (3072 reads, each a miss) | 204422 | 13465 | 15.18 | - |

The counts of the cycles are the same at 22.5, 31.5 and 36 MHz (checked with the first version of the program, without V, whose other numbers are the same): all the delays are in clocks of the SoC (the PSRAM runs on it), the time is `clocks / KHZ`
(`K 7B0C` = 31500 kHz). The bus cycles agree with the instructions (the instruction fetches plus 24576 data words), so the counters are right.

What it says (31.5 MHz, one clock is 31.7 ns):

- **The CPU is the limit, not the PSRAM.** The vm1 needs about 9 clocks per bus cycle even with nothing but register moves (N); a read from a cache hit costs 22.7 clocks per word including the fetch of the instruction,
  that is 2.8 MB/s of data.
- **A read miss costs 26.8 clocks per line of 16 bytes** (R minus H, 3072 lines; 0.85 us). If the CPU did nothing else, a line is filled at `16 B / 26.8 clk` = **18.8 MB/s** (0.6 byte per clock), 7 % below the
  peak of the interface at the clock (16-bit per clock would be 2 B/clk) because of the 3 clocks of CA, 6 of latency and the end of the burst. Sequential read with the cache: 2.4 MB/s seen by the vm1 (6 % under the hit speed).
- **A write costs 12 clocks more than a read even in the cache** (V minus H: the write cycle of the CPU and of the bus), and a write miss 36.9 clocks more than a write hit (W minus V: the read of the line, the
  write-back of the previous one waited for by the next miss). 1.6 MB/s sequentially.
- A read of single words, one miss each (S), takes 66.5 clocks per word with the instructions, 2.1 us.

The earlier host measurement (`tools/ddr3_test.py`, 7.2 MB/s) was limited by the serial link, not the memory. The test does not separate the CPU from the cache; a bus master faster than the vm1 would show more of
the 18.8 MB/s line fill rate.

### The same on the vm2

`lib/soc/tst/vm2_psrambench.mem` is the same program with the start of the vm2 (`build_bench.sh` assembles `vm1_psrambench.s` with `--defsym VM2=1`; image flag `image_vm2_psrambench`, targets
`vm2_psram_bench_22_5` and `_31_5`; the 31.5 MHz build has Fmax 30.0 MHz in the report and ran). Same loops, same cache; cycle counts are the same at 22.5 and 31.5 MHz:

| test | clock cycles | bus cycles | clk / bus cycle | clk / data word | vm1 clocks / vm2 clocks |
|---|---|---|---|---|---|
| N | 212164 | 43033 | 4.93 | - | 1.71 |
| H | 341163 | 61849 | 5.52 | 13.9 | 1.64 |
| R | 428870 | 61465 | 6.98 | 17.5 | 1.49 |
| V | 321824 | 61849 | 5.20 | 13.1 | 2.65 |
| W | 452386 | 61465 | 7.36 | 18.4 | 2.13 |
| S | 160836 | 13849 | 11.61 | - | 1.27 |

- The vm2 needs 4.9 clocks per bus cycle without data (the vm1: 9.1), so it is 1.5 to 1.7 times faster on reads; it makes a few more bus cycles (prefetch of the instruction stream: 43033 against 39961 in N).
- **A line fill costs 28.6 clocks** (R minus H; the vm1: 26.8): the memory, not the CPU, now is 28.6 / 428870 * 3072 = 20 % of the time of a sequential read, and the hit rate matters more:
  a read that misses every 8th word is 26 % slower than the same read in the cache (the vm1: 15 %). The vm2 sees `16 B / 28.6 clk` = 17.5 MB/s at 31.5 MHz while it fills (a bit less than the vm1's estimate, the engine is the same).
- **A write hit is not slower than a read hit on the vm2** (V 13.1 clk per word, H 13.9; the reason was not looked into); the vm1 pays 12 clocks more for it. A write miss costs 42.5 clocks more than a hit (the read of the line and the
  write-back of the previous one; the vm1: 36.9).
- At 31.5 MHz the vm2 reads 24576 words in 13.6 ms (3.6 MB/s) and writes them in 14.4 ms (3.4 MB/s) from the PSRAM through the cache.


### The same on the vm3

The vm2 image runs on the vm3 as it is (the vm3 starts through the vector 024 / 026, which the image sets too); targets `vm3_psram_bench_22_5` and `_31_5` (flag `cpu_vm3`, RAM window 64 KB as before; the builds have Fmax 25.7 and
26.2 MHz in the report, below the 31.5 MHz clock, and ran, as the vm2 does). Cycle counts are the same at both clocks, apart from N (212193 at 31.5 and 212222 at 22.5 MHz against 212164 on the vm2: they differ by tens of clocks).

| test | clock cycles | bus cycles | clk / bus cycle | clk / data word | vm2 clocks / vm3 clocks |
|---|---|---|---|---|---|
| N | 212193 | 43034 | 4.93 | - | 1.00 |
| H | 501023 | 61850 | 8.10 | 20.4 | 0.68 |
| R | 578802 | 61466 | 9.42 | 23.6 | 0.74 |
| V | 426472 | 61850 | 6.90 | 17.4 | 0.75 |
| W | 546841 | 61466 | 8.90 | 22.3 | 0.83 |
| S | 168075 | 13850 | 12.14 | - | 0.96 |

- With register moves only the vm3 is as fast as the vm2 (4.93 clocks per bus cycle), but **every data access costs about 6.5 clocks more** (H 20.4 against 13.9 clocks per
  word): a read hit takes 8.1 clocks per bus cycle on the vm3. The reason (the MMU path of the vm3 or its bus protocol) was not looked into; it is not the memory, a hit does not touch the PSRAM.
- A line fill costs 25.3 clocks (R minus H; vm2: 28.6, vm1: 26.8), a write miss 39.2 more than a write hit (vm2: 42.5). So the memory part is the same on all three; the vm3 differs only in the CPU.
- A write hit is 3 clocks per word cheaper than a read hit (V against H), as on the vm2.
- At 31.5 MHz the vm3 reads 24576 words in 18.4 ms (2.7 MB/s) and writes them in 17.4 ms (2.8 MB/s); the vm2 does 3.6 and 3.4 MB/s, the vm1 2.4 and 1.6 MB/s.

### The other CPUs: lsi, am4, f11, t11, and all seven together

The same program on the lsi, am4 and f11 (the vm2 image: they start through the vector 024 / 026) and on the t11 (the vm1 image: the t11 executes the word at address 0); targets
`<cpu>_psram_bench_22_5` and `_31_5` (f11: GPIO window as on the 20K, t11: `CPU_REGS 2`, `ACK_UNMAPPED`, `START 5`). All four **ran at 22.5 and 31.5 MHz** and print the same cycle counts at both
(the first counts differ by tens of clocks, the setup of the counters). The reports say Fmax 34.2 / 36.1 / 37.7 / 30.1 MHz at 22.5 and 33.5 / 33.3 / 32.9 / 31.5 MHz at 31.5 MHz (lsi / am4 / f11 / t11), so these builds
meet the 31.5 MHz clock; the vm2 (30.0) and vm3 (26.2) do not and run anyway.

Clocks per data word (24576 words, 31.5 MHz; N is the loop with register moves, per bus cycle; "line" is the extra cost of a line fill or of a miss with a write-back):

| CPU | N, clk / bus cycle | read, hits (H) | read, sequential (R) | write, hits (V) | write, sequential (W) | read miss, clk / line (R-H) | write miss, clk / line (W-V) | read | write |
|---|---|---|---|---|---|---|---|---|---|
| vm1 | 9.1 | 22.7 | 26.1 | 34.7 | 39.3 | 26.8 | 36.9 | 2.42 MB/s | 1.60 MB/s |
| vm2 | 4.9 | 13.9 | 17.5 | 13.1 | 18.4 | 28.6 | 42.5 | 3.61 MB/s | 3.42 MB/s |
| vm3 | 4.9 | 20.4 | 23.6 | 17.4 | 22.3 | 25.3 | 39.2 | 2.67 MB/s | 2.83 MB/s |
| lsi | 10.2 | 19.7 | 22.9 | 21.7 | 26.5 | 25.8 | 38.5 | 2.75 MB/s | 2.38 MB/s |
| am4 | 7.8 | 19.8 | 23.3 | 25.8 | 30.6 | 28.0 | 38.5 | 2.70 MB/s | 2.06 MB/s |
| f11 | 10.5 | 22.1 | 25.3 | 26.1 | 30.6 | 25.8 | 36.4 | 2.49 MB/s | 2.06 MB/s |
| t11 | 14.1 | 29.1 | 32.3 | 35.1 | 39.6 | 25.4 | 36.1 | 1.95 MB/s | 1.59 MB/s |

The raw counts (clock cycles N / R / W / H / V / S): lsi `630EE 899AE 9EEAD 76407 820BC 2D7C3`, am4 `4BCF3 8BD81 B77B5 76DAB 9AA1D 2D8DE`, f11 `66D0D 97D54 B7908 84825 9C4CE 30B4B`,
t11 `89565 C1ECC EDB37 AEDBC D2A62 3A7E2` (hex). Bus cycles: the lsi, am4, f11 and the vm1 make 39961 in N and 58393 in R, the vm2 and vm3 43033 and 61465.

- **The memory part is the same for all seven**: a read miss costs 25.3 to 28.6 clocks per line (0.8 to 0.9 us at 31.5 MHz) whatever the CPU, and a write miss 36 to 42 clocks more than a write hit. The differences between the CPUs are the
  CPUs'. Their order for a sequential read: vm2 (3.6 MB/s), lsi, am4, vm3, f11, vm1, t11 (1.95 MB/s, the slowest, 4.9 times the register-move cost of the vm2).
- **The t11 makes two bus cycles for every write** (0x1441D bus cycles in W and 0x1459D in V against 0xE41D and 0xE59D in R and H: 24576 more): it reads the word before it writes it. No other CPU does.
- **Write hits cost more than read hits on the lsi, am4, f11, t11 and vm1** (by 2 to 12 clocks per word); the vm2 and vm3 make a write hit cheaper than a read hit.
- The PI program and the link test are in the next section; the memory test (`MWVOK`) was not run on these four.

### PI program and link test on the lsi, am4, f11 and t11

Targets `<cpu>_psram_<MHz>` (the PI program of the CPU; the t11 its test program; f11 with the 2 MB RAM window of the 20K, the others 64 KB), `boards/nano9k/board_test.sh link` (`board_link_test.py --chunk 32`, the t11 with `--program t11`): echo of 20000 random bytes, warm and power reset
over the link, the banner, the PI digits (the t11: its echo test):

| target | Fmax in the report | link test |
|---|---|---|
| `lsi_psram_22_5` / `_31_5` | 36.3 / 37.3 MHz | 9/9 (22.5: the first run failed on every check, even the echo of the multiplexer, with a link that had synchronised; the repeat passed) |
| `am4_psram_22_5` / `_31_5` | 33.4 / 32.8 MHz | 9/9, 9/9 |
| `f11_psram_22_5` / `_31_5` | 37.2 / 36.9 MHz | 9/9, 9/9 |
| `t11_psram_22_5` / `_31_5` | 31.7 / 29.0 MHz | 9/9, 9/9 (the 31.5 MHz build is below the clock in the report and runs) |

The vm3 (`vm3_psram_22_5`, `_31_5`, 2 MB RAM window as on the 20K, Fmax 26.3 and 25.8 MHz: the 31.5 MHz build is below the clock in the report): the link test passes **9/9 at both clocks**.
So **all seven CPUs run the PI program or (t11) the test program from the PSRAM** with the link test 9/9.

### The memory test (`MWVOK`) on the other CPUs

Targets `<cpu>_psram_mem_31_5` (`vm2_memtest` image for the vm3, lsi, am4, f11, the `vm1_memtest` image for the t11; 64 KB window), Fmax in the report 25.7 / 35.2 / 31.7 / 37.1 / 30.8 MHz (vm3 / lsi / am4 / f11 / t11):
**`MWVOK` on all five** (one run each after the load; the vm1 and vm2 ran it earlier).

### `wb_dbg` with the PSRAM: it does not fit on every CPU

Targets `<cpu>_psram_dbg_31_5` (`NANO9K_DEBUG 1`: the debug module `wb_dbg` on channel 4 and its demo image; only built to see the resources, **not loaded**). The GW1NR-9C has 8640 LUT4 / ALU / SSRAM (the "logic" count):

| CPU | logic with `wb_dbg` | of 8640 | CLS | FF | logic without (31.5 MHz) | `wb_dbg` costs | Fmax in the report (31.5 MHz target) | result |
|---|---|---|---|---|---|---|---|---|
| am4 | 6848 | 79 % | 91 % | 3305 | 3213 | 3635 | 33.4 MHz | fits |
| lsi | 7537 | 87 % | 95 % | 3503 | 3873 | 3664 | 31.7 MHz | fits, no margin |
| t11 | 7485 | 86 % | 95 % | 3474 | 3904 | 3581 | 31.0 MHz | fits, below the clock |
| vm1 | 7749 | 89 % | 97 % | 3536 | 4069 | 3680 | 32.7 MHz | fits |
| vm2 | 7907 | 91 % | 97 % | 3708 | 4283 | 3624 | **18.5 MHz** | fits, but timing is far below the clock |
| f11 | 9228 (synthesis) | **107 %** | - | - | 5558 | 3670 | - | **does not fit** (`RP0006`: 9228 logic against 8640) |
| vm3 | 9500 (synthesis) | **110 %** | - | - | 5872 | 3628 | - | **does not fit** (9500 against 8640) |

- `wb_dbg` costs about **3600 logic elements (42 % of the device)** on every CPU (the same module; 66 to 86 of them SSRAM). Together with the PSRAM controller, the link and the CPU it leaves 3 to 21 % of the logic free on the CPUs that fit,
  and routing at 95 to 97 % of the CLS is why the vm2 (18.5 MHz) and the t11, lsi are at or below the clock.
- **The vm3 and f11 cannot have `wb_dbg` with the PSRAM** (nor, likely, with the BSRAM RAM: the CPU is 5500 to 5900 logic elements); to fit they would need a smaller debug module or no 2 KB cache and link features. Not tried.
- Nothing of the above was run on the board; the `dbg` numbers are build reports only. Only the am4 and vm1 builds reach the 31.5 MHz clock in the report.

### FPGA resources (GW1NR-9C: 8640 LUT4, 6480 registers, 4320 CLS, 26 BSRAM, 2 PLL)

From `project.rpt.txt` of the Gowin build (place and route report, 31.5 MHz targets; the 22.5 MHz builds differ by tens of LUTs). "Logic" counts LUT, ALU and the 16-bit RAM (SSRAM) cells together; BSRAM are blocks of 18 Kbit.

| design | logic | LUT4 | ALU | SSRAM | registers (FF) | CLS | BSRAM (of 26) | IOLOGIC |
|---|---|---|---|---|---|---|---|---|
| vm2, 16 KB in the BSRAM (`vm2_mux_31_5`, no PSRAM) | 3011 (34 %) | 2511 | 212 | 48 | 1012 | 43 % | 8 (30 %) | 0 % |
| PSRAM bring-up (`psram_test_31_5`, no CPU) | 2515 (29 %) | 1937 | 362 | 36 | 1510 | 38 % | 2 (7 %) | 20 % |
| vm1 PSRAM | 4069 (47 %) | 3211 | 438 | 70 | 1787 | 59 % | 5 (19 %) | 20 % |
| vm2 PSRAM | 4283 (49 %) | 3538 | 445 | 50 | 1950 | 64 % | 5 (19 %) | 20 % |
| vm3 PSRAM | 5872 (67 %) | 5098 | 474 | 50 | 2824 | 87 % | 5 (19 %) | 20 % |
| lsi PSRAM | 3873 (44 %) | 3147 | 426 | 50 | 1755 | 59 % | 7 (26 %) | 20 % |
| am4 PSRAM | 3213 (37 %) | 2426 | 439 | 58 | 1557 | 48 % | 9 (34 %) | 20 % |
| f11 PSRAM | 5558 (64 %) | 4796 | 462 | 50 | 2565 | 83 % | 9 (34 %) | 20 % |
| t11 PSRAM | 3904 (45 %) | 3173 | 431 | 50 | 1725 | 58 % | 5 (19 %) | 20 % |

- The controller with the cache and the pins costs about 1500 LUT, 360 ALU, 1500 registers, 2 BSRAM (the 2 KB cache) and 20 IOLOGIC (12 ODDR, 8 IDDR) (the bring-up design minus the link and the host memory port).
  The BSRAM that held the 16 KB RAM of the vm2 (8 blocks) is free: a PSRAM design uses 5 blocks for the vm1 / vm2 / vm3 / t11 (cache, register RAM, link FIFOs), 7 to 9 for the lsi, am4, f11 (more blocks for their own ROM / RAM; not looked into which).
- **The vm3 (87 % CLS) and f11 (83 %) are the full ones**; with `wb_dbg` or more peripherals they would not fit without the PSRAM replaced by the BSRAM RAM or other savings. The vm1, vm2, lsi, am4 and t11 leave 35 to 60 % of the CLS.

### The read capture depends on the clock: 40.5 MHz needs `PAIR 0` and CK at 135 degrees

The vm1 did not work at 40.5 MHz (CPU silent after the load; the echo of the multiplexer worked). The bring-up design `psram_test` shows it without a CPU: `tools/ddr3_test.py` reported `calibrated False` (the ID0 read is not `005F`) at 40.5 MHz for
CK phases 90, 112.5 and 135 degrees, while the same design at 31.5 and **36 MHz calibrates** (positive control `psram_test_36`, with the settings of 31.5 MHz). The likely cause (not measured) is the read path: the delay from the pad to the IDDR is a fixed time,
so with a shorter clock period (24.7 ns) the returning data fall into the other half of the clock than at 31.7 ns, and the pairing of the two bytes of a word (`psram_io_gw` `PAIR`) changes.

Sweep of the real controller at 40.5 MHz, `psram_test_40_5_n_p<PSDA>_a<PAIR>_o<RD_OFF>` (the ID0 gate of the host test off, `test 0 65536` = write and read back 65536 words; `NANO9K_PS_PAIR`, `NANO9K_PS_RDOFF`, `NANO9K_PS_NOGATE`):

| CK phase (PSDA) | PAIR | RD_OFF 6 | RD_OFF 7 | RD_OFF 8 |
|---|---|---|---|---|
| 90 degrees (`0100`) | 0 | 65536 errors | 6903 errors (marginal) | 65504 errors |
| | 1 | 65536 | 65536 | 65504 |
| 135 degrees (`0110`) | 0 | 65536 | **0 errors** | 65504 |
| | 1 | 65536 | 65536 | 65504 |

With `PAIR 0`, `RD_OFF 7` the phases 112.5 (`0101`), 135 (`0110`) and 157.5 degrees (`0111`) pass (0 errors in 65536 words), 90 degrees has 10 % errors and 180 degrees (`1000`) fails: the window is about three steps wide and 135 degrees is its middle.
So the settings for 40.5 MHz are **`PAIR 0`, `RD_OFF 7`, `PSDA "0110"`** (`PSRAM_HIGH` in `gen_targets.py`; the 22.5 .. 36 MHz targets keep `PAIR 1`, 90 degrees). `psram_test_40_5` (with the ID0 gate) calibrates, its suite is **ALL OK** (spot checks, 1M words
sequential 9.3 / 9.5 MB/s, strides, top of the memory, 0 errors), **`vm1_psram_40_5` passes the link test 9/9**; `vm1_psram_31_5` and `vm1_psram_36`, rebuilt with the new macros, still pass it (no regression).
The 36 MHz limit given above was only the limit of what was tried; for the clocks above 40.5 MHz see the section on 45 and 49.5 MHz below (tried with the lsi, am4 and f11, not with the vm1, whose Fmax is 40..43.5 MHz). Other CPUs at 40.5 MHz were not run (their Fmax is 25..37 MHz).

### lsi, am4 and f11 at 36 and 40.5 MHz

Targets `<cpu>_psram_36` and `_40_5` (PI program, the 2 MB window of the f11 as before; 40.5 MHz with the capture of the section above: `PAIR 0`, CK 135 degrees, 36 MHz as the lower clocks). Link test (`board_link_test.py --chunk 32`):

| target | Fmax in the report | clock | link test |
|---|---|---|---|
| `lsi_psram_36` / `_40_5` | 36.1 / 37.0 MHz | 36 / 40.5 MHz | 9/9, 9/9 |
| `am4_psram_36` / `_40_5` | 36.0 / 32.7 MHz | 36 / 40.5 MHz | 9/9 (the first run failed on every check including the multiplexer echo, as `lsi_psram_22_5` once did; the repeat passed), 9/9 |
| `f11_psram_36` / `_40_5` | 37.2 / 38.5 MHz | 36 / 40.5 MHz | 9/9, 9/9 |

All three run **above the Fmax of their timing report** at 40.5 MHz (lsi 37.0, am4 32.7, f11 38.5), as the vm2, vm3 and t11 do at 31.5 MHz: the report is not a margin. The limit of these CPUs on the 9K was **not found**, the highest clock tried is 40.5 MHz; the PSRAM
capture was swept at 40.5 MHz (above it see the next section). The benchmark and the memory test were not repeated at these clocks.

### 45 and 49.5 MHz: the same capture, lsi, am4 and f11 run

Sweep of the read capture with the real controller (`psram_test_<MHz>_n_p<PSDA>_a<PAIR>_o7`, `RD_OFF 7`, ID0 gate off, `test 0 65536`; PSDA 0100/0110/1000/1010 x PAIR 0/1):

| CK phase (PSDA) | PAIR | 45 MHz | 49.5 MHz |
|---|---|---|---|
| 90 degrees (`0100`) | 0 | 0 errors | 0 errors |
| 135 degrees (`0110`) | 0 | 0 errors | 0 errors |
| 180 (`1000`), 225 degrees (`1010`) | 0 | 65535 errors (reads `ffff`) | 65535 errors |
| any of the four | 1 | 65536 errors | 65536 errors |

So `PAIR 0` stays right up to 49.5 MHz and the window is at least two steps wide (90 and 135 degrees pass, the 112.5 degree step between them was not run); **135 degrees (`0110`) was taken as at 40.5 MHz**, `PSRAM_HIGH` now covers 40.5, 45 and 49.5 MHz. `RD_OFF` 6 and 8 were not tried (7 works). The gated `psram_test_45` and `psram_test_49_5` calibrate and their suite is **ALL OK**
(2 MB sequential 10.3 / 10.6 MB/s at 45 MHz and 11.3 / 11.6 MB/s at 49.5 MHz write / read, strides, top of the memory, 0 errors).

| target | Fmax in the report | clock | link test |
|---|---|---|---|
| `lsi_psram_45` / `_49_5` | 39.0 / 37.4 MHz | 45 / 49.5 MHz | 9/9, 9/9 |
| `am4_psram_45` / `_49_5` | 35.1 / 31.8 MHz | 45 / 49.5 MHz | 9/9, 9/9 |
| `f11_psram_45` / `_49_5` | 39.3 / 30.4 MHz | 45 / 49.5 MHz | 9/9, 9/9 |

Each ran once. All six run well above the Fmax of their reports (up to 1.6 times for the f11 and am4 at 49.5 MHz), so the limit of these CPUs on the 9K was again **not found**; 49.5 MHz is the highest clock with a ratio of the PLL tried here (54 MHz is the next in `RATIO`). The benchmark and the memory test were not run at these clocks.

## Summary

| Question | Answer |
|----------|--------|
| What | `lib/wb_psram`: a HyperBus controller written from the W955D8MBYA datasheet (the Gowin IP cannot be used: an encrypted netlist `gw_sh` does not read), die 0 only (4 MB), a write-back cache of 2 KB, image copy at the start |
| Result | all seven CPUs run from it on the Tang Nano 9K: PI / link test 9/9 and `MWVOK` at 22.5 and 31.5 MHz; vm1 up to 40.5, lsi, am4 and f11 up to 49.5 MHz (the CPU limit was not found: they run well above the Fmax of the reports) |
| Capture | above 36 MHz the read capture changes (`PAIR 0`, CK at 135 degrees); `PSRAM_HIGH` in `gen_targets.py` |
| `wb_dbg` | `<cpu>_psram_dbg_31_5` built only; does not fit on the vm3 and f11 |
| Not done | die 1, a clock above 49.5 MHz |
