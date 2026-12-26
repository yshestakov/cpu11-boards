// SPDX-License-Identifier: MIT
//______________________________________________________________________________
//
// Top module for the Sipeed Tang Nano 20K (Gowin GW2AR-18C) with the generic wb_soc of the cpu11-boards library.
// The console of the PDP-11 and the other channels go over the multiplexed serial link (wb_uart_mux) on the UART of
// the on-board BL616 (USB, shows up as the second port of the "20K's FRIEND" device, /dev/ttyUSB2 on samar):
//
//   USB UART  <-- link -->  wb_uart_mux
//                             ch0  PDP-11 console (wb_uart_vc)
//                             ch1  paper tape reader or discarded
//                             ch2  supervisor console, echo (bring-up test)
//                             ch3  virtual GPIO panel (wb_panel)
//                             ch4  debug module (NANO20K_DEBUG = 1)
//
// The board has two push buttons and six LEDs (all active low LEDs), so the panel has 5 keys:
//   key 0 enable the system timer, key 1 slow clock, key 2 halt request (these three: the host only)
//   key 3 = S1 reset (physical or virtual), key 4 = S2 (reported only)
//   LED0..LED5 show the first 6 status LEDs of the SoC (the panel reports all 8).
//
// Macros (the defs file of the target): NANO20K_SYS_CLOCK (Hz), NANO20K_LINK_BAUD, NANO20K_CPU_ID, NANO20K_PLL_*, and the
// optional NANO20K_START, NANO20K_DEBUG, NANO20K_MEM_AW, NANO20K_GPIO_ADDR / _AMASK / _SEL, NANO20K_CPU_REGS, NANO20K_ACK_UNMAPPED, NANO20K_BTN_HIGH (1: a pressed button reads 1).
//______________________________________________________________________________
//
`ifndef NANO20K_DEBUG
`define NANO20K_DEBUG 0
`endif
`ifndef NANO20K_MEM_AW
`define NANO20K_MEM_AW 13           // RAM size, address width in words: 13 - 16 KB, 14 - 32 KB
`endif
`ifndef NANO20K_GPIO_ADDR
`define NANO20K_GPIO_ADDR 4194240   // display registers: 22'o17777700 (decimal)
`endif
`ifndef NANO20K_GPIO_AMASK
`define NANO20K_GPIO_AMASK 4194288  // 22'o17777760
`endif
`ifndef NANO20K_GPIO_SEL
`define NANO20K_GPIO_SEL 0
`endif
`ifndef NANO20K_CPU_REGS
`define NANO20K_CPU_REGS 0
`endif
`ifndef NANO20K_ACK_UNMAPPED
`define NANO20K_ACK_UNMAPPED 0
`endif
`ifndef NANO20K_START
`define NANO20K_START 0
`endif
`ifndef NANO20K_BTN_HIGH
`define NANO20K_BTN_HIGH 1
`endif
`ifndef NANO20K_CPU_ID
`define NANO20K_CPU_ID 2            // CPU ID reported by the panel: 1 vm1, 2 vm2, 3 vm3, 4 lsi, 5 t11, 6 f11, 7 am4
`endif

// NANO20K_SDRAM: the RAM of the PDP-11 is the SDRAM in the package of the GW2AR-18 behind wb_sdram (the OpenCores controller and a write-back cache, docs/mem_ctrl.md):
// wb_soc with MEM_EXT = 1, the clocks come from nano20k_sdram_pll (the SoC runs on clk_wb, the memory clock is half of it), the CPU is held (ext_ready) until the SDRAM is
// initialised and the program image (NANO20K_IMG_WORDS words of test.mem) is in it. NANO20K_MEM_AW is the RAM window (words), NANO20K_CACHE_AW and NANO20K_BL
// the cache. NANO20K_SOC_HALF: the SoC runs on the memory clock (the Wishbone clock of the controller / 2) instead of on the Wishbone clock: a bus timer of a CPU
// (51..64 clocks of the CPU) then lasts twice as long in clocks of the controller: with the SoC on the controller's clock the vm2 took bus errors, a miss behind
// a write-back takes up to about 75 clocks; with NANO20K_MEM_GNT (default 1) the CPU's grant is withdrawn while the SDRAM has not answered and its bus timer stands still. NANO20K_SYS_CLOCK is the clock of the SoC. LED8..LED11 of the panel (in clocks of the SoC): 8 an access took more than
// 40 clocks, 9 the longest access was over 50 clocks, 10 over 63 clocks (the bus timers of the CPUs are 51..64), 11 the SDRAM is ready.
`ifndef NANO20K_MEM_GNT
`define NANO20K_MEM_GNT 1           // the grant of the CPUs is withdrawn while the SDRAM has not answered: the bus timer stands still (wb_soc MEM_GNT)
`endif
`ifndef NANO20K_IMG_WORDS
`define NANO20K_IMG_WORDS 0
`endif
`ifndef NANO20K_CACHE_AW
`define NANO20K_CACHE_AW 9
`endif
`ifndef NANO20K_BL
`define NANO20K_BL 4
`endif

module nano20k
(
   input          clk27,            // 27 MHz oscillator
   input    [1:0] key,              // S1 (pin 88), S2 (pin 87)
   output   [5:0] led,              // LEDs, 0 = lit
   output         uart_txd,         // to the BL616 (host RX)
   input          uart_rxd          // from the BL616 (host TX)
`ifdef NANO20K_SDRAM
   ,
   output         O_sdram_clk,      // the embedded SDRAM (names of the Gowin tool, no constraints)
   output         O_sdram_cke,
   output         O_sdram_cs_n,
   output         O_sdram_cas_n,
   output         O_sdram_ras_n,
   output         O_sdram_wen_n,
   output   [3:0] O_sdram_dqm,
   output  [10:0] O_sdram_addr,
   output   [1:0] O_sdram_ba,
   inout   [31:0] IO_sdram_dq
`endif
);

localparam SYSCLK = `NANO20K_SYS_CLOCK;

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

`ifdef NANO20K_SDRAM
wire        clk_wb, clk_mc, clk_ps;
nano20k_sdram_pll corepll
(
   .clkin(clk27),
   .clk_wb(clk_wb),
   .clk_mc(clk_mc), .clk_ps(clk_ps),
   .locked(sys_plock)
);
`ifdef NANO20K_SOC_HALF
localparam WBPS = 2;                            // clocks of the controller per clock of the SoC
assign sys_clk_p = clk_mc;
`else
localparam WBPS = 1;
assign sys_clk_p = clk_wb;
`endif
assign sys_clk_n = ~sys_clk_p;                  // as in nano20k_pll.v: the inverter gives a working 180 degree copy

wire        sdram_rst;
wire [15:0] lat_max;
wire [31:0] cnt_slow, cnt_hit, cnt_miss, cnt_evict;
assign sdram_rst = ~sys_plock;                  // not the reset of the CPU: a CPU reset must not wipe the RAM

`ifdef NANO20K_SDRC_GW
`ifndef NANO20K_SDRC_CLK
`define NANO20K_SDRC_CLK clk_ps        // the clock of the chip: clk_ps (CLKOUTP, NANO20K_PLL_PSDA), clk_wb or ~clk_wb
`endif
// the Gowin SDRAM controller IP (embedded SDRAM, 32 bit): the cache of wb_sdram_gw in front of it, the controller clock is the clock of the cache (clk_wb),
// the chip gets the same clock (no phase shift: the margins at 54..108 MHz are large; the reference design of Gowin shifts it by 45 degrees at 165 MHz)
wb_sdram_gw #(.ADDR_W(22), .MEMF("test.mem"), .IMG_WORDS(`NANO20K_IMG_WORDS), .CACHE_AW(`NANO20K_CACHE_AW), .BL(`NANO20K_BL), .SLOW_THR(40 * WBPS), .ACK_HOLD(WBPS)) sdram
(
   .wb_clk_i(clk_wb), .sdram_clk_i(`NANO20K_SDRC_CLK), .rst_i(sdram_rst), .lock_i(sys_plock),
   .adr_i(mem_adr), .dat_i(mem_dat_w), .dat_o(mem_dat_r), .cyc_i(mem_cyc), .stb_i(mem_stb), .we_i(mem_we), .sel_i(mem_sel), .ack_o(mem_ack),
   .ready_o(mem_ready),
   .O_sdram_clk(O_sdram_clk), .O_sdram_cke(O_sdram_cke), .O_sdram_cs_n(O_sdram_cs_n), .O_sdram_cas_n(O_sdram_cas_n), .O_sdram_ras_n(O_sdram_ras_n),
   .O_sdram_wen_n(O_sdram_wen_n), .O_sdram_dqm(O_sdram_dqm), .O_sdram_addr(O_sdram_addr), .O_sdram_ba(O_sdram_ba), .IO_sdram_dq(IO_sdram_dq),
   .lat_max(lat_max), .cnt_slow(cnt_slow), .cnt_hit(cnt_hit), .cnt_miss(cnt_miss), .cnt_evict(cnt_evict)
);
`else
wire        sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n, sd_oe;
wire  [3:0] sd_dqm;
wire [12:0] sd_a;
wire  [1:0] sd_ba;
wire [31:0] sd_dq_o;
wb_sdram #(.ADDR_W(22), .WIDE(1), .WB_HZ(SYSCLK * WBPS), .MEMF("test.mem"), .IMG_WORDS(`NANO20K_IMG_WORDS), .CACHE_AW(`NANO20K_CACHE_AW), .BL(`NANO20K_BL), .SLOW_THR(40 * WBPS), .ACK_HOLD(WBPS)) sdram
(
   .wb_clk_i(clk_wb), .mc_clk_i(clk_mc), .rst_i(sdram_rst),
   .adr_i(mem_adr), .dat_i(mem_dat_w), .dat_o(mem_dat_r), .cyc_i(mem_cyc), .stb_i(mem_stb), .we_i(mem_we), .sel_i(mem_sel), .ack_o(mem_ack),
   .ready_o(mem_ready),
   .sd_cke(sd_cke), .sd_cs_n(sd_cs_n), .sd_ras_n(sd_ras_n), .sd_cas_n(sd_cas_n), .sd_we_n(sd_we_n), .sd_dqm(sd_dqm), .sd_a(sd_a), .sd_ba(sd_ba),
   .sd_dq_o(sd_dq_o), .sd_dq_oe(sd_oe), .sd_dq_i(IO_sdram_dq),
   .lat_max(lat_max), .cnt_slow(cnt_slow), .cnt_hit(cnt_hit), .cnt_miss(cnt_miss), .cnt_evict(cnt_evict)
);
assign O_sdram_clk   = clk_mc;
assign O_sdram_cke   = sd_cke;
assign O_sdram_cs_n  = sd_cs_n;
assign O_sdram_cas_n = sd_cas_n;
assign O_sdram_ras_n = sd_ras_n;
assign O_sdram_wen_n = sd_we_n;
assign O_sdram_dqm   = sd_dqm;
assign O_sdram_addr  = sd_a[10:0];
assign O_sdram_ba    = sd_ba;
assign IO_sdram_dq   = sd_oe ? sd_dq_o : 32'bz;
`endif
assign xleds = {mem_ready, lat_max > 63 * WBPS, lat_max > 50 * WBPS, cnt_slow != 32'd0};
`else
nano20k_pll corepll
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
reg  [4:0] keys_a, keys_b;
wire [1:0] btn = `NANO20K_BTN_HIGH ? key : ~key;
always @(posedge sys_clk_p)
begin
   keys_a <= {btn[1], btn[0], 3'b000};      // bit 4 = S2, bit 3 = S1 (bits 0..2: virtual keys only)
   keys_b <= keys_a;
end
wire [4:0] keys_eff;
wire       reset_btn_n = ~keys_eff[3];

wb_soc #(
   .OSCCLK(SYSCLK),
   .SYSCLK(SYSCLK),
   .BAUD_RATE(115200),
   .MUX(1),
   .DEBUG(`NANO20K_DEBUG),
   .PANEL(1),
   .PANEL_KEYS(5),
`ifdef NANO20K_SDRAM
   .PANEL_XLEDS(4),
`else
   .PANEL_XLEDS(0),
`endif
   .PANEL_CPU_ID(`NANO20K_CPU_ID),
   .PANEL_BOARD_ID(3),
   .READER(0),
   .MEM_AW(`NANO20K_MEM_AW),
`ifdef NANO20K_SDRAM
   .MEM_EXT(1),
   .MEM_GNT(`NANO20K_MEM_GNT),
   .MEM_TYPE(2),                            // the memory record of the panel: SDRAM, the 8 MB (2**13 KB) of the GW2AR-18; the window is MEM_AW
   .MEM_KB_LOG2(13),
   .MEM_10KHZ((SYSCLK * WBPS) / 10000),      // the clock of the latency counters: the controller clock
   .MEM_CACHE_AW(`NANO20K_CACHE_AW),         // the cache record: lines, words per line (BL), 4 byte words
   .MEM_CACHE_BL(`NANO20K_BL),
   .MEM_CACHE_WB2(2),
   .PANEL_STAT_TYPE(1),                     // the cache counters of wb_sdram, the record of wb_ddr3 (type 1, 36 nibbles; latency in clocks of the controller)
   .PANEL_STAT_NIBBLES(36),
`endif
   .GPIO_ADDR(`NANO20K_GPIO_ADDR),
   .GPIO_AMASK(`NANO20K_GPIO_AMASK),
   .GPIO_SEL(`NANO20K_GPIO_SEL),
   .CPU_REGS(`NANO20K_CPU_REGS),
   .ACK_UNMAPPED(`NANO20K_ACK_UNMAPPED),
   .LINK_BAUD(`NANO20K_LINK_BAUD)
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
   .ext_una(`NANO20K_START),
   .ext_boot(2'b11),
   .ext_bootrom(1'b0),                  // no boot ROM on this board yet (wb_soc BOOT_ROM = 0)
   .ext_halt(keys_eff[2]),
   .ena_timer(keys_eff[0]),
   .ena_slow(keys_eff[1]),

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
`ifdef NANO20K_SDRAM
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
);

assign led = ~leds[5:0];

endmodule
