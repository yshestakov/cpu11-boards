# Architecture

The repository is layered: the CPU library `cpu11` (read only), a vendor independent Wishbone peripheral library, one adapter per CPU, the generic SoC `wb_soc` and, on top, one board layer each for the QA7, the DE0, the Tang Nano 20K and 9K.
This page is the layers, the SoC with its address map, interrupts, clocks and resets, and the CPU adapters.

## Layers

`cpu11` stays a pure CPU library. This repository adds a vendor-independent Wishbone peripheral
library, a generic SoC and, later, boards. Every box is a FuseSoC core.

```mermaid
flowchart TB
    subgraph cpu11["cpu11 repository (deps/cpu11, read only)"]
        CPUS["CPU cores with a Wishbone master<br/>vm1_wb, vm2_wb, vm3_wb, lsi_wb, f11_wb, am4_wb, t11_wb"]
    end
    subgraph lib["lib/ (this repository)"]
        ADAPT["cpu_adapt<br/>one adapter per CPU, common port list"]
        COMMON["wb_common<br/>wb_intercon, bus constants"]
        PERI["wb_rst  wb_uart  wb_uart_vc  wb_vic<br/>wb_mem  wb_gpio  wb_timer"]
        MUXC["wb_uart_mux<br/>link multiplexer"]
        SOC["wb_soc<br/>generic SoC"]
    end
    BOARDS["boards/<br/>pins, PLL, clocks, vendor RAM"]
    TOOLS["tools/cpu11_mux.py<br/>host side of the link"]

    CPUS --> ADAPT
    ADAPT --> SOC
    COMMON --> SOC
    PERI --> SOC
    MUXC --> SOC
    SOC --> BOARDS
    MUXC -. serial link .- TOOLS
```

Rules (see also `AGENTS.md`):

- components know nothing about their neighbours: no fixed address, CPU or board, only ports and parameters;
- the address map and the interrupt wiring are made in `wb_soc`;
- CPU specific details (address width, interrupt vector path, start options) stay in the adapter;
- boards supply only what is board specific.

## The SoC

`wb_soc` follows the old `wbc_vm2` of cpu11 (same ports, same behaviour), with the library blocks.

```mermaid
flowchart LR
    CPU["cpu_adapt_vm2<br/>(WB_SOC_CPU)"]
    IC["wb_intercon<br/>address decoder"]
    MEM["wb_mem<br/>RAM"]
    UART["wb_uart<br/>serial console<br/>(MUX = 0)"]
    VC["wb_uart_vc<br/>console channel<br/>(MUX = 1)"]
    GPIO["wb_gpio<br/>display registers"]
    VIC["wb_vic<br/>vectored interrupts"]
    RST["wb_rst<br/>reset, strobes, timer tick"]
    MUX["wb_uart_mux<br/>(MUX = 1)"]

    CPU -- "Wishbone master" --> IC
    IC --> MEM
    IC --> UART
    IC --> VC
    IC --> GPIO
    UART -- "rx/tx irq" --> VIC
    VC -- "rx/tx irq" --> VIC
    VIC -- "irq 7, vector" --> CPU
    RST -- "init, DCLO, ACLO, tick" --> CPU
    VC <-- "byte streams" --> MUX
    MUX -- "ESC FE / ESC FD" --> RST
    MUX <-- "serial link" --> PINS(["uart_rxd / uart_txd"])
    UART <-- "serial" --> PINS
```

Parameter `MUX` selects the console:

| `MUX` | Console | Pins `uart_rxd` / `uart_txd` |
|-------|---------|------------------------------|
| 0 (default) | `wb_uart`, a real serial port | the console serial line |
| 1 | `wb_uart_vc` as channel 0 of `wb_uart_mux` | the multiplexed link ([uart-mux.md](uart-mux.md)) |

With `MUX = 1` the byte streams of channel 1 (reader) and channel 2 (supervisor console) appear as the
ports `ch1_*` and `ch2_*`, and the drop counters of the multiplexer as `mux_rx_drops_o` / `mux_tx_drops_o`.
With `READER = 1` channel 1 is not a port but the paper tape reader `wb_pc11r` inside the SoC ([bootloader.md](bootloader.md)).
Channel 2 is an echo on most boards and the host SD server `wb_sdsrv` on the QA7 target `vm2_ddr3_sd4_srv` ([sdsrv.md](sdsrv.md)); channel 3 is the panel (`PANEL = 1`, [panel.md](panel.md)) and channel 4 the debug module (`DEBUG = 1`, [wb-dbg.md](wb-dbg.md)).

### Address map

The bus is Wishbone B4 classic, 16-bit data, 2 byte selects, a flat **22-bit byte address**. A 16-bit CPU
is extended by its adapter: an access to the I/O page (`wbm_ios_o`) becomes `1_1111_1111` + 13 address
bits, i.e. 17760000..17777777 (octal), everything else is `0` + the 16-bit address.

| Block | Octal address | Notes |
|-------|---------------|-------|
| `wb_mem` | 0 .. 77777 (16 KB by default) | `2**MEM_AW` words (`MEM_AW` = 13 by default), no mirrors: addresses above the block are not decoded |
| `wb_uart` / `wb_uart_vc` | 17777560 .. 17777567 | DL11 style: RCSR 560, RBUF 562, XCSR 564, XBUF 566 |
| `wb_gpio` | 17777700 .. 17777717 | two 16-bit output registers (see below); with `CPU_REGS = 1` (vm1) only 17777714..17777715, snooping the writes |
| CPU register block | 17777700 .. 17777717 | `CPU_REGS = 1` (vm1): the CPU's own registers (CSR, error, VE timer, 177714, 177716) through the slave port `wbs_*` of the adapter |
| `wb_pc11r` | 17777550 .. 17777553 | `READER = 1` with `MUX = 1`: PC11 paper tape reader on channel 1, see [bootloader.md](bootloader.md) |
| `wb_bootrom` | 17773000 .. | `BOOT_ROM = 1` (needs `READER = 1`): the absolute loader, the CPU starts from it, [bootrom.md](bootrom.md) |
| `wb_sdio` and the board's `x_*` slave | 17777400 .. 17777477 (`XSLV`, `XSLV_BASE`) | the SD card controller: registers, the copy engine at 17777460 .. 472, the CSR at 17777474; the interrupt `XIRQ` at vector 0200 BR5, [sdcard.md](sdcard.md) |
| `wb_timer` | 17777500 .. 17777517 (`TIMER = 1`) | counters of clocks and bus cycles for the measurements |
| debug | 000172 (any access) | `tty_end`, stops the simulation test; write to 17777566 gives `tty_stb`/`tty_dat` |

Unmapped addresses are not acknowledged, the CPU takes its own bus timeout (vm2: trap to 4); `ACK_UNMAPPED = 1` (t11, which has no bus timeout) acknowledges them. The RAM can be outside (`MEM_EXT = 1`: the DDR3, the SDRAM, the PSRAM behind a bridge with its own cache, with `MEM_GNT` stopping the bus timer while it answers); `DMA = 1` adds a second bus master behind the arbiter `wb_arb` (the copy engine of `wb_sdio`).
`wb_gpio` keeps the behaviour of the old SoC: a write with address bit 0 = 0 loads register 0 (`seg_hex0/1`),
with bit 0 = 1 register 1 (`seg_hex2/3`), both take the whole data bus, reads return 0.

### Interrupts

The console interrupt requests go through `wb_vic` with priority 7 (`UART_PRIO`), the vectors are 060
(receiver) and 064 (transmitter). The vm2 has one vectored request input (priority 7; the adapters of vm1, vm2, lsi and am4 feed it with `irq_i[7] | irq_i[5]`). With `XIRQ = 1` a board peripheral is one more source (`x_irq_i`, `X_VEC` 0200, `X_PRIO` BR5: the SD card of the Nano 9K, docs/sdcard.md). Simplified flow:

```mermaid
sequenceDiagram
    participant U as wb_uart / wb_uart_vc
    participant V as wb_vic
    participant C as cpu_adapt_vm2 / vm2_wb
    U->>V: ireq (flag and interrupt enable)
    V->>C: wb_irq_o[7] = 1
    Note over C: the CPU finishes the instruction and takes the interrupt
    C->>V: wbi_stb_o (vector read)
    V-->>C: vector value (060 or 064), wbi_ack_i
    V->>U: iack
    Note over U: request cleared, the handler runs at the vector
```

The same vector interface (`wbi_stb`, `wbi_ack`, `wbi_una`) is used for the start address read of vm2/f11:
when the CPU makes an unaddressed read, `wb_vic` returns `start_i` (see [reset-control.md](reset-control.md)).

### Clocks and resets

```mermaid
flowchart LR
    OSC["osc_clk"] --> RST["wb_rst"]
    SYS["sys_clk_p / sys_clk_n"] --> RST
    PLL["sys_plock"] --> RST
    BTN["ext_reset button"] --> RST
    SUP["sup_rst, sup_pwr<br/>and the mux commands"] --> RST
    RDY["ext_ready"] --> RST
    RST -- "pwr_rst, sys_rst" --> OUT(["board / supervisor"])
    RST -- "DCLO, ACLO" --> CPU["CPU adapter"]
    RST -- "DCLO" --> VIC["wb_vic reset"]
    CPU -- "init_o (peripheral reset)" --> PER["wb_uart, wb_uart_vc, wb_gpio"]
    RST -- "us, ms, slow strobes, timer tick" --> CPU
```

The peripherals are reset by the CPU's own `INIT` (`init_o`), the interrupt controller by DCLO, the
multiplexer only at power-up and when the PLL loses lock, so it survives the resets it requests.

## CPU adapters

All `cpu_adapt_*` modules have the same ports, so `wb_soc` can use any of them:

| Group | Ports |
|-------|-------|
| clocks | `clk_p_i`, `clk_n_i`, `clk_slow_i`, `clk_ena_i` |
| control | `init_o`, `dclo_i`, `aclo_i`, `halt_i`, `evnt_i`, `irq_i[7:4]` |
| start options | `start_i[15:0]`, `boot_i[1:0]` |
| bus master | `wbm_adr_o[ADDR_W-1:0]`, `wbm_dat_o`, `wbm_dat_i`, `wbm_cyc_o`, `wbm_we_o`, `wbm_sel_o[1:0]`, `wbm_stb_o`, `wbm_ack_i` |
| slave port | `wbs_adr_i[3:0]`, `wbs_dat_i`, `wbs_dat_o`, `wbs_cyc_i`, `wbs_we_i`, `wbs_stb_i`, `wbs_ack_o`: the CPU's own register block (used by vm1, tied off in the others) |
| vector interface | `wbi_dat_i[15:0]`, `wbi_ack_i`, `wbi_stb_o`, `wbi_una_o` |

All seven adapters are complete (`vm1`, `vm2`, `lsi`, `vm3`, `am4`, `f11`, `t11`)
([status.md](status.md)).

The T-11 is a standalone chip, so its adapter does more: it turns the vector levels `irq_i[7:4]` into the coded priority pins CP3-CP0 and VEC, makes the system timer interrupt with the internal vector 100 (priority 6, set by the tick, cleared by the vector fetch), and implements the test registers IREQ (177700) and IVEC (177702) of the T-11 test program through its slave port. The chip has no bus timeout, so `wb_soc` acknowledges the unmapped addresses (`ACK_UNMAPPED = 1`, `DEFAULT_ACK` of `wb_intercon`). `start_i[2:0]` are its BSEL pins (5 = start at address 0).

`wb_soc` parameters that depend on the CPU: `MEM_AW` (14 for the 32 KB of vm3 and f11), `GPIO_ADDR` / `GPIO_AMASK` / `GPIO_SEL` (the display registers: 17777700 by default, 177714 for vm3 with select bit 1 and for f11 with select bit 0), `CPU_REGS` (1 for vm1: the CPU answers at 17777700, the display
registers snoop 177714; 2 for t11: IREQ/IVEC at 17777700..707, display registers at 17777710..717), `ACK_UNMAPPED` (1 for t11), `END_ADDR0/1` (the addresses of the stop flag `tty_end`: 000172 for vm2, 17777674 and
17777676 for vm1). The macro `WB_SOC_CPU` selects the adapter.

## Summary

| Layer | What | Where |
|-------|------|-------|
| CPUs | the seven cpu11 cores with a Wishbone master (`vm1`, `vm2`, `vm3`, `lsi`, `f11`, `am4`, `t11`), read only | `deps/cpu11` |
| Adapters | one `cpu_adapt_<cpu>` per CPU with a common port list (start options, vector interface, the t11's extra work) | `lib/cpu_adapt` |
| Peripherals | `wb_rst`, `wb_uart`, `wb_uart_vc`, `wb_uart_mux`, `wb_vic`, `wb_mem`, `wb_gpio`, `wb_pc11r`, `wb_bootrom`, `wb_timer`, `wb_panel`, `wb_dbg`, `wb_sdio`, `wb_sdsrv`, the RAM bridges | `lib/` |
| SoC | `wb_soc`: a 22-bit byte address, 16-bit data, the address map and interrupts above, selected by parameters | `lib/soc` |
| Boards | pins, PLLs, clocks, vendor RAM; the QA7, the DE0, the Tang Nano 20K and 9K | `boards/` |
