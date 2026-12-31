# Reset control (`wb_rst`) and start options

## What `wb_rst` does

`wb_rst` is a port of `wbc_rst` of cpu11. It makes the resets of the SoC from the oscillator, the
system clock, the PLL lock, the reset button, a ready input and, new, two supervisor request inputs.
It also produces the 1 µs / 1 ms / slow strobes and the 50 Hz style timer tick. It is not a Wishbone
slave, it has no bus port.

| Output | Meaning |
|--------|---------|
| `pwr_rst` | power reset event |
| `sys_rst` | system reset |
| `sys_dclo`, `sys_aclo` | DCLO and ACLO of the DEC processors |
| `sys_us`, `sys_ms`, `sys_slow` | clock enable strobes |
| `sys_irq` | system timer interrupt |

## Reset sources

```mermaid
flowchart TB
    PLL["pll_lock low"] --> PE["power event"]
    LONG["button held longer than LONGKEY"] --> PE
    SP["sup_pwr_i (synchronized to osc_clk)"] --> PE
    BTN["button, debounced"] --> KE["warm event"]
    SR["sup_rst_i"] --> KE
    PE --> PR["pwr_rst, sys_rst, DCLO, ACLO asserted"]
    KE --> WR["sys_rst, DCLO, ACLO asserted"]
```

| Source | Class | Details |
|--------|-------|---------|
| `pll_lock` low | power reset | also the way to signal a PLL (re)configuration by the supervisor: drop `pll_lock` while it is reprogrammed |
| button held longer than `LONGKEY` ms (1000) | power reset | after `DEBOUNCE` ms of debouncing |
| short button press | warm reset | debounced |
| `sup_pwr_i` | power reset | level request, any clock domain (synchronised to `osc_clk` by two flip-flops) |
| `sup_rst_i` | warm reset | level request in the `sys_clk` domain; one clock is enough |

In `wb_soc` the request inputs are `sup_rst | mux_rst_req` and `sup_pwr | mux_pwr_req`: either the
supervisor logic or the multiplexer commands `ESC 0xFE` and `ESC 0xFD` ([uart-mux.md](uart-mux.md)).
Tied low, `wb_rst` behaves exactly like `wbc_rst`.

## Release sequence

While a request is active, the outputs below it are held asserted. After it is gone:

```mermaid
stateDiagram-v2
    [*] --> Run
    Run --> Reset: warm request (sys_rst, DCLO, ACLO on)
    Run --> PowerReset: power request (pwr_rst, sys_rst, DCLO, ACLO on)
    PowerReset --> Reset: pwr_rst released after PWR_WIDTH clocks
    Reset --> DcloWait: sys_rst released when sys_ready is high
    DcloWait --> AcloWait: DCLO released after DCLO_WIDTH clocks
    AcloWait --> Run: ACLO released after ACLO_DELAY clocks
```

With the defaults `PWR_WIDTH` = 15, `DCLO_WIDTH` = 15, `ACLO_DELAY` = 7 (clocks of `sys_clk`). The test bench
measures the same intervals after a supervisor request as after the power-up sequence (DCLO 15 clocks
after `sys_rst`, ACLO 7 clocks after DCLO).

## Parameters

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `OSCCLK` | 50000000 | oscillator clock, Hz |
| `REFCLK` | 100000000 | system clock, Hz |
| `PWR_WIDTH` | 7 | power reset width, clocks (`wb_soc` uses 15) |
| `DCLO_WIDTH` | 15 | DCLO width, clocks |
| `ACLO_DELAY` | 7 | ACLO after DCLO, clocks |
| `LONGKEY` | 1000 | long press, ms |
| `DEBOUNCE` | 10 | debounce interval, ms (`wb_soc` uses 5) |
| `SYSTICK` | 20000 | timer tick, µs |
| `SLOW_DIV` | 20 | slow strobe divisor |

All widths are build-time parameters. A run-time configurable version and bus registers for the
requests are not written yet ([status.md](status.md)).

## Start address and boot mode

Every CPU adapter has two inputs for the start options. They are sampled by the CPU at reset, so
the supervisor should set them before it releases a reset. The meaning depends on the CPU:

| CPU | `start_i[15:0]` | `boot_i[1:0]` |
|-----|-----------------|---------------|
| vm1 | register 177716 (CPU number, start options) | unused |
| vm2 | word of the unaddressed read: bits 15:8 start address, bit 7 FIS exception control; delivered through `wb_vic` (`rsel`) | unused |
| vm3 | unused | bit 1: 0 = start from 173000, 1 = load vector 24 (`vm_bsel = ~boot_i[1]`) |
| lsi, am4 | unused | `00`/`01` start from 173000, `10` break into ODT, `11` load vector 24 |
| f11 | unaddressed fast read: bits 15:9 start address, bit 8 selects 173000, bit 2 ODT on halt | as lsi |
| t11 | bits 2:0 are the BSEL pins (`wb_soc` gets 0 by default = 140000; the t11 test benches use 5 = address 0): 000 = 140000, 001 = 100000, 010 = 040000, 011 = 020000, 100 = 010000, 101 = 000000, 110 = 173000, 111 = 172000 | unused |

In `wb_soc` they are the ports `ext_una` (start) and `ext_boot` (boot mode); `ext_una` also feeds the
`rsel` input of `wb_vic`. All seven adapters are complete; each documents its mapping in its header.

## Summary

| Question | Answer |
|----------|--------|
| What | `wb_rst`: a port of `wbc_rst` of cpu11 that makes the resets of the SoC from the oscillator, the PLL lock, the button and a ready input, plus two supervisor requests `sup_rst_i` / `sup_pwr_i` (the mux commands), the strobes and the timer tick |
| Start | every adapter has `start_i[15:0]` and `boot_i[1:0]`; with the boot ROM every CPU starts from 0173000 (`rom_start_o`, `rom_boot_o`); the t11 has its BSEL pins |
| Tests | lock-step against the original (488994 comparisons, 0 errors); 13 directed supervisor checks |
