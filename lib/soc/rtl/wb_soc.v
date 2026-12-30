// SPDX-License-Identifier: MIT
//
// wb_soc - generic PDP-11 SoC of the cpu11 Wishbone library
//
//   cpu_adapt_<cpu> -+- wb_intercon -+- wb_mem   (RAM at 0)
//   (WB_SOC_CPU)     |               +- wb_uart  (17777560, console)   MUX = 0
//   wb_vic ----------+               |  or wb_uart_vc behind wb_uart_mux  MUX = 1
//   wb_rst (clocks, resets, strobes) +- wb_gpio  (17777700, display registers)
//                                    +- wb_pc11r (17777550, tape reader, READER = 1 with MUX = 1: channel 1)
//                                    +- CPU register block (slave port of the CPU, CPU_REGS = 1: vm1)
//
// MUX = 0: the console is the serial port uart_rxd/uart_txd (wb_uart).
// MUX = 1: uart_rxd/uart_txd is the serial link of wb_uart_mux (LINK_BAUD), channel 0
//          is the console (wb_uart_vc, paced at BAUD_RATE), channels 1 and 2 are
//          the byte-stream ports ch1_* (reader) and ch2_* (supervisor console).
//          The mux commands ESC 0xFE / 0xFD request a warm / power reset in
//          wb_rst like the sup_rst / sup_pwr inputs do.
//
// The CPU adapter is selected with the macro WB_SOC_CPU (module name, e.g.
// cpu_adapt_vm2), the same way as CONFIG_WBC_CPU selects the old wrappers.
// The behaviour follows xen/lib/wbc_vm2.v and the port list is the same, so
// the board tops and test benches of the old SoCs can be reused.
//
`ifndef WB_SOC_CPU
`define WB_SOC_CPU cpu_adapt_vm2
`endif

module wb_soc #(
   parameter OSCCLK       = 50000000,    // oscillator clock, Hz
   parameter SYSCLK       = 100000000,   // system clock, Hz
   parameter BAUD_RATE    = 115200,      // console baud rate (max 921600)
   parameter TIMER_TICK   = 20000,       // system timer tick, us
   parameter PWR_WIDTH    = 15,          // power reset width, clocks
   parameter DEBOUNCE_MS  = 5,           // reset button debounce, ms
   parameter DCLO_WIDTH   = 15,          // DCLO width, clocks
   parameter ACLO_DELAY   = 7,           // ACLO delay after DCLO, clocks
   parameter SLOW_DIV     = SYSCLK/5000000,
   parameter FIX_PREFETCH = 0,           // 1801BM2 prefetch bugfix
   parameter MEM_AW       = 13,          // RAM size, address width in words
   parameter MEMF         = "test.mem",  // RAM image
   parameter UART_PRIO    = 3'o7,        // console interrupt priority
   parameter RX_VEC       = 12'o060,     // console receiver vector
   parameter TX_VEC       = 12'o064,     // console transmitter vector
   parameter [21:0] GPIO_ADDR  = 22'o17777700,   // display registers: base, address mask and the bit that selects
   parameter [21:0] GPIO_AMASK = 22'o17777760,   //   register 1 (vm3: 177714, mask 17777774, bit 1)
   parameter GPIO_SEL     = 0,
   parameter CPU_REGS     = 0,           // 1 - the CPU answers at 17777700..17777717 itself (vm1), the display
                                         //     registers then snoop the writes to 17777714
                                         // 2 - the CPU registers are at 17777700..17777707 (t11: IREQ, IVEC),
                                         //     the display registers at 17777710..17777717
   parameter ACK_UNMAPPED = 0,           // 1 - acknowledge the unmapped addresses at once, reads give zero (t11)
   parameter [21:0] END_ADDR0 = 22'o000172,    // addresses that raise tty_end (the test program stop flag)
   parameter [21:0] END_ADDR1 = 22'o000172,
   parameter READER       = 0,           // 1 (needs MUX = 1) - PC11 paper tape reader at 17777550 on channel 1
   parameter READER_QUIET_US = 50000,    // READER_FIFO_AW > 0: after a reset the reader waits this long without a byte from the host before it asks for the tape (the old answers are flushed)
   parameter READER_FIFO_AW = 0,         // READER: 0 - one byte per round trip to the host; else a read-ahead FIFO of 2**READER_FIFO_AW bytes (wb_pc11r), the host must understand the rewind token
   parameter MUX          = 0,           // 1 - console and channels over wb_uart_mux
   parameter LINK_BAUD    = 921600,      // MUX = 1: serial link baud rate
   parameter MUX_FIFO_AW  = 6,           // MUX = 1: FIFO size per channel, 2**MUX_FIFO_AW bytes
   parameter MUX_ESC      = 8'h10,       // MUX = 1: escape byte of the link
   parameter PANEL        = 0,           // 1 (needs MUX = 1) - virtual GPIO panel (wb_panel) on channel 3
   parameter PANEL_KEYS   = 5,           // PANEL: number of keys, 1..15
   parameter PANEL_CPU_ID = 0,           // PANEL: CPU ID reported to the host (see wb_panel), 0 - unknown
   parameter PANEL_BOARD_ID = 0,         // PANEL: board ID reported to the host, 0 - unknown
   parameter PANEL_SOC_LEDS = 8,         // PANEL: how many of the 8 status LEDs of the SoC (`leds`) the panel reports, 1..8 (a board with fewer LEDs)
   parameter PANEL_XLEDS  = 0,           // PANEL: extra LEDs of the board after the 8 of the SoC, 0..4 (panel_xleds_i)
   parameter DEBUG        = 0,
   parameter [11:0] DBG_VEC = 12'o310,    // DEBUG = 1: vector of the debug interrupt (priority 7)           // 1 - debug module wb_dbg between the CPU and the interconnect (ports dbg_*; docs/wb-dbg.md)
   parameter DMA          = 0,           // 1 - FIT PROBE (docs/dma-plan.md, option B): a second bus master (ports dma_*) behind a fixed priority arbiter in front of the interconnect; needs DEBUG = 0. Not a verified design
   parameter MEM_GNT      = 0,           // 1 (with MEM_EXT = 1) - the bus timer of the CPU is stopped (grant low) while an access to the external RAM is outstanding
   parameter MEM_EXT      = 0,           // 1 - the RAM is outside (mem_* port, e.g. wb_ddr3), wb_mem is not instantiated
   parameter PANEL_DEBUG  = 0,           // PANEL: 1 - 7 more LEDs after the others show the state of the console UART (needs PANEL_SOC_LEDS + PANEL_XLEDS + 7 <= 15)
   parameter MEM_TYPE     = 0,           // PANEL: kind of the RAM for the memory record: 1 block RAM, 2 SDRAM, 3 DDR3, 4 PSRAM; 0 - block RAM, or unknown if MEM_EXT = 1
   parameter MEM_10KHZ    = 0,           // PANEL: the clock of the memory latency counters (the SDRAM controller, ui_clk of the DDR3) in units of 10 kHz, 0 - not reported
   parameter MEM_CACHE_AW = 0,           // PANEL: cache record: log2 of the number of lines
   parameter MEM_CACHE_BL = 0,           //   words of the memory per line (burst length), 0 - not reported
   parameter MEM_CACHE_WB2 = 0,          //   log2 of the bytes of a word of the memory
   parameter MEM_KB_LOG2  = 0,           // PANEL: log2 of the size of the RAM in KB (DDR3 256 MB: 18); 0 - the window, 2**(MEM_AW + 1) bytes
   parameter XSLV         = 0,           // 1 - one more slave at XSLV_BASE/XSLV_MASK on the x_* port (a peripheral of the board, e.g. the SD card), 0 - none
   parameter [21:0] XSLV_BASE = 22'o17777400,   //   (byte address, default: 64 bytes at 17777400)
   parameter [21:0] XSLV_MASK = 22'o17777700,
   parameter XDBG         = 0,           // 1 - counters of the XIRQ request path (debug, xdbg_o)
   parameter XIRQ         = 0,           // 1 - interrupt request x_irq_i of the board peripheral (a pulse of one clock is enough, it is latched until the CPU takes the vector)
   parameter X_PRIO       = 3'o5,        //   XIRQ: priority (BR5)
   parameter [11:0] X_VEC = 12'o200,     //   XIRQ: vector
   parameter TIMER        = 0,           // 1 - the counters wb_timer (clock cycles, bus cycles) at TIMER_BASE, 16 bytes
   parameter [21:0] TIMER_BASE = 22'o17777500,
   parameter PANEL_STAT_TYPE    = 0,     // PANEL: type of the statistics record (wb_panel STAT_TYPE; 1 - the counters of wb_ddr3), 0 - none
   parameter PANEL_STAT_NIBBLES = 0,     // PANEL: its size in nibbles (36 for the type 1)
   parameter BOOT_ROM     = 0,           // 1 - the boot ROM wb_bootrom (the absolute loader) at BOOT_ROM_BASE; with ext_bootrom = 1 the CPU starts from 0173000
   parameter BOOT_ROM_AW  = 8,           // BOOT_ROM: the ROM has 2**BOOT_ROM_AW words (256 words = 512 bytes)
   parameter BOOT_ROMF    = "absldr.mem",// BOOT_ROM: the image
   parameter [21:0] BOOT_ROM_BASE = 22'o17773000   // BOOT_ROM: the base, a multiple of the size of the window
)(
   input          osc_clk,             // external oscillator clock
   input          sys_clk_p,           // system clock positive phase
   input          sys_clk_n,           // system clock negative phase
   input          sys_plock,           // PLL is locked
   output         sys_us,              // 1 us strobe
   output         sys_ms,              // 1 ms strobe
   output         sys_rst,             // system reset
   output         pwr_rst,             // power reset
                                       //
   input          ext_reset,           // external reset button
   input          ext_ready,           // external system ready
   input          sup_rst,             // supervisor warm reset request (sys_clk domain)
   input          sup_pwr,             // supervisor power reset request
   input   [15:0] ext_una,             // config word/start address (start_i of the adapter)
   input    [1:0] ext_boot,            // boot mode (boot_i of the adapter)
   input          ext_bootrom,         // BOOT_ROM = 1: 1 - ignore ext_una and ext_boot, start from 0173000 (the boot ROM); read at the reset of the CPU
   input          ext_halt,            // external halt request
   input          ena_timer,           // enable system timer
   input          ena_slow,            // enable slow clock
                                       //
   input          uart_rxd,            // serial data input
   output         uart_txd,            // serial data output
   input          uart_cts,            // enable local transmitter (active low)
   output         uart_rts,            // enable remote transmitter
                                       //
                                       // MUX = 1: channel 1 (reader) and 2 (supervisor console)
   output   [7:0] ch1_rx_data_o,       // host -> device
   output         ch1_rx_valid_o,
   input          ch1_rx_ready_i,
   input    [7:0] ch1_tx_data_i,       // device -> host
   input          ch1_tx_valid_i,
   output         ch1_tx_ready_o,
   output   [7:0] ch2_rx_data_o,
   output         ch2_rx_valid_o,
   input          ch2_rx_ready_i,
   input    [7:0] ch2_tx_data_i,
   input          ch2_tx_valid_i,
   output         ch2_tx_ready_o,
                                       // DEBUG = 1: the byte stream of the debug module (frames of docs/wb-dbg.md)
   input    [7:0] dbg_rx_data_i,       // host -> device
   input          dbg_rx_valid_i,
   output         dbg_rx_ready_o,
   output   [7:0] dbg_tx_data_o,       // device -> host
   output         dbg_tx_valid_o,
   input          dbg_tx_ready_i,
   output  [23:0] mux_rx_drops_o,      // dropped bytes per channel, saturating
   output  [23:0] mux_tx_drops_o,
                                       // keys of the panel: physical in (1 = pressed), effective out (physical OR
                                       // virtual presses of the host); without PANEL the output is the input
   input  [255:0] panel_stat_i,        // PANEL: the statistics of the board (the lowest 4 * PANEL_STAT_NIBBLES bits), unused if PANEL_STAT_TYPE = 0
   input  [3:0]   panel_xleds_i,       // PANEL: LEDs of the board that are not in `leds` (the lowest PANEL_XLEDS bits are used)
   input  [PANEL_KEYS-1:0] panel_keys_i,
   output [PANEL_KEYS-1:0] panel_keys_o,
                                       //
   output         tty_end,             // debug stop
   output         tty_stb,             // debug data strobe
   output   [7:0] tty_dat,             // debug data value
                                       //
   output   [7:0] seg_hex0,            // seven segment digit 0
   output   [7:0] seg_hex1,            // seven segment digit 1
   output   [7:0] seg_hex2,            // seven segment digit 2
   output   [7:0] seg_hex3,            // seven segment digit 3
   output   [7:0] leds,                // output LEDs

   // XSLV = 1: the Wishbone slave port of the board (classic cycle, the slave holds nothing: stb stays high until x_ack_i), in the clock of the SoC
   output  [21:0] x_adr_o,
   output  [15:0] x_dat_o,
   input   [15:0] x_dat_i,
   output         x_cyc_o,
   output         x_stb_o,
   output         x_we_o,
   output   [1:0] x_sel_o,
   input          x_ack_i,
   input          x_irq_i,
   input          x_lvl_i,            // XDBG: the level of the request in the peripheral (wb_sdio lvl_o)
   output [143:0] xdbg_o,             // XDBG: {c_irq, c_iack, c_drop, c_merge, c_spur, c_stuck, state}, 0 otherwise
   output         x_init_o,           // INIT of the CPU (RESET instruction, reset): resets the peripheral (wb_sdio CSR = 1 clears IE and INT)

   // DMA = 1: the second master (the copy engine of wb_sdio, writes); ignored with DMA = 0
   input   [21:0] dma_adr_i,
   input   [15:0] dma_dat_i,
   input          dma_cyc_i,
   input          dma_stb_i,
   input          dma_we_i,
   input    [1:0] dma_sel_i,
   output         dma_ack_o,
   output         dma_gnt_o,          // the DMA owns the bus (the timeout of the engine counts only then)

   // MEM_EXT = 1: the Wishbone master port of the RAM window (MEM_AW), in the clock of the SoC; zero and unused otherwise
   output  [21:0] mem_adr_o,
   output  [15:0] mem_dat_o,
   input   [15:0] mem_dat_i,
   output         mem_cyc_o,
   output         mem_stb_o,
   output         mem_we_o,
   output   [1:0] mem_sel_o,
   input          mem_ack_i
);
localparam ADDR_W = 22;
localparam N_SLV  = 8;

//______________________________________________________________________________
//
wire              wb_clk;
wire              sys_init;
wire              ena_us, ena_ms, clk_slow, i50Hz;
wire              vm_dclo, vm_aclo;
wire  [7:4]       vm_virq;

wire  [ADDR_W-1:0] wb_adr;
wire  [15:0]      wb_out, wb_mux;
wire              wb_cyc, wb_we, wb_stb, wb_ack;
wire  [1:0]       wb_sel;
wire              dma_own;                  // DMA = 1: the second master owns the bus (wb_arb below)

// the master port of the CPU adapter (the same as wb_* without the debug module)
wire  [ADDR_W-1:0] c_adr;
wire  [15:0]      c_out, c_mux;
wire              c_cyc, c_we, c_stb, c_ack;
wire  [1:0]       c_sel;

wire  [ADDR_W-1:0] s_adr;
wire  [15:0]      s_out;
wire              s_cyc, s_we;
wire  [1:0]       s_sel;
wire  [N_SLV-1:0] s_stb, s_ack;
wire  [N_SLV*16-1:0] s_dat;

wire              vm_istb, vm_iack, vm_una;
wire  [15:0]      vm_ivec;
wire              tx_irq, tx_ack, rx_irq, rx_ack;
wire              dbg_irq, dbg_iack;
wire  [7:0]       d_rx_data, d_tx_data;          // byte stream of the debug module: ports (MUX = 0) or channel 4 of the multiplexer
wire              d_rx_valid, d_rx_ready, d_tx_valid, d_tx_ready;
wire  [15:0]      baud;
wire              mux_rst_req, mux_pwr_req;
wire  [15:0]      reg0, reg1;

assign wb_clk   = sys_clk_p;
assign baud     = 921600/BAUD_RATE-1;
assign sys_us   = ena_us;
assign sys_ms   = ena_ms;

//______________________________________________________________________________
//
wb_rst #(
   .OSCCLK(OSCCLK), .REFCLK(SYSCLK), .PWR_WIDTH(PWR_WIDTH),
   .DEBOUNCE(DEBOUNCE_MS), .DCLO_WIDTH(DCLO_WIDTH), .ACLO_DELAY(ACLO_DELAY),
   .SYSTICK(TIMER_TICK), .SLOW_DIV(SLOW_DIV)
) reset (
   .osc_clk(osc_clk),
   .sys_clk(wb_clk),
   .pll_lock(sys_plock),
   .button(ext_reset),
   .sys_ready(ext_ready),
   .sup_rst_i(sup_rst | mux_rst_req),
   .sup_pwr_i(sup_pwr | mux_pwr_req),

   .pwr_rst(pwr_rst),
   .sys_rst(sys_rst),
   .sys_dclo(vm_dclo),
   .sys_aclo(vm_aclo),
   .sys_us(ena_us),
   .sys_ms(ena_ms),
   .sys_slow(clk_slow),
   .sys_irq(i50Hz)
);

//______________________________________________________________________________
//
// The bus timers of the CPUs (vm1, vm2, vm3, lsi, f11, am4: 51 to 64 clocks) count only while the request is granted (wbm_stb_o & wbm_gnt_i). With an external RAM of
// a variable latency (SDRAM behind a cache: an access can take 100 clocks) the grant is withdrawn while the RAM has not answered, so the timer stands still and the
// CPU waits as long as the RAM needs. The other accesses (the I/O page, the registers) keep their bus timeout. The t11 has no bus timer.
wire cpu_gnt = ((MEM_EXT && MEM_GNT) ? ~(mem_cyc_o & mem_stb_o & ~mem_ack_i) : 1'b1) & ~(dma_own & c_cyc);   // and while the DMA owns the bus

// The start options: with the boot ROM and ext_bootrom the CPU is configured to start from 0173000, the adapter knows how
wire [15:0] rom_start;
wire  [1:0] rom_boot;
wire [15:0] start_w = (BOOT_ROM && ext_bootrom) ? rom_start : ext_una;
wire  [1:0] boot_w  = (BOOT_ROM && ext_bootrom) ? rom_boot  : ext_boot;

`WB_SOC_CPU #(.ADDR_W(ADDR_W)) cpu
(
   .bus_gnt_i(cpu_gnt),
   .clk_p_i(sys_clk_p),
   .clk_n_i(sys_clk_n),
   .clk_slow_i(ena_slow),
   .clk_ena_i(clk_slow),

   .init_o(sys_init),
   .dclo_i(vm_dclo),
   .aclo_i(vm_aclo),
   .halt_i(ext_halt),
   .evnt_i(i50Hz & ena_timer),
   .irq_i(vm_virq),
   .start_i(start_w),
   .boot_i(boot_w),
   .rom_start_o(rom_start),
   .rom_boot_o(rom_boot),

   .wbm_adr_o(c_adr),
   .wbm_dat_o(c_out),
   .wbm_dat_i(c_mux),
   .wbm_cyc_o(c_cyc),
   .wbm_we_o(c_we),
   .wbm_sel_o(c_sel),
   .wbm_stb_o(c_stb),
   .wbm_ack_i(c_ack),

   .wbi_dat_i(vm_ivec),
   .wbi_ack_i(vm_iack),
   .wbi_stb_o(vm_istb),
   .wbi_una_o(vm_una),

   .wbs_adr_i(s_adr[3:0]),
   .wbs_dat_i(s_out),
   .wbs_dat_o(s_dat[63:48]),
   .wbs_cyc_i(s_cyc),
   .wbs_we_i(s_we),
   .wbs_stb_i(s_stb[3]),
   .wbs_ack_o(s_ack[3])
);

//______________________________________________________________________________
//
// The debug module between the CPU and the interconnect (DEBUG = 1), or a plain connection
//
generate
if (DEBUG == 0)
begin : g_nodbg
   if (DMA != 0)
   begin : g_arb
      // fixed priority for the CPU (wb_arb): the DMA takes the bus when the CPU has no cycle open, and keeps it until its access is acknowledged
      wire dma_ack;
      wb_arb #(.ADDR_W(ADDR_W)) arb
      (
         .clk(wb_clk), .rst(vm_dclo),
         .m0_adr_i(c_adr), .m0_dat_i(c_out), .m0_cyc_i(c_cyc), .m0_stb_i(c_stb), .m0_we_i(c_we), .m0_sel_i(c_sel), .m0_ack_o(c_ack),
         .m1_adr_i(dma_adr_i), .m1_dat_i(dma_dat_i), .m1_cyc_i(dma_cyc_i), .m1_stb_i(dma_stb_i), .m1_we_i(dma_we_i), .m1_sel_i(dma_sel_i), .m1_ack_o(dma_ack),
         .m1_gnt_o(dma_own),
         .bus_adr_o(wb_adr), .bus_dat_o(wb_out), .bus_cyc_o(wb_cyc), .bus_stb_o(wb_stb), .bus_we_o(wb_we), .bus_sel_o(wb_sel), .bus_ack_i(wb_ack)
      );
      assign dma_ack_o = dma_ack;
   end
   else
   begin : g_noarb
      assign dma_own = 1'b0;
      assign wb_adr = c_adr;
      assign wb_out = c_out;
      assign wb_cyc = c_cyc;
      assign wb_we  = c_we;
      assign wb_sel = c_sel;
      assign wb_stb = c_stb;
      assign c_ack  = wb_ack;
      assign dma_ack_o = 1'b0;
   end
   assign c_mux  = wb_mux;
   assign d_rx_ready = 1'b0;
   assign d_tx_data  = 8'h00;
   assign d_tx_valid = 1'b0;
   assign dbg_irq = 1'b0;
end
else
begin : g_dbg
   assign dma_own = 1'b0;   // DMA needs DEBUG = 0
   assign dma_ack_o = 1'b0;
   wb_dbg #(.DBG_VEC(DBG_VEC), .TX_GAP(MUX ? (SYSCLK / LINK_BAUD) * 10 + 10 : 0)) dbg    // paced at the speed of the link: a channel FIFO has 64 bytes
   (
      .clk(wb_clk), .rst(sys_rst),
      .cpu_adr_i(c_adr), .cpu_dat_i(c_out), .cpu_dat_o(c_mux), .cpu_cyc_i(c_cyc), .cpu_stb_i(c_stb),
      .cpu_we_i(c_we), .cpu_sel_i(c_sel), .cpu_ack_o(c_ack),
      .bus_adr_o(wb_adr), .bus_dat_o(wb_out), .bus_dat_i(wb_mux), .bus_cyc_o(wb_cyc), .bus_stb_o(wb_stb),
      .bus_we_o(wb_we), .bus_sel_o(wb_sel), .bus_ack_i(wb_ack),
      .rx_data_i(d_rx_data), .rx_valid_i(d_rx_valid), .rx_ready_o(d_rx_ready),
      .tx_data_o(d_tx_data), .tx_valid_o(d_tx_valid), .tx_ready_i(d_tx_ready),
      .dbg_irq_o(dbg_irq), .dbg_iack_i(dbg_iack)
   );
end
endgenerate

assign dma_gnt_o = dma_own;

//______________________________________________________________________________
//
// Address map (flat 22-bit byte addresses)
//
localparam [ADDR_W-1:0] MEM_BASE  = 22'o00000000;
localparam [ADDR_W-1:0] MEM_MASK  = {{(ADDR_W-MEM_AW-1){1'b1}}, {(MEM_AW+1){1'b0}}};
localparam [ADDR_W-1:0] UART_BASE = 22'o17777560;
localparam [ADDR_W-1:0] UART_MASK = 22'o17777770;   // 8 bytes
localparam [ADDR_W-1:0] GPIO_BASE = (CPU_REGS == 1) ? 22'o17777714 : (CPU_REGS == 2) ? 22'o17777710 : GPIO_ADDR;
localparam [ADDR_W-1:0] GPIO_MASK = (CPU_REGS == 1) ? 22'o17777776 : (CPU_REGS == 2) ? 22'o17777770 : GPIO_AMASK;   // 2 / 8 bytes, else as set
// paper tape reader (PC11), only with MUX = 1 and READER = 1: PRS 17777550, PRB 17777552
localparam [ADDR_W-1:0] RDR_BASE  = (READER && MUX) ? 22'o17777550 : 22'o17777777;
localparam [ADDR_W-1:0] RDR_MASK  = (READER && MUX) ? 22'o17777774 : 22'o00000000;   // 4 bytes
// CPU register block (slave port of the CPU); never selected when the CPU has none
localparam [ADDR_W-1:0] CREG_BASE = CPU_REGS ? 22'o17777700 : 22'o17777777;
localparam [ADDR_W-1:0] CREG_MASK = (CPU_REGS == 2) ? 22'o17777770 : CPU_REGS ? 22'o17777760 : 22'o00000000;   // 8 / 16 bytes

// the boot ROM (wb_bootrom), only with BOOT_ROM = 1
localparam [ADDR_W-1:0] BOOT_BASE = BOOT_ROM ? BOOT_ROM_BASE : 22'o17777777;
localparam [ADDR_W-1:0] BOOT_MASK = BOOT_ROM ? ({ADDR_W{1'b1}} << (BOOT_ROM_AW + 1)) : 22'o00000000;

// the slave of the board (x_* port)
localparam [ADDR_W-1:0] X_BASE = XSLV ? XSLV_BASE : 22'o17777777;
localparam [ADDR_W-1:0] X_MASK = XSLV ? XSLV_MASK : 22'o00000000;

// the counters (wb_timer)
localparam [ADDR_W-1:0] T_BASE = TIMER ? TIMER_BASE : 22'o17777777;
localparam [ADDR_W-1:0] T_MASK = TIMER ? 22'o17777760 : 22'o00000000;

wb_intercon #(
   .N_SLAVES(N_SLV), .ADDR_W(ADDR_W), .DEFAULT_ACK(ACK_UNMAPPED),
   .SLV_BASE({T_BASE, X_BASE, BOOT_BASE, RDR_BASE, CREG_BASE, GPIO_BASE, UART_BASE, MEM_BASE}),
   .SLV_MASK({T_MASK, X_MASK, BOOT_MASK, RDR_MASK, CREG_MASK, GPIO_MASK, UART_MASK, MEM_MASK})
) intercon (
   .m_adr_i(wb_adr), .m_dat_i(wb_out), .m_dat_o(wb_mux), .m_cyc_i(wb_cyc),
   .m_stb_i(wb_stb), .m_we_i(wb_we), .m_sel_i(wb_sel), .m_ack_o(wb_ack),
   .s_adr_o(s_adr), .s_dat_o(s_out), .s_dat_i(s_dat), .s_cyc_o(s_cyc),
   .s_we_o(s_we), .s_sel_o(s_sel), .s_stb_o(s_stb), .s_ack_i(s_ack)
);

generate
if (MEM_EXT)
begin : g_mem_ext
   assign mem_adr_o = s_adr;
   assign mem_dat_o = s_out;
   assign mem_cyc_o = s_cyc;
   assign mem_stb_o = s_stb[0];
   assign mem_we_o  = s_we;
   assign mem_sel_o = s_sel;
   assign s_dat[15:0] = mem_dat_i;
   assign s_ack[0]    = mem_ack_i;
end
else
begin : g_mem
   assign mem_adr_o = 22'd0;
   assign mem_dat_o = 16'd0;
   assign mem_cyc_o = 1'b0;
   assign mem_stb_o = 1'b0;
   assign mem_we_o  = 1'b0;
   assign mem_sel_o = 2'b00;
   wb_mem #(.ADDR_W(ADDR_W), .ADDR_WIDTH(MEM_AW), .MEMF(MEMF)) mem
   (
      .wb_clk_i(wb_clk), .wb_adr_i(s_adr), .wb_dat_i(s_out), .wb_dat_o(s_dat[15:0]),
      .wb_cyc_i(s_cyc), .wb_we_i(s_we), .wb_sel_i(s_sel), .wb_stb_i(s_stb[0]),
      .wb_ack_o(s_ack[0])
   );
end
endgenerate

generate
if (MUX == 0)
begin : g_uart
   wb_uart #(.REFCLK(SYSCLK)) uart
   (
      .wb_clk_i(wb_clk),
      .wb_rst_i(sys_init),
      .wb_adr_i(s_adr[2:0]),
      .wb_dat_i(s_out),
      .wb_dat_o(s_dat[31:16]),
      .wb_cyc_i(s_cyc),
      .wb_we_i(s_we),
      .wb_stb_i(s_stb[1]),
      .wb_ack_o(s_ack[1]),

      .tx_dat_o(uart_txd),
      .tx_cts_i(uart_cts),
      .rx_dat_i(uart_rxd),
      .rx_dtr_o(uart_rts),

      .tx_irq_o(tx_irq),
      .tx_ack_i(tx_ack),
      .rx_irq_o(rx_irq),
      .rx_ack_i(rx_ack),

      .cfg_bdiv(baud),
      .cfg_nbit(2'b11),
      .cfg_nstp(1'b1),
      .cfg_pena(1'b0),
      .cfg_podd(1'b0)
   );

   assign d_rx_data      = dbg_rx_data_i;          // without the multiplexer the stream of the debug module is on the ports
   assign d_rx_valid     = dbg_rx_valid_i;
   assign dbg_rx_ready_o = d_rx_ready;
   assign dbg_tx_data_o  = d_tx_data;
   assign dbg_tx_valid_o = d_tx_valid;
   assign d_tx_ready     = dbg_tx_ready_i;
   assign mux_rst_req    = 1'b0;
   assign mux_pwr_req    = 1'b0;
   assign s_dat[79:64]   = 16'h0000;       // no reader without the multiplexer
   assign s_ack[4]       = 1'b0;
   assign ch1_rx_data_o  = 8'h00;
   assign ch1_rx_valid_o = 1'b0;
   assign ch1_tx_ready_o = 1'b0;
   assign ch2_rx_data_o  = 8'h00;
   assign ch2_rx_valid_o = 1'b0;
   assign ch2_tx_ready_o = 1'b0;
   assign mux_rx_drops_o = 24'h000000;
   assign mux_tx_drops_o = 24'h000000;
   assign panel_keys_o   = panel_keys_i;
end
else
begin : g_mux
   //
   // The multiplexer survives the resets it requests: only power-up and PLL
   // lock loss reset it
   //
   reg  [3:0]  por = 4'd0;
   reg  [1:0]  plock = 2'b00;
   wire        mux_rst = ~(&por) | ~plock[1];

   always @(posedge wb_clk)
   begin
      plock <= {plock[0], sys_plock};
      if (~(&por)) por <= por + 1'b1;
   end

   wire [7:0]  vc_rx_data, vc_tx_data;
   wire        vc_rx_valid, vc_rx_ready, vc_tx_valid, vc_tx_ready;
   wire [7:0]  c1_rx_data, c1_tx_data;                // channel 1 of the multiplexer
   wire        c1_rx_valid, c1_rx_ready, c1_tx_valid, c1_tx_ready;

   localparam N_CH = DEBUG ? 5 : PANEL ? 4 : 3;      // channel 3: panel, channel 4: debug module (channel 3 is unused without the panel)
   wire [8*N_CH-1:0] mx_rx_data, mx_tx_data, mx_rx_drops, mx_tx_drops;
   wire [N_CH-1:0]   mx_rx_valid, mx_rx_ready, mx_tx_valid, mx_tx_ready;

   wb_uart_mux #(
      .REFCLK(SYSCLK), .BAUD(LINK_BAUD), .ESC(MUX_ESC), .N_CH(N_CH), .FIFO_AW(MUX_FIFO_AW)
   ) mux (
      .clk(wb_clk), .rst(mux_rst),
      .rxd_i(uart_rxd), .txd_o(uart_txd),
      .rx_data_o(mx_rx_data),
      .rx_valid_o(mx_rx_valid),
      .rx_ready_i(mx_rx_ready),
      .tx_data_i(mx_tx_data),
      .tx_valid_i(mx_tx_valid),
      .tx_ready_o(mx_tx_ready),
      .rx_drops_o(mx_rx_drops), .tx_drops_o(mx_tx_drops),
      .ferr_o(),
      .rst_req_o(mux_rst_req), .pwr_req_o(mux_pwr_req)
   );

   // channels 0 (console), 1 and 2 (the ports)
   assign {ch2_rx_data_o, c1_rx_data, vc_rx_data}    = mx_rx_data[23:0];
   assign {ch2_rx_valid_o, c1_rx_valid, vc_rx_valid} = mx_rx_valid[2:0];
   assign mx_rx_ready[2:0]                           = {ch2_rx_ready_i, c1_rx_ready, vc_rx_ready};
   assign mx_tx_data[23:0]                           = {ch2_tx_data_i, c1_tx_data, vc_tx_data};
   assign mx_tx_valid[2:0]                           = {ch2_tx_valid_i, c1_tx_valid, vc_tx_valid};
   assign {ch2_tx_ready_o, c1_tx_ready, vc_tx_ready} = mx_tx_ready[2:0];
   assign mux_rx_drops_o = mx_rx_drops[23:0];
   assign mux_tx_drops_o = mx_tx_drops[23:0];

   assign dbg_rx_ready_o = 1'b0;                      // the ports dbg_* are not used with the multiplexer
   assign dbg_tx_data_o  = 8'h00;
   assign dbg_tx_valid_o = 1'b0;

   if (DEBUG)
   begin : g_dbgch
      // channel 4 is the debug module (docs/wb-dbg.md); the module does not know the resets of the multiplexer, it keeps its state
      assign d_rx_data                  = mx_rx_data[39:32];
      assign d_rx_valid                 = mx_rx_valid[4];
      assign mx_rx_ready[4]             = d_rx_ready;
      assign mx_tx_data[39:32]          = d_tx_data;
      assign mx_tx_valid[4]             = d_tx_valid;
      assign d_tx_ready                 = mx_tx_ready[4];
      if (!PANEL)
      begin : g_nopanel_ch
         assign mx_rx_ready[3]          = 1'b1;
         assign mx_tx_data[31:24]       = 8'h00;
         assign mx_tx_valid[3]          = 1'b0;
      end
   end
   else
   begin : g_nodbgch
      assign d_rx_data  = 8'h00;
      assign d_rx_valid = 1'b0;
      assign d_tx_ready = 1'b1;
   end

   if (PANEL)
   begin : g_panel
      //
      // channel 3 is the virtual GPIO panel: the LEDs of the SoC and the keys. It survives the resets
      // like the multiplexer, so the virtual key presses of the host stay.
      //
      // the LEDs of the panel: the 8 of the SoC, then the PANEL_XLEDS of the board, then (PANEL_DEBUG) 7 of the console UART
      localparam  PANEL_LEDS = PANEL_SOC_LEDS + PANEL_XLEDS + (PANEL_DEBUG ? 7 : 0);
      wire [18:0] led_soc    = {11'b0, leds} & ((19'd1 << PANEL_SOC_LEDS) - 1'b1);
      wire [18:0] led_x      = ({15'b0, panel_xleds_i} & ((19'd1 << PANEL_XLEDS) - 1'b1)) << PANEL_SOC_LEDS;
      wire [18:0] led_base   = led_soc | led_x;
      wire [18:0] led_dbg    = PANEL_DEBUG ? ({12'b0, uart_dbg} << (PANEL_SOC_LEDS + PANEL_XLEDS)) : 19'd0;
      wire [18:0] panel_dbg_leds = led_base | led_dbg;

      wb_panel #(
         .N_OUT(PANEL_LEDS), .N_IN(PANEL_KEYS), .CPU_ID(PANEL_CPU_ID), .PLL_MHZ(SYSCLK / 1000000), .PLL_10KHZ((SYSCLK + 5000) / 10000),
         .BOARD_ID(PANEL_BOARD_ID),
         .MEM_TYPE((MEM_TYPE != 0) ? MEM_TYPE : (MEM_EXT ? 0 : 1)),
         .MEM_10KHZ(MEM_10KHZ), .CACHE_AW(MEM_CACHE_AW), .CACHE_BL(MEM_CACHE_BL), .CACHE_WB2(MEM_CACHE_WB2), .MEM_KB_LOG2((MEM_KB_LOG2 != 0) ? MEM_KB_LOG2 : (MEM_AW - 9)), .WIN_KB_LOG2(MEM_AW - 9),
         .STAT_TYPE(PANEL_STAT_TYPE), .STAT_NIBBLES(PANEL_STAT_NIBBLES),
         .STAT_GAP(MUX ? (SYSCLK / LINK_BAUD) * 10 + 10 : 0),
         .GAP_CLKS(SYSCLK / 1000), .REFRESH_CLKS(SYSCLK * 2)
      ) panel (
         .clk(wb_clk), .rst(mux_rst),
         .out_i(panel_dbg_leds[PANEL_LEDS-1:0]), .in_i(panel_keys_i), .in_o(panel_keys_o), .stat_i(panel_stat_i),
         .rx_data_i(mx_rx_data[31:24]), .rx_valid_i(mx_rx_valid[3]), .rx_ready_o(mx_rx_ready[3]),
         .tx_data_o(mx_tx_data[31:24]), .tx_valid_o(mx_tx_valid[3]), .tx_ready_i(mx_tx_ready[3])
      );
   end
   else
   begin : g_nopanel
      assign panel_keys_o = panel_keys_i;
   end

   wire [6:0]  uart_dbg;

   wb_uart_vc #(.REFCLK(SYSCLK), .BAUD(BAUD_RATE)) uart
   (
      .wb_clk_i(wb_clk),
      .wb_rst_i(sys_init),
      .wb_adr_i(s_adr[2:0]),
      .wb_dat_i(s_out),
      .wb_dat_o(s_dat[31:16]),
      .wb_cyc_i(s_cyc),
      .wb_we_i(s_we),
      .wb_stb_i(s_stb[1]),
      .wb_ack_o(s_ack[1]),

      .tx_data_o(vc_tx_data), .tx_valid_o(vc_tx_valid), .tx_ready_i(vc_tx_ready),
      .rx_data_i(vc_rx_data), .rx_valid_i(vc_rx_valid), .rx_ready_o(vc_rx_ready),

      .tx_irq_o(tx_irq),
      .tx_ack_i(tx_ack),
      .rx_irq_o(rx_irq),
      .rx_ack_i(rx_ack),

      .dbg_o(uart_dbg)
   );
   assign uart_rts = 1'b0;

   if (READER)
   begin : g_reader
      //
      // channel 1 is the paper tape reader: request tokens go to the host, tape bytes come back
      //
      wb_pc11r #(.FIFO_AW(READER_FIFO_AW), .BATCH((READER_FIFO_AW > 0) ? (1 << (READER_FIFO_AW - 1)) : 1),
                 .QUIET_CLKS((SYSCLK / 1000000) * READER_QUIET_US)) rdr
      (
         .wb_clk_i(wb_clk),
         .wb_rst_i(sys_init),
         .wb_adr_i(s_adr[2:0]),
         .wb_dat_i(s_out),
         .wb_dat_o(s_dat[79:64]),
         .wb_cyc_i(s_cyc),
         .wb_we_i(s_we),
         .wb_stb_i(s_stb[4]),
         .wb_ack_o(s_ack[4]),

         .req_data_o(c1_tx_data), .req_valid_o(c1_tx_valid), .req_ready_i(c1_tx_ready),
         .rx_data_i(c1_rx_data), .rx_valid_i(c1_rx_valid), .rx_ready_o(c1_rx_ready)
      );
      assign ch1_rx_data_o  = 8'h00;
      assign ch1_rx_valid_o = 1'b0;
      assign ch1_tx_ready_o = 1'b0;
   end
   else
   begin : g_ch1_ports
      // channel 1 is brought out as byte-stream ports
      assign ch1_rx_data_o  = c1_rx_data;
      assign ch1_rx_valid_o = c1_rx_valid;
      assign c1_rx_ready    = ch1_rx_ready_i;
      assign c1_tx_data     = ch1_tx_data_i;
      assign c1_tx_valid    = ch1_tx_valid_i;
      assign ch1_tx_ready_o = c1_tx_ready;
      assign s_dat[79:64]   = 16'h0000;
      assign s_ack[4]       = 1'b0;
   end
end
endgenerate

generate
if (BOOT_ROM)
begin : g_bootrom
   wb_bootrom #(.ADDR_W(ADDR_W), .ROM_AW(BOOT_ROM_AW), .ROMF(BOOT_ROMF)) bootrom
   (
      .wb_clk_i(wb_clk), .wb_adr_i(s_adr), .wb_dat_o(s_dat[95:80]),
      .wb_cyc_i(s_cyc), .wb_we_i(s_we), .wb_stb_i(s_stb[5]), .wb_ack_o(s_ack[5])
   );
end
else
begin : g_nobootrom
   assign s_dat[95:80] = 16'h0000;
   assign s_ack[5]     = 1'b0;
end
endgenerate

assign x_adr_o = s_adr;
assign x_dat_o = s_out;
assign x_cyc_o = s_cyc;
assign x_we_o  = s_we;
assign x_sel_o = s_sel;
generate
if (XSLV)
begin : g_xslv
   assign x_stb_o       = s_stb[6];
   assign s_dat[111:96] = x_dat_i;
   assign s_ack[6]      = x_ack_i;
end
else
begin : g_noxslv
   assign x_stb_o       = 1'b0;
   assign s_dat[111:96] = 16'h0000;
   assign s_ack[6]      = 1'b0;
end
endgenerate

generate
if (TIMER)
begin : g_timer
   wb_timer #(.ADDR_W(ADDR_W), .SYSCLK(SYSCLK)) timer
   (
      .wb_clk_i(wb_clk), .wb_rst_i(sys_init), .wb_adr_i(s_adr), .wb_dat_i(s_out), .wb_dat_o(s_dat[127:112]),
      .wb_cyc_i(s_cyc), .wb_stb_i(s_stb[7]), .wb_we_i(s_we), .wb_sel_i(s_sel), .wb_ack_o(s_ack[7]),
      .bus_cycle_i(wb_cyc & wb_stb & wb_ack)
   );
end
else
begin : g_notimer
   assign s_dat[127:112] = 16'h0000;
   assign s_ack[7]       = 1'b0;
end
endgenerate

wb_gpio #(.ADDR_W(ADDR_W), .SNOOP(CPU_REGS == 1), .SEL_BIT(CPU_REGS ? 0 : GPIO_SEL)) gpio
(
   .wb_clk_i(wb_clk), .wb_rst_i(sys_init), .wb_adr_i(s_adr), .wb_dat_i(s_out),
   .wb_dat_o(s_dat[47:32]), .wb_cyc_i(s_cyc), .wb_stb_i(s_stb[2]), .wb_we_i(s_we),
   .wb_sel_i(s_sel), .wb_ack_o(s_ack[2]),
   .gpio0_o(reg0), .gpio1_o(reg1)
);

// Interrupt sources of the VIC (the lowest index wins, see below): the debug interrupt (DEBUG = 1, priority 7), the console receiver and transmitter, the board
// peripheral (XIRQ = 1, X_PRIO / X_VEC; its request is latched until the CPU takes the vector)
localparam NDBG = (DEBUG != 0) ? 1 : 0;
localparam NX   = (XIRQ != 0) ? 1 : 0;
localparam NI   = 2 + NDBG + NX;
wire [NI*16-1:0]  vic_ivec;
wire [NI-1:0]     vic_ireq, vic_iack;
reg               x_pend;
wire              x_iack;

// the request is latched until the CPU takes the vector (the peripheral gives a pulse); a request that is pending at the start does no harm:
// vm2 and f11 read their start address from the VIC with the unaddressed tag, vm3, lsi, am4 from the memory
always @(posedge wb_clk or posedge vm_dclo)
   if (vm_dclo)             x_pend <= 1'b0;
   else if (x_iack | sys_init) x_pend <= 1'b0;
   else if (NX != 0 && x_irq_i) x_pend <= 1'b1;

// XDBG: counters of the request path, free running from the configuration (take differences)
generate
if (XDBG != 0 && NX != 0)
begin : g_xdbg
   reg [31:0] c_irq = 0, c_iack = 0;
   reg [15:0] c_drop = 0, c_merge = 0, c_spur = 0, c_stuck = 0, tmr = 0;
   always @(posedge wb_clk)
   begin
      if (x_irq_i)                          c_irq   <= c_irq + 1'b1;
      if (x_iack)                           c_iack  <= c_iack + 1'b1;
      if (x_irq_i & (x_iack | sys_init))    c_drop  <= c_drop + 1'b1;        // the clear wins: the pulse is lost
      if (x_irq_i & x_pend & ~x_iack)       c_merge <= c_merge + 1'b1;       // the request was already pending
      if (x_iack & ~x_lvl_i)                c_spur  <= c_spur + 1'b1;        // the vector is taken while the device has no request
      if (x_lvl_i & ~x_pend & ~x_irq_i)     tmr <= (tmr == 16'hFFFF) ? tmr : tmr + 1'b1;
      else                                  tmr <= 16'h0000;
      if (tmr == 16'hFFFE)                  c_stuck <= c_stuck + 1'b1;       // the level has been high without a request for 65 k clocks
   end
   assign xdbg_o = {c_irq, c_iack, c_drop, c_merge, c_spur, c_stuck, 14'd0, x_pend, x_lvl_i};
end
else
begin : g_noxdbg
   assign xdbg_o = 144'd0;
end
endgenerate

// index of the sources in the VIC: wb_vic takes the LOWEST index among the pending requests whatever their priority, so the order follows the priority:
// debug (7) 0, console receiver and transmitter (7), the board peripheral (X_PRIO, 5) last: a request that the PSW masks must not hide a console request of a higher level
localparam IRX = NDBG;
localparam IX  = NDBG + 2;
assign vic_ivec[IRX*16 +: 32] = {{1'b0, UART_PRIO, TX_VEC}, {1'b0, UART_PRIO, RX_VEC}};
assign vic_ireq[IRX +: 2]     = {tx_irq, rx_irq};
assign rx_ack                 = vic_iack[IRX];
assign tx_ack                 = vic_iack[IRX+1];
generate
if (NX)
begin : g_xirq
   assign vic_ivec[IX*16 +: 16] = {1'b0, X_PRIO[2:0], X_VEC};
   assign vic_ireq[IX]          = x_pend;
   assign x_iack                = vic_iack[IX];
end
else
begin : g_noxirq
   assign x_iack = 1'b0;
end
if (NDBG)
begin : g_dbgirq
   assign vic_ivec[15:0] = {1'b0, 3'o7, DBG_VEC};
   assign vic_ireq[0]    = dbg_irq;
   assign dbg_iack       = vic_iack[0];
end
else
begin : g_nodbgirq
   assign dbg_iack = 1'b0;
end
endgenerate

wb_vic #(.N(NI)) vic
(
   .wb_clk_i(wb_clk), .wb_rst_i(vm_dclo), .wb_irq_o(vm_virq), .wb_dat_o(vm_ivec), .wb_stb_i(vm_istb), .wb_ack_o(vm_iack),
   .wb_una_i(vm_una), .rsel(start_w),
   .ivec(vic_ivec), .ireq(vic_ireq), .iack(vic_iack)
);

//______________________________________________________________________________
//
// Simulation stop flag and console
//
assign tty_end  = wb_stb & wb_cyc & ((wb_adr == END_ADDR0) | (wb_adr == END_ADDR1));
assign tty_dat  = wb_out[7:0];
assign tty_stb  = (wb_adr == 22'o17777566) & wb_stb & wb_we & wb_ack;

assign seg_hex0 = reg0[7:0];
assign seg_hex1 = reg0[15:8];
assign seg_hex2 = reg1[7:0];
assign seg_hex3 = reg1[15:8];

assign leds[0]  = ena_timer;
assign leds[1]  = ena_slow;
assign leds[2]  = ext_halt;
assign leds[3]  = vm_aclo;
assign leds[4]  = vm_dclo;
assign leds[5]  = sys_rst;
assign x_init_o = sys_init;
assign leds[6]  = pwr_rst;
assign leds[7]  = vm_virq[7];

endmodule
