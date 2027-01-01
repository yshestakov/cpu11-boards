// SPDX-License-Identifier: MIT
//______________________________________________________________________________
//
// Top module for the Terasic DE0 board (Cyclone III EP3C16) with the generic wb_soc of the cpu11-boards library
//
// Port names and pins are those of xen/de0/rtl/de0_top.v of cpu11, with only the ports this top uses. The console
// of the PDP-11 and the other channels go over the multiplexed serial link (wb_uart_mux) on the RS-232 port of
// the board, so a host needs a USB-RS232 adapter (RS-232 levels, not a 3.3 V USB-UART):
//
//   RS-232 connector  <-- 460800 baud link -->  wb_uart_mux
//                                                 ch0  PDP-11 console (wb_uart_vc)
//                                                 ch1  paper tape reader (DE0_READER = 1) or discarded
//                                                 ch2  supervisor console, echo (bring-up test)
//                                                 ch3  virtual GPIO panel (DE0_PANEL = 1, wb_panel)
//
// The level shifter of the board (ADM3202) is specified up to 460 kbit/s, which is why the link is 460800 baud
// and not the 921600 of the QA7 board.
//
// The switches and buttons are the keys of the panel, so a remote user has them as well:
//   key 0..9    SW0..SW9 (slide switches, 1 = up)      key 10..12  BUTTON0..BUTTON2 (push buttons, 1 = pressed)
//   effective keys (the board OR the virtual presses of the host):
//     SW0 enable the system timer     SW1 slow clock     SW2 halt request     BUTTON0 reset
//   LED0..LED7 are the status LEDs of the SoC, LED8 and LED9 show BUTTON1 and BUTTON2.
//
// Macros (set by de0.core): DE0_PLL (module name of the PLL from de0_pll.v), DE0_SYS_CLOCK (Hz), DE0_LINK_BAUD,
// DE0_CPU_ID, DE0_START, DE0_MEM_AW, DE0_GPIO_ADDR / _AMASK / _SEL, DE0_CPU_REGS, DE0_ACK_UNMAPPED, DE0_READER, DE0_PANEL, DE0_DEBUG.
//
// DE0_SDRAM: the RAM of the PDP-11 is the SDRAM chip of the board (4M x 16, 8 MB) behind wb_sdram_sdc (the controller sdram_ctrl of github.com/yshestakov/sdram_controller and a
// write-back cache, docs/mem_ctrl.md): wb_soc with MEM_EXT = 1, the clocks come from de0_pll_sdram (the cache and the controller at 100 MHz, the SoC at 50 MHz, the chip clock
// DE0_SDRAM_PHASE ps behind the cache clock), the CPU is held (ext_ready) until the SDRAM is initialised and the program image (DE0_IMG_WORDS words of test.mem)
// is in it. DE0_MEM_AW is the RAM window (words), DE0_CACHE_AW and DE0_BL the cache (lines: 2**DE0_CACHE_AW, words per line = burst length: 2, 4 or 8), DE0_MEM_GNT (default 1) withdraws the
// grant of the CPU while the SDRAM has not answered (the bus timer of the CPU stands still).
//
// DE0_SDIO: the SD card socket (1-bit SD mode) on the x_* slave port of wb_soc: wb_sdio (the ZipCPU SDIO controller behind a 16/32 bit bridge, docs/sdcard.md), 16 registers
// of 4 bytes at 17777400 (DE0_SDIO_BASE, DE0_SDIO_MASK). SD_DAT3 and SD_WP_N are inputs (DAT1 and DAT2 are not wired), no interrupt, unless DE0_SDCOPY: the SD.SYS configuration of qa7_top.v (BSWAP, CSR, the interrupt XIRQ, the copy engine DMA).
//______________________________________________________________________________
//
`ifndef DE0_READER
`define DE0_READER 0
`endif
`ifndef DE0_DEBUG
`define DE0_DEBUG 0                 // 1 - the debug module of the PDP-11 (docs/wb-dbg.md) on channel 4 of the link (5 channels)
`endif
`ifndef DE0_MEM_AW
`define DE0_MEM_AW 13               // RAM size, address width in words: 13 - 16 KB, 14 - 32 KB
`endif
`ifndef DE0_GPIO_ADDR
`define DE0_GPIO_ADDR 4194240       // display registers: 22'o17777700 (decimal)
`endif
`ifndef DE0_GPIO_AMASK
`define DE0_GPIO_AMASK 4194288      // 22'o17777760
`endif
`ifndef DE0_GPIO_SEL
`define DE0_GPIO_SEL 0
`endif
`ifndef DE0_CPU_REGS
`define DE0_CPU_REGS 0
`endif
`ifndef DE0_ACK_UNMAPPED
`define DE0_ACK_UNMAPPED 0
`endif
`ifndef DE0_START
`define DE0_START 0                 // start word of the CPU (ext_una)
`endif
`ifndef DE0_BAUD_RATE
`define DE0_BAUD_RATE 115200       // the pace of the console (wb_uart_vc); it shares the link (DE0_LINK_BAUD), so keep it below the link
`endif
`ifndef DE0_SDIO_BASE
`define DE0_SDIO_BASE 22'o17777400   // the SD card: 16 registers of 4 bytes
`endif
`ifndef DE0_SDIO_MASK
`define DE0_SDIO_MASK 22'o17777700
`endif
`ifndef DE0_PANEL
`define DE0_PANEL 1
`endif
`ifndef DE0_MEM_GNT
`define DE0_MEM_GNT 1
`endif
`ifndef DE0_BOOT_ROM
`define DE0_BOOT_ROM 0              // 1 - the boot ROM (wb_bootrom, the absolute loader) at 0173000, the CPU starts from it; the program is loaded from the reader (docs/bootrom.md)
`endif
`ifndef DE0_MUX_FIFO_AW
`define DE0_MUX_FIFO_AW 6           // FIFO of every channel of the link, 2**n bytes each direction (9 = 512 bytes for the wb_sdsrv target: 63 words per frame, tools/sdsrv.py --words 63)
`endif
`ifndef DE0_READER_FIFO_AW
`define DE0_READER_FIFO_AW 0        // the reader (channel 1): 0 - one byte per round trip to the host, 5 - a read-ahead FIFO of 32 bytes (cpu11_mux.py --lda-blank)
`endif
`ifndef DE0_IMG_WORDS
`define DE0_IMG_WORDS 0
`endif
`ifndef DE0_CACHE_AW
`define DE0_CACHE_AW 9
`endif
`ifndef DE0_BL
`define DE0_BL 8
`endif
`ifndef DE0_CPU_ID
`define DE0_CPU_ID 0                // CPU ID reported by the panel: 1 vm1, 2 vm2, 3 vm3, 4 lsi, 5 t11, 6 f11, 7 am4
`endif

module de0
(
   input          de0_clock_50_2,   // clock input 50 MHz
                                    //
   input    [2:0] de0_button,       // push button[2:0], 0 = pressed
   input    [9:0] de0_sw,           // slide switch[9:0], 1 = up
   output   [7:0] de0_hex0,         // seven segment digit 0, 0 = lit
   output   [7:0] de0_hex1,         // seven segment digit 1
   output   [7:0] de0_hex2,         // seven segment digit 2
   output   [7:0] de0_hex3,         // seven segment digit 3
   output   [9:0] de0_led,          // LED green[9:0]
                                    //
   output         de0_uart_txd,     // UART transmitter (RS-232)
   input          de0_uart_rxd,     // UART receiver
   output         de0_uart_cts,     // UART clear to send
   input          de0_uart_rts      // UART request to send
`ifdef DE0_SDRAM
   ,                                // the SDRAM chip (4M x 16)
   output         de0_dram_clk,
   output         de0_dram_cke,
   output         de0_dram_cs_n,
   output         de0_dram_ras_n,
   output         de0_dram_cas_n,
   output         de0_dram_we_n,
   output         de0_dram_ldqm,
   output         de0_dram_udqm,
   output  [11:0] de0_dram_addr,
   output         de0_dram_ba_0,
   output         de0_dram_ba_1,
   inout   [15:0] de0_dram_dq
`endif
`ifdef DE0_SDIO
   ,                                // the SD card socket (1-bit SD mode)
   output         de0_sd_clk,
   inout          de0_sd_cmd,
   inout          de0_sd_dat0,
   input          de0_sd_dat3,
   input          de0_sd_wp_n
`endif
);

localparam SYSCLK = `DE0_SYS_CLOCK;

//______________________________________________________________________________
//
wire        sys_clk_p;           // system positive clock (all buses)
wire        sys_clk_n;           // system negative clock (180 phase shift)
wire        sys_plock;           //
wire        ena_us, ena_ms;      //
wire        sys_rst, pwr_rst;    //

wire  [7:0] seg_hex0;            // seven segment digit 0
wire  [7:0] seg_hex1;            // seven segment digit 1
wire  [7:0] seg_hex2;            // seven segment digit 2
wire  [7:0] seg_hex3;            // seven segment digit 3
wire  [7:0] leds;                // output LEDs
wire        tty_end, tty_stb;    // debug (unused on the board)
wire  [7:0] tty_dat;             //
wire        uart_rts;            //

// channel 2 (supervisor console): echo, a link test that needs no PDP-11; with DE0_SDSRV (and DE0_SDCOPY) the SD card for the host (wb_sdsrv, docs/sdsrv.md)
wire  [7:0] ch2_data;
wire        ch2_valid, ch2_ready;
wire  [7:0] ch2_tx_data;
wire        ch2_tx_valid, ch2_tx_ready;
`ifndef DE0_SDSRV
assign ch2_tx_data = ch2_data, ch2_tx_valid = ch2_valid, ch2_ready = ch2_tx_ready;   // the echo of the link test
`endif
// channel 1 (reader): bytes from the host are discarded, nothing is sent
wire  [7:0] ch1_data;
wire        ch1_valid;

//______________________________________________________________________________
//
// Clock: the PLL feeds both phases of the system clock
//
`ifdef DE0_SDRAM
wire        clk_wb, clk_dram;
wire        clk_sd;                 // the clock of the SD controller (DE0_SDASYNC), 50 MHz
`ifdef DE0_SDRAM_CC
// The cache in the clock of the SoC (wb_sdram_sdc_cc), any frequency F (de0_pll_soc.v, syn/de0_fast_<MHz>.v), the controller and the chip on their own PLL at 100 MHz,
// the SD controller in the 50 MHz clock of de0_pll_soc: three unrelated clock groups
localparam WBPS = 1;                // clocks of the SoC per clock of the cache
wire        plock_mem, plock_soc;
de0_pll_sdram corepll
(
   .inclk0(de0_clock_50_2),
   .c0(clk_wb),
   .c1(clk_dram),
   .c2(),
   .c3(),
   .locked(plock_mem)
);
de0_pll_soc socpll
(
   .inclk0(de0_clock_50_2),
   .c0(sys_clk_p),
   .c1(sys_clk_n),
   .c2(clk_sd),
   .locked(plock_soc)
);
assign sys_plock = plock_mem & plock_soc;
`elsif DE0_SDRAM_FAST
// One clock F for the SoC, the cache and the controller (de0_pll_sdram_f.v, syn/de0_fast_<MHz>.v), the SD controller in its own 50 MHz clock
localparam WBPS = 1;                // clocks of the controller (the cache) per clock of the SoC
de0_pll_sdram_f corepll
(
   .inclk0(de0_clock_50_2),
   .c0(clk_wb),
   .c1(clk_dram),
   .c2(sys_clk_p),
   .c3(sys_clk_n),
   .c4(clk_sd),
   .locked(sys_plock)
);
`else
localparam WBPS = 2;                // clocks of the controller (the cache) per clock of the SoC
assign clk_sd = sys_clk_p;
de0_pll_sdram corepll
(
   .inclk0(de0_clock_50_2),
   .c0(clk_wb),
   .c1(clk_dram),
   .c2(sys_clk_p),
   .c3(sys_clk_n),
   .locked(sys_plock)
);
`endif

wire        mem_cyc, mem_stb, mem_we, mem_ack, mem_ready, sdram_rst;
wire [21:0] mem_adr;
wire [15:0] mem_dat_w, mem_dat_r;
wire  [1:0] mem_sel;
wire [15:0] lat_max;
wire [31:0] cnt_slow, cnt_hit, cnt_miss, cnt_evict;
assign sdram_rst = ~sys_plock;      // not the reset of the CPU: a CPU reset must not wipe the RAM

`ifdef DE0_SDRAM_CC
// CLK_HZ is the clock of the controller (the refresh interval), not the clock of the SoC; SLOW_THR is 800 ns in clocks of the SoC
wb_sdram_sdc_cc #(.ADDR_W(22), .CLK_HZ(100000000), .MEMF("test.mem"), .IMG_WORDS(`DE0_IMG_WORDS), .CACHE_AW(`DE0_CACHE_AW), .BL(`DE0_BL), .SLOW_THR(((SYSCLK / 1000000) * 8) / 10)) sdram
(
   .wb_clk_i(sys_clk_p), .mem_clk_i(clk_wb), .dram_clk_i(clk_dram), .rst_i(sdram_rst),
`else
wb_sdram_sdc #(.ADDR_W(22), .CLK_HZ(SYSCLK * WBPS), .MEMF("test.mem"), .IMG_WORDS(`DE0_IMG_WORDS), .CACHE_AW(`DE0_CACHE_AW), .BL(`DE0_BL), .SLOW_THR(40 * WBPS), .ACK_HOLD(WBPS)) sdram
(
   .wb_clk_i(clk_wb), .dram_clk_i(clk_dram), .rst_i(sdram_rst),
`endif
   .adr_i(mem_adr), .dat_i(mem_dat_w), .dat_o(mem_dat_r), .cyc_i(mem_cyc), .stb_i(mem_stb), .we_i(mem_we), .sel_i(mem_sel), .ack_o(mem_ack),
   .ready_o(mem_ready),
   .dram_clk_o(de0_dram_clk), .dram_cke_o(de0_dram_cke), .dram_cs_n_o(de0_dram_cs_n), .dram_ras_n_o(de0_dram_ras_n), .dram_cas_n_o(de0_dram_cas_n),
   .dram_we_n_o(de0_dram_we_n), .dram_ldqm_o(de0_dram_ldqm), .dram_udqm_o(de0_dram_udqm), .dram_addr_o(de0_dram_addr),
   .dram_ba0_o(de0_dram_ba_0), .dram_ba1_o(de0_dram_ba_1), .dram_dq_io(de0_dram_dq),
   .lat_max(lat_max), .cnt_slow(cnt_slow), .cnt_hit(cnt_hit), .cnt_miss(cnt_miss), .cnt_evict(cnt_evict)
);
`else
`DE0_PLL corepll
(
   .inclk0(de0_clock_50_2),
   .c0(sys_clk_p),
   .c1(sys_clk_n),
   .locked(sys_plock)
);
`endif

//______________________________________________________________________________
//
// The keys: the switches and buttons are asynchronous, they go through two flip-flops of the system clock
// before the panel and the SoC use them. 1 = pressed / up. The effective keys (physical OR virtual) come back
// from the SoC.
//
reg  [12:0] keys_a, keys_b;
always @(posedge sys_clk_p)
begin
   keys_a <= {~de0_button, de0_sw};
   keys_b <= keys_a;
end

wire [12:0] keys_eff;
wire        reset_btn_n = ~keys_eff[10];                 // BUTTON0, physical or virtual

//______________________________________________________________________________
//
// The SoC. osc_clk is the system clock (the oscillator feeds the PLL only), so OSCCLK is SYSCLK.
// The link divisor is SYSCLK / DE0_LINK_BAUD rounded down, DE0_LINK_BAUD is chosen so that it is almost exact.
//
wb_soc #(
   .OSCCLK(SYSCLK),
   .SYSCLK(SYSCLK),
   .BAUD_RATE(`DE0_BAUD_RATE),
   .MUX(1),
   .DEBUG(`DE0_DEBUG),
   .PANEL(`DE0_PANEL),
   .PANEL_KEYS(13),
   .PANEL_XLEDS(2),
   .PANEL_CPU_ID(`DE0_CPU_ID),
   .PANEL_BOARD_ID(2),
   .READER(`DE0_READER),
   .READER_FIFO_AW(`DE0_READER_FIFO_AW),
   .MUX_FIFO_AW(`DE0_MUX_FIFO_AW),
   .BOOT_ROM(`DE0_BOOT_ROM),
   .MEM_AW(`DE0_MEM_AW),
`ifdef DE0_SDRAM
   .MEM_EXT(1),
   .MEM_GNT(`DE0_MEM_GNT),
   .MEM_TYPE(2),                         // the memory record of the panel: SDRAM, the 8 MB (2**13 KB) of the chip; the window is MEM_AW
   .MEM_KB_LOG2(13),
   .MEM_10KHZ((SYSCLK * WBPS) / 10000),  // the clock of the latency counters: the controller clock
   .MEM_CACHE_AW(`DE0_CACHE_AW),         // the cache record: lines, words per line (BL), 2 byte words
   .MEM_CACHE_BL(`DE0_BL),
   .MEM_CACHE_WB2(1),
   .PANEL_STAT_TYPE(1),                  // the cache counters of wb_sdram_sdc, the record of wb_ddr3 (type 1, 36 nibbles; latency in clocks of the controller)
   .PANEL_STAT_NIBBLES(36),
`endif
`ifdef DE0_TIMER
   .TIMER(1),
`endif
`ifdef DE0_SDIO
   .XSLV(1),
   .XSLV_BASE(`DE0_SDIO_BASE),
   .XSLV_MASK(`DE0_SDIO_MASK),
`ifdef DE0_SDCOPY
   .XIRQ(1),                        // SD.SYS is interrupt driven: vector 0200, BR5
   .DMA(1),                         // the copy engine of wb_sdio: the second master and the arbiter (docs/wb-sdcopy.md)
`endif
`endif
   .GPIO_ADDR(`DE0_GPIO_ADDR),
   .GPIO_AMASK(`DE0_GPIO_AMASK),
   .GPIO_SEL(`DE0_GPIO_SEL),
   .CPU_REGS(`DE0_CPU_REGS),
   .ACK_UNMAPPED(`DE0_ACK_UNMAPPED),
   .LINK_BAUD(`DE0_LINK_BAUD)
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
`ifdef DE0_SDRAM
   .ext_ready(mem_ready),
`else
   .ext_ready(1'b1),
`endif
   .sup_rst(1'b0),
   .sup_pwr(1'b0),
   .ext_una(`DE0_START),
   .ext_boot(2'b11),
   .ext_bootrom(`DE0_BOOT_ROM),         // 1: the CPU starts from the boot ROM (DE0_BOOT_ROM)
   .ext_halt(keys_eff[2]),                // SW2
   .ena_timer(keys_eff[0]),               // SW0
   .ena_slow(keys_eff[1]),                // SW1

   .uart_rxd(de0_uart_rxd),
   .uart_txd(de0_uart_txd),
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

   .panel_xleds_i({2'b00, keys_eff[12], keys_eff[11]}),   // LED8, LED9 show BUTTON1, BUTTON2
   .panel_keys_i(keys_b),
`ifdef DE0_SDRAM
   .panel_stat_i({112'd0, cnt_hit, cnt_miss, cnt_evict, cnt_slow, lat_max}),
`else
   .panel_stat_i(256'd0),
`endif
   .panel_keys_o(keys_eff),

   .tty_end(tty_end),
   .tty_stb(tty_stb),
   .tty_dat(tty_dat),

   .seg_hex0(seg_hex0),
   .seg_hex1(seg_hex1),
   .seg_hex2(seg_hex2),
   .seg_hex3(seg_hex3),
   .leds(leds)
`ifdef DE0_SDIO
   ,
   .x_adr_o(x_adr), .x_dat_o(x_dat_w), .x_dat_i(x_dat_r), .x_cyc_o(x_cyc), .x_stb_o(x_stb),
   .x_we_o(x_we), .x_sel_o(x_sel), .x_ack_i(x_ack)
`ifdef DE0_SDCOPY
   ,
   .x_irq_i(x_irq), .x_lvl_i(x_lvl), .x_init_o(x_init),
   .dma_adr_i(cp_adr), .dma_dat_i(cp_dat), .dma_cyc_i(cp_cyc), .dma_stb_i(cp_stb), .dma_we_i(cp_we), .dma_sel_i(cp_sel), .dma_ack_o(cp_ack), .dma_gnt_o(cp_gnt)
`endif
`endif
`ifdef DE0_SDRAM
   ,
   .mem_adr_o(mem_adr),
   .mem_dat_o(mem_dat_w),
   .mem_dat_i(mem_dat_r),
   .mem_cyc_o(mem_cyc),
   .mem_stb_o(mem_stb),
   .mem_we_o(mem_we),
   .mem_sel_o(mem_sel),
   .mem_ack_i(mem_ack)
`endif
);

`ifdef DE0_SDIO
//______________________________________________________________________________
//
// The SD card
//
wire [21:0] x_adr;
wire [15:0] x_dat_w, x_dat_r;
wire        x_cyc, x_stb, x_we, x_ack;
wire  [1:0] x_sel;
`ifndef DE0_SD_SHIFT
`define DE0_SD_SHIFT 0            // not 0: the sample shift (bits 20:16 of the PHY register) of wb_sdio SAMPLE_SHIFT; 24 (= 3 clocks) is needed for the writes at the SD clock of 25 MHz
`endif
`ifndef DE0_SD_MAX_HZ
`define DE0_SD_MAX_HZ 12500000   // the highest SD clock of wb_sdio (SD_MAX_HZ): 25 MHz reads but every write fails on the DE0 (64 GB SDXC, checked 2026-12-31)
`endif
`ifdef DE0_SDCOPY
wire        x_irq;                // the interrupt of wb_sdio (vector 0200, BR5), latched by wb_soc (XIRQ)
wire        x_lvl;                // the level of the request (debug output of wb_sdio, not used here)
wire        x_init;               // INIT of the CPU: clears IE and INT of the CSR of wb_sdio
wire [21:0] cp_adr;               // the copy engine of wb_sdio: the second master of wb_soc (DMA = 1)
wire [15:0] cp_dat;
wire        cp_cyc, cp_stb, cp_we, cp_ack, cp_gnt;
wire  [1:0] cp_sel;
// the second master of wb_sdio: with DE0_SDSRV the host drives the card through channel 2 of the link, without the CPU (wb_sdsrv)
wire        sv_cyc, sv_stb, sv_we, sv_stall, sv_ack;
wire  [3:0] sv_adr, sv_sel;
wire [31:0] sv_dato, sv_dati;
`ifdef DE0_SDSRV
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

// The SD.SYS configuration (as qa7_top.v and nano9k_top.v): 1-bit SD mode, BSWAP (FIFOAS / FIFOBS with the byte order of the PDP-11), the CSR with IE / INT / ERR at 17777474,
// the interrupt and the copy engine (COPY = 1, docs/wb-sdcopy.md). The controller runs in the clock of the SoC (50 MHz): the SD clock is DE0_SD_MAX_HZ at most, 12.5 MHz.
`ifdef DE0_SDASYNC
// the controller in its own 50 MHz clock (QA7_SDASYNC): wb_sdio_cdc crosses the accesses, CLK_HZ is the frequency of sdclk_i
wb_sdio #(.ADDR_W(22), .LGFIFO(10), .BSWAP(1), .CSR(1), .COPY(1), .ASYNC(1), .CLK_HZ(50000000), .SD_MAX_HZ(`DE0_SD_MAX_HZ), .SAMPLE_SHIFT(`DE0_SD_SHIFT)) sdcard
(
   .wb_clk_i(sys_clk_p), .wb_rst_i(sys_rst), .sdclk_i(clk_sd),
`else
wb_sdio #(.ADDR_W(22), .LGFIFO(10), .BSWAP(1), .CSR(1), .COPY(1), .CLK_HZ(SYSCLK), .SD_MAX_HZ(`DE0_SD_MAX_HZ), .SAMPLE_SHIFT(`DE0_SD_SHIFT)) sdcard
(
   .wb_clk_i(sys_clk_p), .wb_rst_i(sys_rst), .sdclk_i(sys_clk_p),
`endif
   .wb_adr_i(x_adr), .wb_dat_i(x_dat_w), .wb_dat_o(x_dat_r),
   .wb_cyc_i(x_cyc), .wb_stb_i(x_stb), .wb_we_i(x_we), .wb_sel_i(x_sel), .wb_ack_o(x_ack),
   .sd_clk_o(de0_sd_clk), .sd_cmd_io(de0_sd_cmd), .sd_dat_io(de0_sd_dat0), .irq_o(x_irq), .lvl_o(x_lvl), .init_i(x_init),
   .cp_adr_o(cp_adr), .cp_dat_o(cp_dat), .cp_cyc_o(cp_cyc), .cp_stb_o(cp_stb), .cp_we_o(cp_we), .cp_sel_o(cp_sel), .cp_ack_i(cp_ack), .cp_gnt_i(cp_gnt),
   .m_cyc_i(sv_cyc), .m_stb_i(sv_stb), .m_we_i(sv_we), .m_adr_i(sv_adr), .m_dat_i(sv_dato), .m_sel_i(sv_sel), .m_stall_o(sv_stall), .m_ack_o(sv_ack), .m_dat_o(sv_dati)
);
`else
wb_sdio #(.ADDR_W(22), .LGFIFO(10)) sdcard
(
   .wb_clk_i(sys_clk_p), .wb_rst_i(sys_rst), .sdclk_i(sys_clk_p),
   .wb_adr_i(x_adr), .wb_dat_i(x_dat_w), .wb_dat_o(x_dat_r),
   .wb_cyc_i(x_cyc), .wb_stb_i(x_stb), .wb_we_i(x_we), .wb_sel_i(x_sel), .wb_ack_o(x_ack),
   .sd_clk_o(de0_sd_clk), .sd_cmd_io(de0_sd_cmd), .sd_dat_io(de0_sd_dat0), .irq_o(), .init_i(1'b0),
   .m_cyc_i(1'b0), .m_stb_i(1'b0), .m_we_i(1'b0), .m_adr_i(4'h0), .m_dat_i(32'h0), .m_sel_i(4'h0), .m_stall_o(), .m_ack_o(), .m_dat_o()
);
`endif   // DE0_SDCOPY
`endif

//______________________________________________________________________________
//
assign de0_uart_cts = uart_rts;

assign de0_hex0     = ~seg_hex0;
assign de0_hex1     = ~seg_hex1;
assign de0_hex2     = ~seg_hex2;
assign de0_hex3     = ~seg_hex3;

assign de0_led[7:0] = leds;
assign de0_led[8]   = keys_eff[11];
assign de0_led[9]   = keys_eff[12];

endmodule
