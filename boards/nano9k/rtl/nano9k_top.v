// SPDX-License-Identifier: MIT
//______________________________________________________________________________
//
// Top module for the Sipeed Tang Nano 9K (Gowin GW1NR-9C) with the generic wb_soc of the cpu11-boards library.
// The console of the PDP-11 and the other channels go over the multiplexed serial link (wb_uart_mux) on the UART of
// the on-board BL702 (USB, the second port of the FT2232-compatible "JTAG Debugger" device, /dev/ttyUSB2 on samar):
//
//   USB UART  <-- link -->  wb_uart_mux
//                             ch0  PDP-11 console (wb_uart_vc)
//                             ch1  paper tape reader or discarded
//                             ch2  supervisor console, echo (bring-up test)
//                             ch3  virtual GPIO panel (wb_panel)
//                             ch4  debug module (NANO9K_DEBUG = 1)
//
// The board has two push buttons and six LEDs (all active low LEDs), so the panel has 2 keys and 6 LEDs:
//   key 0 = S1 reset (physical or virtual), key 1 = S2 (reported only); no timer/slow/halt keys (those inputs are 0)
//   LED0..LED5 show the first 6 status LEDs of the SoC (the panel reports these 6).
//
// Macros (the defs file of the target): NANO9K_SYS_CLOCK (Hz), NANO9K_LINK_BAUD, NANO9K_CPU_ID, NANO9K_PLL_*, and the
// optional NANO9K_START, NANO9K_DEBUG, NANO9K_MEM_AW, NANO9K_GPIO_ADDR / _AMASK / _SEL, NANO9K_CPU_REGS, NANO9K_ACK_UNMAPPED, NANO9K_TIMER (1: wb_timer), NANO9K_BTN_HIGH (1: a pressed button reads 1).
//
// NANO9K_PSRAM: the RAM of the PDP-11 is the embedded PSRAM (one die of 4 MB, W955D8MBYA) behind wb_psram (the controller written from the datasheet, a write-back
// cache of 2**NANO9K_CACHE_AW lines of 16 bytes, lib/wb_psram) and psram_io_gw (the DDR pins): wb_soc with MEM_EXT = 1, one clock for the SoC and the memory, the
// CPU is held (ext_ready) until the memory is initialised and the program image (NANO9K_IMG_WORDS words of test.mem) is in it. NANO9K_MEM_AW is the RAM window (words),
// NANO9K_MEM_GNT (default 1) withdraws the grant of the CPU while the memory has not answered (the bus timer of the CPU stands still). The PSRAM clock CK is the clock
// shifted by NANO9K_PLL_PSDA * 22.5 degrees. LED6..LED9 of the panel (LED0..LED5 are the LEDs of the board): 6 an access took more than 40 clocks, 7 the longest access
// was over 50 clocks, 8 over 63 clocks, 9 the memory is ready (and the ID0 register of the die is the expected one).
//______________________________________________________________________________
//
`ifndef NANO9K_MEM_GNT
`define NANO9K_MEM_GNT 1
`endif
`ifndef NANO9K_IMG_WORDS
`define NANO9K_IMG_WORDS 0
`endif
`ifndef NANO9K_CACHE_AW
`define NANO9K_CACHE_AW 7
`endif
`ifndef NANO9K_PS_RDOFF
`define NANO9K_PS_RDOFF 7                 // read capture of wb_psram / psram_io_gw (docs/psram.md): 7 / PAIR 1 up to 36 MHz, PAIR 0 at 40.5 MHz
`endif
`ifndef NANO9K_PS_PAIR
`define NANO9K_PS_PAIR 1
`endif
`ifndef NANO9K_SDIO_BASE
`define NANO9K_SDIO_BASE 22'o17777400  // the SD card: 16 registers of 4 bytes
`endif
`ifndef NANO9K_SDIO_PRIO
`define NANO9K_SDIO_PRIO 3'o5          // priority of the SD interrupt (vector 0200)
`endif
`ifndef NANO9K_SDIO_MASK
`define NANO9K_SDIO_MASK 22'o17777700
`endif
`ifndef NANO9K_BOOT_ROM
`define NANO9K_BOOT_ROM 0          // 1 - the boot ROM (wb_bootrom, the absolute loader) at 0173000, the CPU starts from it and loads an .lda tape from the paper tape reader (channel 1 of the link, cpu11_mux.py --lda FILE)
`endif
`ifndef NANO9K_READER_FIFO_AW
`define NANO9K_READER_FIFO_AW 5    // BOOT_ROM: the reader reads ahead with a FIFO of 32 bytes (docs/bootrom.md)
`endif
`ifndef NANO9K_DEBUG
`define NANO9K_DEBUG 0
`endif
`ifndef NANO9K_MEM_AW
`define NANO9K_MEM_AW 13           // RAM size, address width in words: 13 - 16 KB, 14 - 32 KB
`endif
`ifndef NANO9K_GPIO_ADDR
`define NANO9K_GPIO_ADDR 4194240   // display registers: 22'o17777700 (decimal)
`endif
`ifndef NANO9K_GPIO_AMASK
`define NANO9K_GPIO_AMASK 4194288  // 22'o17777760
`endif
`ifndef NANO9K_GPIO_SEL
`define NANO9K_GPIO_SEL 0
`endif
`ifndef NANO9K_CPU_REGS
`define NANO9K_CPU_REGS 0
`endif
`ifndef NANO9K_ACK_UNMAPPED
`define NANO9K_ACK_UNMAPPED 0
`endif
`ifndef NANO9K_START
`define NANO9K_START 0
`endif
`ifndef NANO9K_BTN_HIGH
`define NANO9K_BTN_HIGH 1
`endif
`ifndef NANO9K_CPU_ID
`define NANO9K_CPU_ID 2            // CPU ID reported by the panel: 1 vm1, 2 vm2, 3 vm3, 4 lsi, 5 t11, 6 f11, 7 am4
`endif

module nano9k
(
   input          clk27,            // 27 MHz oscillator
   input    [1:0] key,              // S1 (pin 3), S2 (pin 4)
   output   [5:0] led,              // LEDs, 0 = lit
   output         uart_txd,         // to the BL702 (host RX)
   input          uart_rxd          // from the BL702 (host TX)
`ifdef NANO9K_PSRAM
 ,
   output   [1:0] O_psram_ck,       // the embedded PSRAM (names of the Gowin tool, no constraints)
   output   [1:0] O_psram_ck_n,
   inout    [1:0] IO_psram_rwds,
   inout   [15:0] IO_psram_dq,
   output   [1:0] O_psram_reset_n,
   output   [1:0] O_psram_cs_n
`endif
`ifdef NANO9K_SPIFLASH
 ,
   output         sf_clk,           // the SPI flash (PUYA P25Q32U, 32 Mbit) on the MSPI pins 59 .. 62, read only (wb_spiflash, docs/spiflash.md)
   output         sf_cs_n,
   output         sf_mosi,
   input          sf_miso
`endif
`ifdef NANO9K_SDIO
 ,
   output         sd_clk,           // the microSD slot (1-bit SD mode: DAT1 and DAT2 are not wired, no card detect)
   inout          sd_cmd,
   inout          sd_dat0,
   input          sd_dat3
`endif
);

localparam SYSCLK = `NANO9K_SYS_CLOCK;

wire        sys_clk_p, sys_clk_n, sys_plock;
wire        ena_us, ena_ms;
wire        sys_rst, pwr_rst;
wire  [7:0] seg_hex0, seg_hex1, seg_hex2, seg_hex3;
wire  [7:0] leds;
wire        tty_end, tty_stb;
wire  [7:0] tty_dat;
wire        uart_rts;

wire  [7:0] ch2_data;
wire        ch2_valid, ch2_ready;
wire  [7:0] ch1_data;
wire        ch1_valid;

wire        mem_cyc, mem_stb, mem_we, mem_ack, mem_ready;
wire [21:0] mem_adr;
wire [15:0] mem_dat_w, mem_dat_r;
wire  [1:0] mem_sel;
wire  [3:0] xleds;

`ifdef NANO9K_PSRAM
wire        clk_ps;
nano9k_pll corepll
(
   .clkin(clk27),
   .clk_p(sys_clk_p),
   .clk_n(sys_clk_n),
   .clk_ps(clk_ps),
   .locked(sys_plock)
);

wire        psram_rst = ~sys_plock;           // not the reset of the CPU: a CPU reset must not wipe the RAM
wire [15:0] lat_max, id;
wire [31:0] cnt_slow, cnt_hit, cnt_miss, cnt_evict;
wire        phy_reset_n, cs_n, ck_en, dq_oe, rwds_a, rwds_b, rwds_oe;
wire  [7:0] dq_a, dq_b, cap_a, cap_b;

wb_psram #(.ADDR_W(22), .MEMF("test.mem"), .IMG_WORDS(`NANO9K_IMG_WORDS), .CACHE_AW(`NANO9K_CACHE_AW), .SLOW_THR(40), .ACK_HOLD(1), .RD_OFF(`NANO9K_PS_RDOFF),
           .CLK_MHZ((SYSCLK + 999999) / 1000000)) psram
(
   .wb_clk_i(sys_clk_p), .rst_i(psram_rst), .lock_i(sys_plock),
   .adr_i(mem_adr), .dat_i(mem_dat_w), .dat_o(mem_dat_r), .cyc_i(mem_cyc), .stb_i(mem_stb), .we_i(mem_we), .sel_i(mem_sel), .ack_o(mem_ack), .ready_o(mem_ready),
   .phy_reset_n(phy_reset_n), .cs_n(cs_n), .ck_en(ck_en), .dq_a(dq_a), .dq_b(dq_b), .dq_oe(dq_oe), .rwds_a(rwds_a), .rwds_b(rwds_b), .rwds_oe(rwds_oe),
   .cap_a(cap_a), .cap_b(cap_b), .id_o(id),
   .lat_max(lat_max), .cnt_slow(cnt_slow), .cnt_hit(cnt_hit), .cnt_miss(cnt_miss), .cnt_evict(cnt_evict)
);

psram_io_gw #(.PAIR(`NANO9K_PS_PAIR)) psram_io
(
   .clk(sys_clk_p), .clk_p(clk_ps), .phy_reset_n(phy_reset_n),
   .cs_n(cs_n), .ck_en(ck_en), .dq_a(dq_a), .dq_b(dq_b), .dq_oe(dq_oe), .rwds_a(rwds_a), .rwds_b(rwds_b), .rwds_oe(rwds_oe),
   .cap_a(cap_a), .cap_b(cap_b), .raw0(),
   .O_psram_ck(O_psram_ck), .O_psram_ck_n(O_psram_ck_n), .IO_psram_rwds(IO_psram_rwds), .IO_psram_dq(IO_psram_dq),
   .O_psram_reset_n(O_psram_reset_n), .O_psram_cs_n(O_psram_cs_n)
);
assign xleds = {mem_ready & (id == 16'h005F), lat_max > 63, lat_max > 50, cnt_slow != 32'd0};
`else
nano9k_pll corepll
(
   .clkin(clk27),
   .clk_p(sys_clk_p),
   .clk_n(sys_clk_n),
   .locked(sys_plock)
);
assign mem_dat_r = 16'h0000;
assign mem_ack   = 1'b0;
assign mem_ready = 1'b1;
assign xleds     = 4'b0000;
`endif

// the buttons are asynchronous: two flip-flops of the system clock, 1 = pressed
reg  [1:0] keys_a, keys_b;
wire [1:0] btn = `NANO9K_BTN_HIGH ? key : ~key;
always @(posedge sys_clk_p)
begin
   keys_a <= btn;                          // bit 1 = S2, bit 0 = S1
   keys_b <= keys_a;
end
wire [1:0] keys_eff;
wire       reset_btn_n = ~keys_eff[0];       // S1 (or the virtual key 0) resets

wb_soc #(
   .OSCCLK(SYSCLK),
   .SYSCLK(SYSCLK),
   .BAUD_RATE(115200),
   .MUX(1),
   .DEBUG(`NANO9K_DEBUG),
   .PANEL(1),
   .PANEL_KEYS(2),
   .PANEL_SOC_LEDS(6),
`ifdef NANO9K_PSRAM
   .PANEL_XLEDS(4),
`else
   .PANEL_XLEDS(0),
`endif
   .PANEL_CPU_ID(`NANO9K_CPU_ID),
   .PANEL_BOARD_ID(4),
   .READER(`NANO9K_BOOT_ROM),
   .READER_FIFO_AW(`NANO9K_READER_FIFO_AW),
   .BOOT_ROM(`NANO9K_BOOT_ROM),
   .MEM_AW(`NANO9K_MEM_AW),
`ifdef NANO9K_PSRAM
   .MEM_EXT(1),
   .MEM_GNT(`NANO9K_MEM_GNT),
   .MEM_TYPE(4),                            // the memory record of the panel: PSRAM; the die has 4 MB (2**12 KB), the window is MEM_AW
   .MEM_KB_LOG2(12),
   .MEM_10KHZ(SYSCLK / 10000),               // the clock of the latency counters: the clock of the SoC
   .MEM_CACHE_AW(`NANO9K_CACHE_AW),          // the cache record: lines, words per line, 2 byte words
   .MEM_CACHE_BL(8),
   .MEM_CACHE_WB2(1),
   .PANEL_STAT_TYPE(1),                     // the cache counters of wb_psram, the record of wb_ddr3 (type 1, 36 nibbles; latency in clocks)
   .PANEL_STAT_NIBBLES(36),
`endif
   .GPIO_ADDR(`NANO9K_GPIO_ADDR),
   .GPIO_AMASK(`NANO9K_GPIO_AMASK),
   .GPIO_SEL(`NANO9K_GPIO_SEL),
   .CPU_REGS(`NANO9K_CPU_REGS),
   .ACK_UNMAPPED(`NANO9K_ACK_UNMAPPED),
`ifdef NANO9K_TIMER
   .TIMER(1),                               // wb_timer at 17777500: clock and bus cycle counters
`endif
`ifdef NANO9K_SPIFLASH
   .XSLV(1),                                // wb_spiflash on the x_* port (instead of wb_sdio): its registers at 17777400, no interrupt
   .XSLV_BASE(`NANO9K_SDIO_BASE),
   .XSLV_MASK(`NANO9K_SDIO_MASK),
`endif
`ifdef NANO9K_SDIO
   .XSLV(1),                                // wb_sdio on the x_* port: 16 registers of 4 bytes at 17777400
   .XSLV_BASE(`NANO9K_SDIO_BASE),
   .XSLV_MASK(`NANO9K_SDIO_MASK),
   .XIRQ(1),                                // the interrupt of wb_sdio: vector 0200 (X_VEC default), BR5 (vm1, vm2, lsi, am4: one request line, the adapters take irq_i[7] | irq_i[5])
   .X_PRIO(`NANO9K_SDIO_PRIO),
`ifdef NANO9K_SDCOPY
   .DMA(1),                                 // the copy engine of wb_sdio: the second master and the arbiter (docs/wb-sdcopy.md)
`endif
`endif
   .LINK_BAUD(`NANO9K_LINK_BAUD)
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
   .ext_una(`NANO9K_START),
   .ext_boot(2'b11),
   .ext_bootrom(`NANO9K_BOOT_ROM),      // 1: the CPU starts from the boot ROM (NANO9K_BOOT_ROM), 0: from the image of the RAM
   .ext_halt(1'b0),
   .ena_timer(1'b0),
   .ena_slow(1'b0),

   .uart_rxd(uart_rxd),
   .uart_txd(uart_txd),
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
   .ch2_tx_data_i(ch2_data),
   .ch2_tx_valid_i(ch2_valid),
   .ch2_tx_ready_o(ch2_ready),

   .mux_rx_drops_o(),
   .mux_tx_drops_o(),

   .panel_xleds_i(xleds),
   .panel_keys_i(keys_b),
`ifdef NANO9K_PSRAM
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
   .leds(leds),

   .mem_adr_o(mem_adr),
   .mem_dat_o(mem_dat_w),
   .mem_dat_i(mem_dat_r),
   .mem_cyc_o(mem_cyc),
   .mem_stb_o(mem_stb),
   .mem_we_o(mem_we),
   .mem_sel_o(mem_sel),
   .mem_ack_i(mem_ack)
`ifdef NANO9K_SPIFLASH
   ,
   .x_adr_o(x_adr), .x_dat_o(x_dat_w), .x_dat_i(x_dat_r), .x_cyc_o(x_cyc), .x_stb_o(x_stb),
   .x_we_o(x_we), .x_sel_o(x_sel), .x_ack_i(x_ack), .x_irq_i(1'b0), .x_init_o()
`endif
`ifdef NANO9K_SDIO
   ,
   .x_adr_o(x_adr), .x_dat_o(x_dat_w), .x_dat_i(x_dat_r), .x_cyc_o(x_cyc), .x_stb_o(x_stb),
   .x_we_o(x_we), .x_sel_o(x_sel), .x_ack_i(x_ack), .x_irq_i(x_irq), .x_init_o(x_init)
`ifdef NANO9K_SDCOPY
   ,
   .dma_adr_i(cp_adr), .dma_dat_i(cp_dat), .dma_cyc_i(cp_cyc), .dma_stb_i(cp_stb), .dma_we_i(cp_we), .dma_sel_i(cp_sel), .dma_ack_o(cp_ack), .dma_gnt_o(cp_gnt)
`endif
`endif
);

`ifdef NANO9K_SPIFLASH
//______________________________________________________________________________
//
// The SPI flash of the board (PUYA P25Q32U, 32 Mbit) behind wb_spiflash: a read-only reader (the opcodes 9F, 05 and 03 only), the registers at 17777400 (x_* port, instead of the SD
// card). The pins are the MSPI pins of the FPGA (59 .. 62): the project needs `-use_mspi_as_gpio 1` (gw_fusesoc.sh sets it for this target). SCK = the clock / 8.
//
wire [21:0] x_adr;
wire [15:0] x_dat_w, x_dat_r;
wire        x_cyc, x_stb, x_we, x_ack;
wire  [1:0] x_sel;
wb_spiflash #(.ADDR_W(22), .CLKDIV(4)) sflash
(
   .wb_clk_i(sys_clk_p), .wb_rst_i(sys_rst),
   .wb_adr_i(x_adr), .wb_dat_i(x_dat_w), .wb_dat_o(x_dat_r),
   .wb_cyc_i(x_cyc), .wb_stb_i(x_stb), .wb_we_i(x_we), .wb_sel_i(x_sel), .wb_ack_o(x_ack),
   .sf_clk_o(sf_clk), .sf_cs_n_o(sf_cs_n), .sf_mosi_o(sf_mosi), .sf_miso_i(sf_miso)
);
`endif

`ifdef NANO9K_SDIO
//______________________________________________________________________________
//
// The microSD slot: wb_sdio (the ZipCPU SDIO controller behind a 16/32 bit bridge, docs/sdcard.md), 1-bit SD mode. The SD clock is the system clock / 4 at most,
// the PHY divider of the controller is relative to 100 MHz (at 22.5 MHz the divider values are 4.4 times slower). SD_DAT3 is only an input with a pull-up.
//
wire [21:0] x_adr;
wire [15:0] x_dat_w, x_dat_r;
wire        x_cyc, x_stb, x_we, x_ack;
wire  [1:0] x_sel;
wire        x_irq;   // one clock pulse (CSR bit INT and IE of wb_sdio: command done, block done, error, card not busy), latched by wb_soc (XIRQ)
wire        x_init;  // INIT of the CPU (RESET): clears IE and INT of the CSR

`ifdef NANO9K_SDCOPY
wire [21:0] cp_adr;
wire [15:0] cp_dat;
wire        cp_cyc, cp_stb, cp_we, cp_ack, cp_gnt;
wire  [1:0] cp_sel;
`endif
wb_sdio #(.ADDR_W(22), .LGFIFO(10), .BSWAP(1), .CSR(1),
`ifdef NANO9K_SDCOPY
   .COPY(1)
`else
   .COPY(0)
`endif
) sdcard
(
   .wb_clk_i(sys_clk_p), .wb_rst_i(sys_rst), .sdclk_i(sys_clk_p),
   .wb_adr_i(x_adr), .wb_dat_i(x_dat_w), .wb_dat_o(x_dat_r),
   .wb_cyc_i(x_cyc), .wb_stb_i(x_stb), .wb_we_i(x_we), .wb_sel_i(x_sel), .wb_ack_o(x_ack),
   .sd_clk_o(sd_clk), .sd_cmd_io(sd_cmd), .sd_dat_io(sd_dat0), .irq_o(x_irq), .init_i(x_init),
`ifdef NANO9K_SDCOPY
   .cp_adr_o(cp_adr), .cp_dat_o(cp_dat), .cp_cyc_o(cp_cyc), .cp_stb_o(cp_stb), .cp_we_o(cp_we), .cp_sel_o(cp_sel), .cp_ack_i(cp_ack), .cp_gnt_i(cp_gnt),
`else
   .cp_adr_o(), .cp_dat_o(), .cp_cyc_o(), .cp_stb_o(), .cp_we_o(), .cp_sel_o(), .cp_ack_i(1'b0), .cp_gnt_i(1'b0),
`endif
   .m_cyc_i(1'b0), .m_stb_i(1'b0), .m_we_i(1'b0), .m_adr_i(4'h0), .m_dat_i(32'h0), .m_sel_i(4'h0), .m_stall_o(), .m_ack_o(), .m_dat_o()
);
`endif

assign led = ~leds[5:0];

endmodule
