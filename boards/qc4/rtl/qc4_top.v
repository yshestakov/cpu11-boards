// SPDX-License-Identifier: MIT
//______________________________________________________________________________
//
// Top module for the QMTECH Cyclone IV Starter Kit (EP4CE15F23C8) with the generic wb_soc of the cpu11-boards library.
//
// The console and other channels go over the multiplexed serial link (wb_uart_mux) on the CP2102 USB-UART (3.3-V LVTTL):
//
//   CP2102 USB-UART  <-- 925926 baud link (~921600 nominal) -->  wb_uart_mux
//                                                                  ch0  PDP-11 console (wb_uart_vc)
//                                                                  ch1  paper tape reader (QC4_READER = 1) or discarded
//                                                                  ch2  supervisor console, echo (bring-up test)
//                                                                  ch3  virtual GPIO panel (QC4_PANEL = 1, wb_panel)
//
// Board I/O:
//   qc4_rstn  (A8) — dedicated reset button, active low; key[0] → ext_reset
//   qc4_key   (J4) — user push button, active low; key[1] (available as virtual key via the panel)
//   qc4_led   (E3) — one LED; shows leds[0] of the SoC
//
// PMOD J10 microSD slot (user-installed, SPI labels):
//   CLK = E1 → sd_clk_o, DI = H1 → sd_cmd_io, DO = F1 → sd_dat_io, CS = J1 → qc4_sd_cs_n (driven 1)
//
// SDRAM chip: 13-bit row address; the controller (wb_sdram_sdc) uses only [11:0]; bit [12] is driven 0,
// limiting access to the lower 4096 rows of the chip (~16 MB), which is more than enough for ADDR_W=22 (4 MB).
//
// Macros set by qc4.core: QC4_PLL (PLL module name from qc4_alib.v), QC4_SYS_CLOCK (Hz), QC4_LINK_BAUD,
// QC4_CPU_ID, QC4_START, QC4_MEM_AW, QC4_GPIO_ADDR / _AMASK / _SEL, QC4_CPU_REGS, QC4_ACK_UNMAPPED,
// QC4_READER, QC4_PANEL, QC4_DEBUG, QC4_SDRAM, QC4_SDIO, QC4_SDCOPY, QC4_SDSRV, QC4_BOOT_ROM,
// QC4_MUX_FIFO_AW, QC4_READER_FIFO_AW, QC4_IMG_WORDS, QC4_CACHE_AW, QC4_BL, QC4_MEM_GNT.
//______________________________________________________________________________
//
`ifndef QC4_READER
`define QC4_READER 0
`endif
`ifndef QC4_DEBUG
`define QC4_DEBUG 0
`endif
`ifndef QC4_MEM_AW
`define QC4_MEM_AW 13
`endif
`ifndef QC4_GPIO_ADDR
`define QC4_GPIO_ADDR 4194240
`endif
`ifndef QC4_GPIO_AMASK
`define QC4_GPIO_AMASK 4194288
`endif
`ifndef QC4_GPIO_SEL
`define QC4_GPIO_SEL 0
`endif
`ifndef QC4_CPU_REGS
`define QC4_CPU_REGS 0
`endif
`ifndef QC4_ACK_UNMAPPED
`define QC4_ACK_UNMAPPED 0
`endif
`ifndef QC4_START
`define QC4_START 0
`endif
`ifndef QC4_BAUD_RATE
`define QC4_BAUD_RATE 115200
`endif
`ifndef QC4_SDIO_BASE
`define QC4_SDIO_BASE 22'o17777400
`endif
`ifndef QC4_SDIO_MASK
`define QC4_SDIO_MASK 22'o17777700
`endif
`ifdef QC4_SDIO
`define QC4_SD_BUS 1
`endif
`ifdef QC4_SDSPI
`define QC4_SD_BUS 1
`endif
`ifndef QC4_PANEL
`define QC4_PANEL 1
`endif
`ifndef QC4_MEM_GNT
`define QC4_MEM_GNT 1
`endif
`ifndef QC4_BOOT_ROM
`define QC4_BOOT_ROM 0
`endif
`ifndef QC4_MUX_FIFO_AW
`define QC4_MUX_FIFO_AW 6
`endif
`ifndef QC4_READER_FIFO_AW
`define QC4_READER_FIFO_AW 0
`endif
`ifndef QC4_IMG_WORDS
`define QC4_IMG_WORDS 0
`endif
`ifndef QC4_CACHE_AW
`define QC4_CACHE_AW 9
`endif
`ifndef QC4_BL
`define QC4_BL 8
`endif
`ifndef QC4_CPU_ID
`define QC4_CPU_ID 0
`endif
`ifndef QC4_SD_SHIFT
`define QC4_SD_SHIFT 0
`endif
`ifndef QC4_SD_MAX_HZ
`define QC4_SD_MAX_HZ 12500000
`endif

module qc4
(
   input          qc4_clock_50,      // 50 MHz oscillator
                                     //
   input          qc4_rstn,          // reset button (A8), active low
   input          qc4_key,           // user push button (J4), active low
   output         qc4_led,           // LED (E3), 1 = lit
                                     //
   output         qc4_uart_txd,      // CP2102 UART transmitter
   input          qc4_uart_rxd       // CP2102 UART receiver
`ifdef QC4_SDRAM
   ,
   output         qc4_dram_clk,
   output         qc4_dram_cke,
   output         qc4_dram_cs_n,
   output         qc4_dram_ras_n,
   output         qc4_dram_cas_n,
   output         qc4_dram_we_n,
   output         qc4_dram_ldqm,
   output         qc4_dram_udqm,
   output  [12:0] qc4_dram_addr,     // 13-bit row address; bit[12] driven 0 (lower 4096 rows only)
   output   [1:0] qc4_dram_ba,
   inout   [15:0] qc4_dram_dq
`endif
`ifdef QC4_SDIO
   ,
   output         qc4_sd_clk,        // PMOD J10: CLK (E1)
   inout          qc4_sd_cmd,        // PMOD J10: DI = CMD (H1)
   inout          qc4_sd_dat0,       // PMOD J10: DO = DAT0 (F1)
   output         qc4_sd_cs_n        // PMOD J10: CS = DAT3 (J1), driven 1 to keep SD native mode
`elsif QC4_SDSPI
   ,
   output         qc4_sd_clk,        // PMOD J10: CLK  (E1)
   output         qc4_sd_cmd,        // PMOD J10: MOSI (H1) — SPI mode: output only
   input          qc4_sd_dat0,       // PMOD J10: MISO (F1) — SPI mode: input only
   output         qc4_sd_cs_n        // PMOD J10: CS   (J1)
`endif
);

localparam SYSCLK = `QC4_SYS_CLOCK;

//______________________________________________________________________________
//
wire        sys_clk_p;
wire        sys_clk_n;
wire        sys_plock;
wire        ena_us, ena_ms;
wire        sys_rst, pwr_rst;

wire  [7:0] leds;
wire        tty_end, tty_stb;
wire  [7:0] tty_dat;
wire        uart_rts;

wire  [7:0] ch2_data;
wire        ch2_valid, ch2_ready;
wire  [7:0] ch2_tx_data;
wire        ch2_tx_valid, ch2_tx_ready;
`ifndef QC4_SDSRV
assign ch2_tx_data = ch2_data, ch2_tx_valid = ch2_valid, ch2_ready = ch2_tx_ready;
`endif
wire  [7:0] ch1_data;
wire        ch1_valid;

//______________________________________________________________________________
//
// Clock: the PLL generates the system clock and its 180-degree phase-shifted copy
//
`ifdef QC4_SDRAM
wire        clk_wb, clk_dram;
assign sys_plock = plock_sdram;
wire        plock_sdram;
qc4_pll_sdram corepll
(
   .inclk0(qc4_clock_50),
   .c0(clk_wb),
   .c1(clk_dram),
   .c2(sys_clk_p),
   .c3(sys_clk_n),
   .locked(plock_sdram)
);
localparam WBPS = 2;                 // controller clocks per SoC clock

wire        mem_cyc, mem_stb, mem_we, mem_ack, mem_ready, sdram_rst;
wire [21:0] mem_adr;
wire [15:0] mem_dat_w, mem_dat_r;
wire  [1:0] mem_sel;
wire [15:0] lat_max;
wire [31:0] cnt_slow, cnt_hit, cnt_miss, cnt_evict;
wire [11:0] dram_addr_12;
assign sdram_rst = ~sys_plock;

wb_sdram_sdc #(.ADDR_W(22), .CLK_HZ(SYSCLK * WBPS), .MEMF("test.mem"), .IMG_WORDS(`QC4_IMG_WORDS),
               .CACHE_AW(`QC4_CACHE_AW), .BL(`QC4_BL), .SLOW_THR(40 * WBPS), .ACK_HOLD(WBPS)) sdram
(
   .wb_clk_i(clk_wb), .dram_clk_i(clk_dram), .rst_i(sdram_rst),
   .adr_i(mem_adr), .dat_i(mem_dat_w), .dat_o(mem_dat_r), .cyc_i(mem_cyc), .stb_i(mem_stb),
   .we_i(mem_we), .sel_i(mem_sel), .ack_o(mem_ack),
   .ready_o(mem_ready),
   .dram_clk_o(qc4_dram_clk), .dram_cke_o(qc4_dram_cke), .dram_cs_n_o(qc4_dram_cs_n),
   .dram_ras_n_o(qc4_dram_ras_n), .dram_cas_n_o(qc4_dram_cas_n), .dram_we_n_o(qc4_dram_we_n),
   .dram_ldqm_o(qc4_dram_ldqm), .dram_udqm_o(qc4_dram_udqm),
   .dram_addr_o(dram_addr_12),
   .dram_ba0_o(qc4_dram_ba[0]), .dram_ba1_o(qc4_dram_ba[1]),
   .dram_dq_io(qc4_dram_dq),
   .lat_max(lat_max), .cnt_slow(cnt_slow), .cnt_hit(cnt_hit), .cnt_miss(cnt_miss), .cnt_evict(cnt_evict)
);
assign qc4_dram_addr = {1'b0, dram_addr_12};  // chip has 13-bit row, controller outputs 12; bit[12]=0
`else
`QC4_PLL corepll
(
   .inclk0(qc4_clock_50),
   .c0(sys_clk_p),
   .c1(sys_clk_n),
   .locked(sys_plock)
);
`endif

//______________________________________________________________________________
//
// Keys: the two buttons are asynchronous; run them through two flip-flops before the panel and SoC use them.
// 1 = pressed (active low inputs inverted here).
//   key[0] = RSTN (A8) — the primary reset button → ext_reset
//   key[1] = KEY  (J4) — the user button (available as a virtual panel key)
//
reg  [1:0] keys_a, keys_b;
always @(posedge sys_clk_p)
begin
   keys_a <= {~qc4_key, ~qc4_rstn};
   keys_b <= keys_a;
end

wire [1:0] keys_eff;
wire       reset_btn_n = ~keys_eff[0];   // RSTN, physical or virtual

//______________________________________________________________________________
//
// The SoC. LINK_BAUD 925926 = 50 MHz / 54; the CP2102 is configured for 921600 (0.47% error, within UART tolerance).
//
wb_soc #(
   .OSCCLK(SYSCLK),
   .SYSCLK(SYSCLK),
   .BAUD_RATE(`QC4_BAUD_RATE),
   .MUX(1),
   .DEBUG(`QC4_DEBUG),
   .PANEL(`QC4_PANEL),
   .PANEL_KEYS(2),
   .PANEL_XLEDS(0),
   .PANEL_CPU_ID(`QC4_CPU_ID),
   .PANEL_BOARD_ID(5),
   .READER(`QC4_READER),
   .READER_FIFO_AW(`QC4_READER_FIFO_AW),
   .MUX_FIFO_AW(`QC4_MUX_FIFO_AW),
   .BOOT_ROM(`QC4_BOOT_ROM),
   .MEM_AW(`QC4_MEM_AW),
`ifdef QC4_SDRAM
   .MEM_EXT(1),
   .MEM_GNT(`QC4_MEM_GNT),
   .MEM_TYPE(2),
   .MEM_KB_LOG2(13),
   .MEM_10KHZ((SYSCLK * WBPS) / 10000),
   .MEM_CACHE_AW(`QC4_CACHE_AW),
   .MEM_CACHE_BL(`QC4_BL),
   .MEM_CACHE_WB2(1),
   .PANEL_STAT_TYPE(1),
   .PANEL_STAT_NIBBLES(36),
`endif
`ifdef QC4_TIMER
   .TIMER(1),
`endif
`ifdef QC4_SDIO
   .XSLV(1),
   .XSLV_BASE(`QC4_SDIO_BASE),
   .XSLV_MASK(`QC4_SDIO_MASK),
   .XIRQ(1),
`ifdef QC4_SDCOPY
   .DMA(1),
`endif
`elsif QC4_SDSPI
   .XSLV(1),
   .XSLV_BASE(`QC4_SDIO_BASE),
   .XSLV_MASK(`QC4_SDIO_MASK),
   .XIRQ(1),
`endif
   .GPIO_ADDR(`QC4_GPIO_ADDR),
   .GPIO_AMASK(`QC4_GPIO_AMASK),
   .GPIO_SEL(`QC4_GPIO_SEL),
   .CPU_REGS(`QC4_CPU_REGS),
   .ACK_UNMAPPED(`QC4_ACK_UNMAPPED),
   .LINK_BAUD(`QC4_LINK_BAUD)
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
`ifdef QC4_SDRAM
   .ext_ready(mem_ready),
`else
   .ext_ready(1'b1),
`endif
   .sup_rst(1'b0),
   .sup_pwr(1'b0),
   .ext_una(`QC4_START),
   .ext_boot(2'b11),
   .ext_bootrom(`QC4_BOOT_ROM),
   .ext_halt(1'b0),
   .ena_timer(1'b0),
   .ena_slow(1'b0),

   .uart_rxd(qc4_uart_rxd),
   .uart_txd(qc4_uart_txd),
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

   .panel_xleds_i(2'b00),
   .panel_keys_i(keys_b),
`ifdef QC4_SDRAM
   .panel_stat_i({112'd0, cnt_hit, cnt_miss, cnt_evict, cnt_slow, lat_max}),
`else
   .panel_stat_i(256'd0),
`endif
   .panel_keys_o(keys_eff),

   .tty_end(tty_end),
   .tty_stb(tty_stb),
   .tty_dat(tty_dat),

   .seg_hex0(),
   .seg_hex1(),
   .seg_hex2(),
   .seg_hex3(),
   .leds(leds)
`ifdef QC4_SDIO
   ,
   .x_adr_o(x_adr), .x_dat_o(x_dat_w), .x_dat_i(x_dat_r), .x_cyc_o(x_cyc), .x_stb_o(x_stb),
   .x_we_o(x_we), .x_sel_o(x_sel), .x_ack_i(x_ack),
   .x_irq_i(x_irq), .x_init_o(x_init)
`ifdef QC4_SDCOPY
   ,
   .x_lvl_i(x_lvl),
   .dma_adr_i(cp_adr), .dma_dat_i(cp_dat), .dma_cyc_i(cp_cyc), .dma_stb_i(cp_stb),
   .dma_we_i(cp_we), .dma_sel_i(cp_sel), .dma_ack_o(cp_ack), .dma_gnt_o(cp_gnt)
`endif
`elsif QC4_SDSPI
   ,
   .x_adr_o(x_adr), .x_dat_o(x_dat_w), .x_dat_i(x_dat_r), .x_cyc_o(x_cyc), .x_stb_o(x_stb),
   .x_we_o(x_we), .x_sel_o(x_sel), .x_ack_i(x_ack),
   .x_irq_i(x_irq), .x_init_o(x_init)
`endif
`ifdef QC4_SDRAM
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

`ifdef QC4_SDIO
//______________________________________________________________________________
//
// The SD card on PMOD J10
//
wire [21:0] x_adr;
wire [15:0] x_dat_w, x_dat_r;
wire        x_cyc, x_stb, x_we, x_ack;
wire  [1:0] x_sel;
wire        x_irq;
wire        x_init;
`ifdef QC4_SDCOPY
wire        x_lvl;
wire [21:0] cp_adr;
wire [15:0] cp_dat;
wire        cp_cyc, cp_stb, cp_we, cp_ack, cp_gnt;
wire  [1:0] cp_sel;
wire        sv_cyc, sv_stb, sv_we, sv_stall, sv_ack;
wire  [3:0] sv_adr, sv_sel;
wire [31:0] sv_dato, sv_dati;
`ifdef QC4_SDSRV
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

wb_sdio #(.ADDR_W(22), .LGFIFO(10), .BSWAP(1), .CSR(1), .COPY(1), .CLK_HZ(SYSCLK),
          .SD_MAX_HZ(`QC4_SD_MAX_HZ), .SAMPLE_SHIFT(`QC4_SD_SHIFT)) sdcard
(
   .wb_clk_i(sys_clk_p), .wb_rst_i(sys_rst), .sdclk_i(sys_clk_p),
   .wb_adr_i(x_adr), .wb_dat_i(x_dat_w), .wb_dat_o(x_dat_r),
   .wb_cyc_i(x_cyc), .wb_stb_i(x_stb), .wb_we_i(x_we), .wb_sel_i(x_sel), .wb_ack_o(x_ack),
   .sd_clk_o(qc4_sd_clk), .sd_cmd_io(qc4_sd_cmd), .sd_dat_io(qc4_sd_dat0),
   .irq_o(x_irq), .lvl_o(x_lvl), .init_i(x_init),
   .cp_adr_o(cp_adr), .cp_dat_o(cp_dat), .cp_cyc_o(cp_cyc), .cp_stb_o(cp_stb),
   .cp_we_o(cp_we), .cp_sel_o(cp_sel), .cp_ack_i(cp_ack), .cp_gnt_i(cp_gnt),
   .m_cyc_i(sv_cyc), .m_stb_i(sv_stb), .m_we_i(sv_we), .m_adr_i(sv_adr),
   .m_dat_i(sv_dato), .m_sel_i(sv_sel), .m_stall_o(sv_stall), .m_ack_o(sv_ack), .m_dat_o(sv_dati)
);
`else
wb_sdio #(.ADDR_W(22), .LGFIFO(10), .BSWAP(1), .CSR(1), .CLK_HZ(SYSCLK),
          .SD_MAX_HZ(`QC4_SD_MAX_HZ), .SAMPLE_SHIFT(`QC4_SD_SHIFT)) sdcard
(
   .wb_clk_i(sys_clk_p), .wb_rst_i(sys_rst), .sdclk_i(sys_clk_p),
   .wb_adr_i(x_adr), .wb_dat_i(x_dat_w), .wb_dat_o(x_dat_r),
   .wb_cyc_i(x_cyc), .wb_stb_i(x_stb), .wb_we_i(x_we), .wb_sel_i(x_sel), .wb_ack_o(x_ack),
   .sd_clk_o(qc4_sd_clk), .sd_cmd_io(qc4_sd_cmd), .sd_dat_io(qc4_sd_dat0),
   .irq_o(x_irq), .lvl_o(), .init_i(x_init),
   .cp_adr_o(), .cp_dat_o(), .cp_cyc_o(), .cp_stb_o(), .cp_we_o(), .cp_sel_o(),
   .cp_ack_i(1'b0), .cp_gnt_i(1'b0),
   .m_cyc_i(1'b0), .m_stb_i(1'b0), .m_we_i(1'b0), .m_adr_i(4'h0), .m_dat_i(32'h0), .m_sel_i(4'h0),
   .m_stall_o(), .m_ack_o(), .m_dat_o()
);
`endif   // QC4_SDCOPY
assign qc4_sd_cs_n = 1'b1;   // DAT3/CS: keep high, SD native mode (the PMOD module has a pull-up too)
`endif   // QC4_SDIO

`ifdef QC4_SDSPI
//______________________________________________________________________________
//
// SPI-mode SD card on PMOD J10 — 16→32-bit bridge for ZipCPU sdspi.
// Register map at base 17777400 (QC4_SDIO_BASE):
//   +000/+002  CTRL (32-bit)   +004/+006  DATA (32-bit)
//   +010/+012  FIFO_A (32-bit) +014/+016  FIFO_B (32-bit)
// The CPU writes low half first (latched); writing high half triggers the 32-bit write.
// Reading low half triggers a 32-bit read and returns [15:0]; reading high half returns the
// cached [31:16] without a new sdspi transaction.
// Guard BR_IDLE with !x_ack: the PDP-11 bus master holds stb one extra cycle after sampling
// ack, and without the guard that extra cycle fires a second sdspi transaction.
//
wire [21:0] x_adr;
wire [15:0] x_dat_w;
wire  [1:0] x_sel;
wire        x_cyc, x_stb, x_we;
reg  [15:0] x_dat_r;
reg         x_ack;
wire        x_irq;
wire        x_init;   // SoC init strobe — ignored; sdspi auto-inits (STARTUP_CLOCKS=75)

// 32-bit Wishbone to sdspi
reg         sp_cyc, sp_stb, sp_we;
reg  [1:0]  sp_addr;
reg  [31:0] sp_wdat;
wire [31:0] sp_rdat;
wire        sp_ack;

// Bridge state machine
reg [15:0]  br_lo;
reg  [1:0]  br_reg;
reg [15:0]  br_hi;
reg  [1:0]  br_state;
localparam BR_IDLE   = 2'd0;
localparam BR_WR_LO  = 2'd1;  // low half written, waiting for high half
localparam BR_WAIT   = 2'd2;  // 32-bit transaction in progress

always @(posedge sys_clk_p) begin
    if (sys_rst) begin
        br_state <= BR_IDLE;
        x_ack    <= 1'b0;
        sp_stb   <= 1'b0;
        sp_cyc   <= 1'b0;
        sp_we    <= 1'b0;
        sp_addr  <= 2'd0;
        sp_wdat  <= 32'd0;
        br_lo    <= 16'd0;
        br_reg   <= 2'd0;
        br_hi    <= 16'd0;
        x_dat_r  <= 16'd0;
    end else begin
        x_ack  <= 1'b0;
        sp_stb <= 1'b0;
        case (br_state)
        BR_IDLE: begin
            if (x_cyc && x_stb && !x_ack) begin
                if (x_we) begin
                    if (!x_adr[2]) begin
                        // Write low half: latch and ack
                        br_lo    <= x_dat_w;
                        br_reg   <= x_adr[4:3];
                        x_ack    <= 1'b1;
                        br_state <= BR_WR_LO;
                    end else begin
                        // Write high half: issue 32-bit write
                        sp_cyc   <= 1'b1;
                        sp_stb   <= 1'b1;
                        sp_we    <= 1'b1;
                        sp_addr  <= br_reg;
                        sp_wdat  <= {x_dat_w, br_lo};
                        br_state <= BR_WAIT;
                    end
                end else begin
                    if (!x_adr[2]) begin
                        // Read low half: issue 32-bit read
                        sp_cyc   <= 1'b1;
                        sp_stb   <= 1'b1;
                        sp_we    <= 1'b0;
                        sp_addr  <= x_adr[4:3];
                        sp_wdat  <= 32'd0;
                        br_state <= BR_WAIT;
                    end else begin
                        // Read high half: return cached value
                        x_dat_r  <= br_hi;
                        x_ack    <= 1'b1;
                    end
                end
            end
        end
        BR_WR_LO: begin
            if (x_cyc && x_stb && x_we && x_adr[2]) begin
                sp_cyc   <= 1'b1;
                sp_stb   <= 1'b1;
                sp_we    <= 1'b1;
                sp_addr  <= br_reg;
                sp_wdat  <= {x_dat_w, br_lo};
                br_state <= BR_WAIT;
            end
        end
        BR_WAIT: begin
            if (sp_ack) begin
                x_ack <= 1'b1;
                if (!sp_we) begin
                    x_dat_r <= sp_rdat[15:0];
                    br_hi   <= sp_rdat[31:16];
                end
                sp_cyc   <= 1'b0;
                br_state <= BR_IDLE;
            end
        end
        endcase
    end
end

sdspi #(.LGFIFOLN(7), .STARTUP_CLOCKS(75), .INITIAL_CLKDIV(8'd124)) sdcard
(
    .i_clk(sys_clk_p), .i_sd_reset(sys_rst),
    .i_wb_cyc(sp_cyc), .i_wb_stb(sp_stb), .i_wb_we(sp_we),
    .i_wb_addr(sp_addr), .i_wb_data(sp_wdat), .i_wb_sel(4'hf),
    .o_wb_stall(), .o_wb_ack(sp_ack), .o_wb_data(sp_rdat),
    .o_cs_n(qc4_sd_cs_n), .o_sck(qc4_sd_clk),
    .o_mosi(qc4_sd_cmd), .i_miso(qc4_sd_dat0),
    .i_card_detect(1'b1),
    .o_int(x_irq)
);
`endif   // QC4_SDSPI

//______________________________________________________________________________
//
assign qc4_led = leds[0];

endmodule
