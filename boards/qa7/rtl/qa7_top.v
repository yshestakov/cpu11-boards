// SPDX-License-Identifier: MIT
//______________________________________________________________________________
//
// Top module for the QMTECH Artix-7 DDR3 core board with the daughter board (QA7)
//
// Based on xen/qa7/rtl/qa7_top.v of cpu11 (Copyright (c) 2020 by yshestakov@gmail.com),
// same ports and pins, but the CPU is the generic wb_soc of the cpu11-boards library
// with the console over the multiplexed serial link (wb_uart_mux):
//
//   cp2102 USB-UART  <-- 921600 baud link -->  wb_uart_mux
//                                                 ch0  PDP-11 console (wb_uart_vc)
//                                                 ch1  paper tape reader (QA7_READER = 1) or discarded
//                                                 ch2  supervisor console, echo (bring-up test)
//                                                 ch3  virtual GPIO panel (QA7_PANEL = 1, wb_panel): LEDs and keys
//
// Macros (set by qa7.core): QA7_CPU_REGS, QA7_ACK_UNMAPPED, QA7_START (t11), QA7_MEM_AW, QA7_GPIO_ADDR, QA7_GPIO_AMASK, QA7_GPIO_SEL (RAM size and the
// position of the display registers, per CPU), QA7_PLL (module name of the PLL from xpll.v),
// QA7_SYS_CLOCK (its frequency, Hz), QA7_LINK_BAUD (see below), QA7_READER (1 - channel 1 is the
// PC11 paper tape reader at 177550, for the bootstrap loader; 0 or not defined - channel 1 discards).
//
// Reset buttons (active low, either one): SW1 of the DAUGHTER board (qa7_button[0]) and SW2 of
// the CORE board (qa7_reset_n, pin K5, pulled up by 4.7k, SW2 pulls it to GND): short press -
// warm reset, hold for a second - power reset. The multiplexer commands ESC 0xFE / 0xFD do the same.
// SW1 of the CORE board is PROG_B: it erases the FPGA configuration, do not use it.
//______________________________________________________________________________
//
`ifndef QA7_TIMER
`define QA7_TIMER 0                 // 1 - the counters wb_timer (clock and bus cycles) at 17777500
`endif
`ifndef QA7_READER
`define QA7_READER 0
`endif
`ifndef QA7_MEM_AW
`define QA7_MEM_AW 13               // RAM size, address width in words: 13 - 16 KB, 14 - 32 KB (vm3, f11)
`endif
`ifndef QA7_GPIO_ADDR
`define QA7_GPIO_ADDR 4194240       // display registers: 22'o17777700 (decimal, for a Vivado define)
`endif
`ifndef QA7_GPIO_AMASK
`define QA7_GPIO_AMASK 4194288      // 22'o17777760
`endif
`ifndef QA7_CPU_REGS
`define QA7_CPU_REGS 0              // wb_soc CPU_REGS: 1 - vm1 register block, 2 - t11 (IREQ/IVEC at 177700)
`endif
`ifndef QA7_ACK_UNMAPPED
`define QA7_ACK_UNMAPPED 0          // 1 - acknowledge the unmapped addresses (t11 has no bus timeout)
`endif
`ifndef QA7_MUX_FIFO_AW
`define QA7_MUX_FIFO_AW 6           // FIFO of every channel of the link, 2**n bytes each direction (9 = 512 bytes for the wb_sdsrv targets: 63 words per frame, tools/sdsrv.py --words 63)
`endif
`ifndef QA7_READER_FIFO_AW
`define QA7_READER_FIFO_AW 0        // the reader (channel 1): 0 - one byte per round trip to the host, 5 - a read-ahead FIFO of 32 bytes (the host must understand the rewind token: cpu11_mux.py --lda-blank)
`endif

`ifndef QA7_BOOT_ROM
`define QA7_BOOT_ROM 0              // 1 - the boot ROM (wb_bootrom, the absolute loader) at 0173000, the CPU starts from it; the program is loaded from the reader (channel 1 of the link)
`endif

`ifndef QA7_START
`define QA7_START 0                 // start word of the CPU (ext_una); t11: BSEL pins, 5 = start at address 0
`endif
`ifndef QA7_DEBUG
`define QA7_DEBUG 0                  // 1 - the debug module of the PDP-11 (docs/wb-dbg.md) on channel 4 of the link
`endif
`ifndef QA7_PANEL
`define QA7_PANEL 1                  // 1 - virtual GPIO panel on channel 3 (6 keys: SW1..SW5 of the daughter board, SW2 of the core board)
`endif
`ifndef QA7_PANEL_DEBUG
`define QA7_PANEL_DEBUG 0           // 1 - 7 more LEDs on the panel show the state of the console UART (debugging)
`endif
`ifndef QA7_CPU_ID
`define QA7_CPU_ID 0                // CPU ID reported by the panel: 1 vm1, 2 vm2, 3 vm3, 4 lsi, 5 t11, 6 f11, 7 am4
`endif
`ifndef QA7_GPIO_SEL
`define QA7_GPIO_SEL 0              // address bit that selects display register 1
`endif

`ifndef QA7_MEM_GNT
`define QA7_MEM_GNT 0               // 1 (with the DDR3) - the grant of the CPU is withdrawn while a RAM access is outstanding: the bus timer of the CPU stands still (wb_soc MEM_GNT)
`endif

`ifndef QA7_XDBG
`define QA7_XDBG 0              // 1: counters of the interrupt request path of wb_soc in the panel statistics record (debug, replaces the cache counters)
`endif

`ifdef QA7_DDR3
// The RAM of the PDP-11 is the DDR3 (boards/qa7/ddr3, docs/ddr3.md): MIG + the cache bridge wb_ddr3; the SoC clock is made from the
// ui_clk (100 MHz) of the MIG by an MMCM (QA7_DDR3_DIV), the CPU is held in reset until the DDR3 is calibrated.
// QA7_SYS_CLOCK must be 800000000 / QA7_DDR3_DIV.
`define QA7_MEM_EXT 1
`define QA7_MEM_TYPE 3              // reported by the panel: DDR3, 256 MB = 2**18 KB (MT41J128M16)
`define QA7_MEM_KB_LOG2 18
`define QA7_MEM_10KHZ ((`QA7_DDR3_CDC != 0) ? ((`QA7_SYS_CLOCK + 5000) / 10000) : 10000)  // reported by the panel: the clock of the latency counters: ui_clk (100 MHz), with QA7_DDR3_CDC the SoC clock (wb_ddr3_cc counts its clocks)
`define QA7_MEM_CACHE_AW `QA7_DDR3_CACHE_AW
`define QA7_MEM_CACHE_BL 8          // a line is a burst of 8 16-bit words
`define QA7_STAT_TYPE 1             // the panel reports the cache counters of wb_ddr3 (statistics record type 1, 36 nibbles, docs/panel.md)
`define QA7_STAT_NIBBLES 36
`define QA7_PANEL_STAT ((`QA7_XDBG != 0) ? {112'd0, xdbg} : {112'd0, cnt_hit, cnt_miss, cnt_evict, cnt_slow, lat_max})
`ifndef QA7_DDR3_CACHE_AW
`define QA7_DDR3_CACHE_AW 11        // lines of the cache: 2**11 = 2048 lines of 16 bytes = 32 KB
`endif
`ifndef QA7_DDR3_DIV
`define QA7_DDR3_DIV 16             // SoC clock = 800 MHz / DIV: 16 - 50 MHz (ui_clk / 2), 8 - 100 MHz (ui_clk)
`endif
`ifndef QA7_DDR3_CDC
`define QA7_DDR3_CDC 0              // 1: the cache of the DDR3 bridge runs in the clock of the SoC, only lines cross into ui_clk (wb_ddr3_cc, docs/ddr3.md): any SoC clock
`endif
`ifndef QA7_DDR3_MULT10
`define QA7_DDR3_MULT10 80          // the VCO of the MMCM of the SoC clock = 100 MHz * MULT10 / 10 (80: 800 MHz; 85: 850 MHz, then 85 MHz is DIV 10)
`endif
`ifndef QA7_SD_DIV
`define QA7_SD_DIV 16               // the SD clock (QA7_SDASYNC) = VCO / QA7_SD_DIV: 16 at 800 MHz, 17 at 850 MHz: 50 MHz
`endif
`ifndef QA7_DDR3_ACK_HOLD
`define QA7_DDR3_ACK_HOLD 2         // clocks of ui_clk the bridge holds the acknowledge: 2 for the half rate SoC, 1 for the same rate
`endif
`ifndef QA7_DDR3_IMG_LINES
`define QA7_DDR3_IMG_LINES 2048     // lines taken from the test image (test128.mem, made from test.mem by ddr3/mem128.tcl), 16 bytes each: 2048 = 32 KB
`endif
`else
`define QA7_MEM_EXT 0
`define QA7_MEM_TYPE 0              // block RAM (the panel computes the size from QA7_MEM_AW)
`define QA7_MEM_KB_LOG2 0
`define QA7_MEM_10KHZ 0
`define QA7_MEM_CACHE_AW 0
`define QA7_MEM_CACHE_BL 0
`define QA7_STAT_TYPE 0
`define QA7_STAT_NIBBLES 0
`define QA7_PANEL_STAT 256'd0
`endif

module qa7_top
(
   input          qa7_clock_50,     // clock input 50 MHz
                                    //
`ifndef QA7_SDIO                    // with the microSD slot: K5 (SW2) is the SD_CMD pin, the button is not available (the daughter board has the same reset in SW1)
   input          qa7_reset_n,      // push reset button, core board SW2
`endif
   input    [4:0] qa7_button,       // push button [4:0], daughter board
`ifdef QA7_SDIO                     // E6 (the LED 0 of the core board) is the SD_CLK pin
   output   [5:1] qa7_led,          // led outputs: [5:1] - daughter board
`else
   output   [5:0] qa7_led,          // led outputs: 0 - core board, [5:1] - daughter board
`endif
   output   [7:0] qa7_hex,          // seven segment digit mask
   output   [2:0] qa7_hsel,         // seven segment digit select
                                    //
   output         qa7_uart_txd,     // UART transmitter
   input          qa7_uart_rxd,     // UART receiver
                                    //
   inout   [1:0]  qa7_gpio1         // GPIO Connection 1
`ifdef QA7_SDIO
   ,                                // the microSD slot of the daughter board (1-bit SD mode, docs/sdcard.md, docs/board-qa7.md)
   output         qa7_sd_clk,
   inout          qa7_sd_cmd,
   inout          qa7_sd_dat0,
`ifdef QA7_SDIO4                    // QA7_SDIO4: 4-bit SD mode, DAT1 .. DAT3 are data lines (after ACMD6 and the width field of the PHY register: docs/sdcard.md)
   inout          qa7_sd_dat1,
   inout          qa7_sd_dat2,
   inout          qa7_sd_dat3
`else
   input          qa7_sd_dat1,      // DAT1 .. DAT3 are only inputs, nothing drives them (DAT3 low at CMD0 would select the SPI mode)
   input          qa7_sd_dat2,
   input          qa7_sd_dat3
`endif
`endif
`ifdef QA7_DDR3
   ,
   inout  [15:0]  ddr3_dq,
   inout  [1:0]   ddr3_dqs_n,
   inout  [1:0]   ddr3_dqs_p,
   output [13:0]  ddr3_addr,
   output [2:0]   ddr3_ba,
   output         ddr3_ras_n,
   output         ddr3_cas_n,
   output         ddr3_we_n,
   output         ddr3_reset_n,
   output [0:0]   ddr3_ck_p,
   output [0:0]   ddr3_ck_n,
   output [0:0]   ddr3_cke,
   output [1:0]   ddr3_dm,
   output [0:0]   ddr3_odt
`endif
);

localparam SYSCLK = `QA7_SYS_CLOCK;

//______________________________________________________________________________
//
wire        sys_clk_p;           // system positive clock (all buses)
wire        sys_clk_n;           // system negative clock (180 phase shift)
wire        sys_plock;           //
wire        ena_us, ena_ms;      //
wire        sys_rst, pwr_rst;    //

reg   [2:0] hsel;                //
wire  [7:0] seg_hex0;            // seven segment digit 0
wire  [7:0] seg_hex1;            // seven segment digit 1
wire  [7:0] seg_hex2;            // seven segment digit 2
wire  [7:0] seg_hex3;            // seven segment digit 3
wire  [7:0] leds;                // output LEDs
wire        tty_end, tty_stb;    // debug (unused on the board)
wire  [7:0] tty_dat;             //
wire        uart_rts;            //
// Keys of the panel, 1 = pressed: 0..4 SW1..SW5 of the daughter board, 5 SW2 of the core board. The effective
// keys (physical OR the virtual presses of the host) are the reset buttons: SW1 and SW2, active low for wb_rst.
`ifdef QA7_SDIO
wire        qa7_reset_n = 1'b1;   // no SW2 (see the ports)
`endif
wire  [5:0] panel_keys_i = ~{qa7_reset_n, qa7_button};
wire  [5:0] panel_keys_o;
`ifdef QA7_NO_SW2
wire        reset_btn_n = ~panel_keys_o[0];                      // SW2 of the core board is not a reset (timing experiment)
`else
wire        reset_btn_n = ~(panel_keys_o[0] | panel_keys_o[5]);  // either reset button, active low
`endif

// channel 2 (supervisor console): echo, a link test that needs no PDP-11
wire  [7:0] ch2_data;
wire        ch2_valid, ch2_ready;
wire  [7:0] ch2_tx_data;                // to the host: the echo, or with QA7_SDSRV the answers of wb_sdsrv
wire        ch2_tx_valid, ch2_tx_ready;
`ifndef QA7_SDSRV
assign ch2_tx_data = ch2_data, ch2_tx_valid = ch2_valid, ch2_ready = ch2_tx_ready;   // the echo of the link test
`endif
// channel 1 (reader): bytes from the host are discarded, nothing is sent
wire  [7:0] ch1_data;
wire        ch1_valid;

//______________________________________________________________________________
//
// Clock: the PLL feeds both phases of the system clock
//
// RAM window of the SoC (wb_soc MEM_EXT = 1): the Wishbone master port, in the clock of the SoC
wire [21:0] mem_adr;
wire [15:0] mem_dat_w, mem_dat_r;
wire        mem_cyc, mem_stb, mem_we, mem_ack;
wire  [1:0] mem_sel;
wire        mem_ready;

`ifdef QA7_DDR3
wire        clk200, pll200_locked;
qa7_pll200 pll200 (.inclk0(qa7_clock_50), .c0(clk200), .c1(), .locked(pll200_locked));   // 200 MHz for the MIG

wire        ui_clk, ui_rst, ddr3_calib;
wire [31:0] cnt_hit, cnt_miss, cnt_evict, cnt_slow;
wire [15:0] lat_max;
// the reset of the cache in the clock of the SoC (QA7_DDR3_CDC = 1): released synchronously when the MMCM of the SoC clock has locked
reg [1:0] ddr3_rs = 2'b00;
always @(posedge sys_clk_p or negedge sys_plock)
   if (!sys_plock) ddr3_rs <= 2'b00;
   else            ddr3_rs <= {ddr3_rs[0], 1'b1};
wb_ddr3_mig #(.ADDR_W(22), .CACHE_AW(`QA7_DDR3_CACHE_AW), .PRELOAD_LINES(`QA7_DDR3_IMG_LINES), .ACK_HOLD(`QA7_DDR3_ACK_HOLD), .IMG_WIDE(1), .MEMF("test128.mem"), .CDC(`QA7_DDR3_CDC)) ddr3
(
   .ddr3_dq(ddr3_dq), .ddr3_dqs_n(ddr3_dqs_n), .ddr3_dqs_p(ddr3_dqs_p), .ddr3_addr(ddr3_addr), .ddr3_ba(ddr3_ba),
   .ddr3_ras_n(ddr3_ras_n), .ddr3_cas_n(ddr3_cas_n), .ddr3_we_n(ddr3_we_n), .ddr3_reset_n(ddr3_reset_n),
   .ddr3_ck_p(ddr3_ck_p), .ddr3_ck_n(ddr3_ck_n), .ddr3_cke(ddr3_cke), .ddr3_dm(ddr3_dm), .ddr3_odt(ddr3_odt),
   .sys_clk_i(clk200), .sys_rst(pll200_locked),                  // not the buttons: a CPU reset must not recalibrate the DDR3
   .ui_clk(ui_clk), .ui_rst(ui_rst), .init_calib_complete(ddr3_calib), .wb_clk_i(sys_clk_p), .wb_rst_i(~ddr3_rs[1]),
   .wb_adr_i(mem_adr), .wb_dat_i(mem_dat_w), .wb_dat_o(mem_dat_r), .wb_cyc_i(mem_cyc), .wb_we_i(mem_we),
   .wb_sel_i(mem_sel), .wb_stb_i(mem_stb), .wb_ack_o(mem_ack),
   .cnt_hit(cnt_hit), .cnt_miss(cnt_miss), .cnt_evict(cnt_evict), .lat_max(lat_max), .cnt_slow(cnt_slow)
);

`ifdef QA7_SDASYNC
wire        sd_ctl_clk;                                          // the clock of the SD controller: 50 MHz from the same MMCM, whatever the clock of the SoC (wb_sdio ASYNC = 1)
qa7_ui_pll #(.DIV(`QA7_DDR3_DIV), .MULT10(`QA7_DDR3_MULT10), .SD_DIV(`QA7_SD_DIV)) uipll (.clk_in(ui_clk), .c0(sys_clk_p), .c1(sys_clk_n), .c2(sd_ctl_clk), .locked(sys_plock));   // the clock of the SoC
`else
qa7_ui_pll #(.DIV(`QA7_DDR3_DIV), .MULT10(`QA7_DDR3_MULT10)) uipll (.clk_in(ui_clk), .c0(sys_clk_p), .c1(sys_clk_n), .c2(), .locked(sys_plock));   // the clock of the SoC
`endif

reg [1:0] calib_s;                                               // the level crosses into the clock of the SoC
always @(posedge sys_clk_p) calib_s <= {calib_s[0], ddr3_calib};
assign mem_ready = calib_s[1];
`else
`QA7_PLL corepll
(
   .inclk0(qa7_clock_50),
   .c0(sys_clk_p),
   .c1(sys_clk_n),
   .locked(sys_plock)
);
assign mem_dat_r = 16'h0000;
assign mem_ack   = 1'b0;
assign mem_ready = 1'b1;
`endif

//______________________________________________________________________________
//
// The SoC. osc_clk is the system clock (qa7_clock_50 can feed the PLL only),
// so OSCCLK is SYSCLK: the millisecond counters of wb_rst run from it.
//
// The link divisor is SYSCLK / QA7_LINK_BAUD rounded down; QA7_LINK_BAUD is chosen so that
// it is (almost) exact: 95 MHz / 922000 = 103.04, floor 103, the real rate is 922330 baud, 0.08 % from 921600.
//
`ifdef QA7_SDIO
wire [21:0] x_adr;
wire [15:0] x_dat_w, x_dat_r;
wire        x_cyc, x_stb, x_we, x_ack;
wire  [1:0] x_sel;
`ifdef QA7_SDCOPY
wire        x_lvl;
wire [143:0] xdbg;
wire        x_irq;                // the interrupt of wb_sdio (vector 0200, BR5), latched by wb_soc (XIRQ)
wire        x_init;               // INIT of the CPU: clears IE and INT of the CSR of wb_sdio
wire [21:0] cp_adr;               // the copy engine of wb_sdio: the second master of wb_soc (DMA = 1, docs/wb-sdcopy.md)
wire [15:0] cp_dat;
wire        cp_cyc, cp_stb, cp_we, cp_ack, cp_gnt;
wire  [1:0] cp_sel;
`endif
`endif

wb_soc #(
   .OSCCLK(SYSCLK),
   .SYSCLK(SYSCLK),
   .BAUD_RATE(115200),
   .MUX(1),
   .DEBUG(`QA7_DEBUG),
   .PANEL(`QA7_PANEL),
   .PANEL_DEBUG(`QA7_PANEL_DEBUG),
   .PANEL_KEYS(6),
   .PANEL_CPU_ID(`QA7_CPU_ID),
   .PANEL_BOARD_ID(1),
   .READER(`QA7_READER),
   .READER_FIFO_AW(`QA7_READER_FIFO_AW),
   .MUX_FIFO_AW(`QA7_MUX_FIFO_AW),
   .MEM_AW(`QA7_MEM_AW),
   .MEM_EXT(`QA7_MEM_EXT),
   .MEM_GNT(`QA7_MEM_GNT),
   .BOOT_ROM(`QA7_BOOT_ROM),
   .TIMER(`QA7_TIMER),
`ifdef QA7_SDIO
   .XSLV(1),
`ifdef QA7_SDCOPY
   .XDBG(`QA7_XDBG),
   .XIRQ(1),                        // SD.SYS is interrupt driven: vector 0200, BR5 (the default X_PRIO)
   .DMA(1),                         // the copy engine of wb_sdio: the second master and the arbiter
`endif
`endif
   .MEM_TYPE(`QA7_MEM_TYPE),
   .MEM_KB_LOG2(`QA7_MEM_KB_LOG2),
   .MEM_10KHZ(`QA7_MEM_10KHZ),
   .MEM_CACHE_AW(`QA7_MEM_CACHE_AW),
   .MEM_CACHE_BL(`QA7_MEM_CACHE_BL),
   .MEM_CACHE_WB2(1),
   .PANEL_STAT_TYPE(`QA7_STAT_TYPE),
   .PANEL_STAT_NIBBLES(`QA7_STAT_NIBBLES),
   .GPIO_ADDR(`QA7_GPIO_ADDR),
   .GPIO_AMASK(`QA7_GPIO_AMASK),
   .GPIO_SEL(`QA7_GPIO_SEL),
   .CPU_REGS(`QA7_CPU_REGS),
   .ACK_UNMAPPED(`QA7_ACK_UNMAPPED),
   .LINK_BAUD(`QA7_LINK_BAUD)
) soc
(
   .osc_clk(sys_clk_p),
   .sys_clk_p(sys_clk_p),
   .sys_clk_n(sys_clk_n),
   .sys_plock(sys_plock),
   .sys_us(ena_us),
   .sys_ms(ena_ms),
   .sys_rst(sys_rst),
   .pwr_rst(pwr_rst),

   .ext_reset(reset_btn_n),
   .ext_ready(mem_ready),
   .sup_rst(1'b0),
   .sup_pwr(1'b0),
   .ext_una(`QA7_START),
   .ext_boot(2'b11),
   .ext_bootrom(`QA7_BOOT_ROM),
   .ext_halt(1'b0),
   .ena_timer(1'b1),
   .ena_slow(1'b0),

   .uart_rxd(qa7_uart_rxd),
   .uart_txd(qa7_uart_txd),
   .uart_cts(1'b0),
   .uart_rts(uart_rts),

   .ch1_rx_data_o(ch1_data),
   .ch1_rx_valid_o(ch1_valid),
   .ch1_rx_ready_i(1'b1),
   .ch1_tx_data_i(8'h00),
   .ch1_tx_valid_i(1'b0),
   .ch1_tx_ready_o(),

   .ch2_rx_data_o(ch2_data),
   .ch2_rx_valid_o(ch2_valid),
   .ch2_rx_ready_i(ch2_ready),
   .ch2_tx_data_i(ch2_tx_data),
   .ch2_tx_valid_i(ch2_tx_valid),
   .ch2_tx_ready_o(ch2_tx_ready),

   .mux_rx_drops_o(),
   .mux_tx_drops_o(),

   .dbg_rx_data_i(8'h00), .dbg_rx_valid_i(1'b0), .dbg_tx_ready_i(1'b1),       // the debug module is on the link (channel 4)
   .panel_keys_i(panel_keys_i),
   .panel_stat_i(`QA7_PANEL_STAT),
   .panel_keys_o(panel_keys_o),

   .tty_end(tty_end),
   .tty_stb(tty_stb),
   .tty_dat(tty_dat),

   .seg_hex0(seg_hex0),
   .seg_hex1(seg_hex1),
   .seg_hex2(seg_hex2),
   .seg_hex3(seg_hex3),
   .leds(leds),

`ifdef QA7_SDIO
   .mem_adr_o(mem_adr), .mem_dat_o(mem_dat_w), .mem_dat_i(mem_dat_r), .mem_cyc_o(mem_cyc),
   .mem_stb_o(mem_stb), .mem_we_o(mem_we), .mem_sel_o(mem_sel), .mem_ack_i(mem_ack),

   .x_adr_o(x_adr), .x_dat_o(x_dat_w), .x_dat_i(x_dat_r), .x_cyc_o(x_cyc), .x_stb_o(x_stb),
   .x_we_o(x_we), .x_sel_o(x_sel), .x_ack_i(x_ack)
`ifdef QA7_SDCOPY
   ,
   .x_irq_i(x_irq), .x_lvl_i(x_lvl), .xdbg_o(xdbg), .x_init_o(x_init),
   .dma_adr_i(cp_adr), .dma_dat_i(cp_dat), .dma_cyc_i(cp_cyc), .dma_stb_i(cp_stb), .dma_we_i(cp_we), .dma_sel_i(cp_sel), .dma_ack_o(cp_ack), .dma_gnt_o(cp_gnt)
`endif
`else
   .mem_adr_o(mem_adr), .mem_dat_o(mem_dat_w), .mem_dat_i(mem_dat_r), .mem_cyc_o(mem_cyc),
   .mem_stb_o(mem_stb), .mem_we_o(mem_we), .mem_sel_o(mem_sel), .mem_ack_i(mem_ack)
`endif
);

`ifdef QA7_SDIO
//______________________________________________________________________________
//
// The SD card: 16 registers of 4 bytes at 17777400 (the default of wb_soc XSLV)
//
// The second master of wb_sdio: with QA7_SDSRV the host drives the card through channel 2 of the link, without the CPU (wb_sdsrv, docs/sdsrv.md, tools/sdsrv.py);
// without it channel 2 is the echo of the link test and the port is tied off.
wire        sv_cyc, sv_stb, sv_we, sv_stall, sv_ack;
wire  [3:0] sv_adr, sv_sel;
wire [31:0] sv_dato, sv_dati;
`ifdef QA7_SDSRV
wb_sdsrv #(.CLK_HZ(SYSCLK)) sdsrv
(
   .clk_i(sys_clk_p), .rst_i(sys_rst),
   .rx_data_i(ch2_data), .rx_valid_i(ch2_valid), .rx_ready_o(ch2_ready),
   .tx_data_o(ch2_tx_data), .tx_valid_o(ch2_tx_valid), .tx_ready_i(ch2_tx_ready),
   .m_cyc_o(sv_cyc), .m_stb_o(sv_stb), .m_we_o(sv_we), .m_adr_o(sv_adr), .m_dat_o(sv_dato), .m_sel_o(sv_sel),
   .m_stall_i(sv_stall), .m_ack_i(sv_ack), .m_dat_i(sv_dati)
);
`else
assign sv_cyc = 1'b0, sv_stb = 1'b0, sv_we = 1'b0, sv_adr = 4'h0, sv_dato = 32'h0, sv_sel = 4'h0;
`endif
`ifdef QA7_SDASYNC
`define QA7_SDCLK sd_ctl_clk
`else
`define QA7_SDCLK sys_clk_p
`endif
`ifdef QA7_SDCOPY
// The SD.SYS configuration (as nano9k_top.v): 1-bit SD mode, BSWAP (FIFOAS / FIFOBS with the byte order of the PDP-11), the CSR with IE / INT / ERR at 17777474,
// the interrupt and the copy engine (COPY = 1, docs/wb-sdcopy.md).
`ifdef QA7_SDASYNC
wb_sdio #(.ADDR_W(22), .LGFIFO(10), .BSWAP(1), .CSR(1), .COPY(1), .ASYNC(1), .CLK_HZ(50000000), .SD_MAX_HZ(25000000)) sdcard   // the controller in its own 50 MHz clock
`else
wb_sdio #(.ADDR_W(22), .LGFIFO(10), .BSWAP(1), .CSR(1), .COPY(1), .CLK_HZ(SYSCLK), .SD_MAX_HZ(25000000)) sdcard
`endif
(
   .wb_clk_i(sys_clk_p), .wb_rst_i(sys_rst), .sdclk_i(`QA7_SDCLK),
   .wb_adr_i(x_adr), .wb_dat_i(x_dat_w), .wb_dat_o(x_dat_r),
   .wb_cyc_i(x_cyc), .wb_stb_i(x_stb), .wb_we_i(x_we), .wb_sel_i(x_sel), .wb_ack_o(x_ack),
   .sd_clk_o(qa7_sd_clk), .sd_cmd_io(qa7_sd_cmd), .sd_dat_io(qa7_sd_dat0), .irq_o(x_irq), .lvl_o(x_lvl), .init_i(x_init),
   .cp_adr_o(cp_adr), .cp_dat_o(cp_dat), .cp_cyc_o(cp_cyc), .cp_stb_o(cp_stb), .cp_we_o(cp_we), .cp_sel_o(cp_sel), .cp_ack_i(cp_ack), .cp_gnt_i(cp_gnt),
   .m_cyc_i(sv_cyc), .m_stb_i(sv_stb), .m_we_i(sv_we), .m_adr_i(sv_adr), .m_dat_i(sv_dato), .m_sel_i(sv_sel), .m_stall_o(sv_stall), .m_ack_o(sv_ack), .m_dat_o(sv_dati)
);
`elsif QA7_SDIO4
wb_sdio #(.ADDR_W(22), .LGFIFO(10), .NUMIO(4)) sdcard
(
   .wb_clk_i(sys_clk_p), .wb_rst_i(sys_rst), .sdclk_i(sys_clk_p),
   .wb_adr_i(x_adr), .wb_dat_i(x_dat_w), .wb_dat_o(x_dat_r),
   .wb_cyc_i(x_cyc), .wb_stb_i(x_stb), .wb_we_i(x_we), .wb_sel_i(x_sel), .wb_ack_o(x_ack),
   .sd_clk_o(qa7_sd_clk), .sd_cmd_io(qa7_sd_cmd), .sd_dat_io({qa7_sd_dat3, qa7_sd_dat2, qa7_sd_dat1, qa7_sd_dat0}), .irq_o(), .init_i(1'b0),
   .m_cyc_i(sv_cyc), .m_stb_i(sv_stb), .m_we_i(sv_we), .m_adr_i(sv_adr), .m_dat_i(sv_dato), .m_sel_i(sv_sel), .m_stall_o(sv_stall), .m_ack_o(sv_ack), .m_dat_o(sv_dati)
);
`else
wb_sdio #(.ADDR_W(22), .LGFIFO(10)) sdcard
(
   .wb_clk_i(sys_clk_p), .wb_rst_i(sys_rst), .sdclk_i(sys_clk_p),
   .wb_adr_i(x_adr), .wb_dat_i(x_dat_w), .wb_dat_o(x_dat_r),
   .wb_cyc_i(x_cyc), .wb_stb_i(x_stb), .wb_we_i(x_we), .wb_sel_i(x_sel), .wb_ack_o(x_ack),
   .sd_clk_o(qa7_sd_clk), .sd_cmd_io(qa7_sd_cmd), .sd_dat_io(qa7_sd_dat0), .irq_o(), .init_i(1'b0),
   .m_cyc_i(sv_cyc), .m_stb_i(sv_stb), .m_we_i(sv_we), .m_adr_i(sv_adr), .m_dat_i(sv_dato), .m_sel_i(sv_sel), .m_stall_o(sv_stall), .m_ack_o(sv_ack), .m_dat_o(sv_dati)
);
`endif
`endif

//______________________________________________________________________________
//
// 7-segment display registers (as in the original top)
//
assign qa7_hex = (hsel == 3'b000) ? ~seg_hex0
               : (hsel == 3'b001) ? ~seg_hex1
               : (hsel == 3'b010) ? ~seg_hex2 : 8'hFF;

assign qa7_hsel[0] = ~(hsel == 3'b000);
assign qa7_hsel[1] = ~(hsel == 3'b001);
assign qa7_hsel[2] = ~(hsel == 3'b010);

always @(posedge sys_clk_p)
begin
    if (~reset_btn_n)
        hsel <= 3'b000;
    else
        if (ena_ms)
           if (hsel == 3'b000)
               hsel <= 3'b101;
           else
               hsel <= hsel - 3'b001;
end

`ifdef QA7_SDIO
assign qa7_led = leds[5:1];
`else
assign qa7_led = leds[5:0];
`endif

// PMOD pins: the microsecond and millisecond strobes, for a scope
assign qa7_gpio1[0] = ena_us;
assign qa7_gpio1[1] = ena_ms;

endmodule
