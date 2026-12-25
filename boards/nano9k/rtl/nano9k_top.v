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
// optional NANO9K_START, NANO9K_DEBUG, NANO9K_MEM_AW, NANO9K_GPIO_ADDR / _AMASK / _SEL, NANO9K_CPU_REGS, NANO9K_ACK_UNMAPPED, NANO9K_BTN_HIGH (1: a pressed button reads 1).
//______________________________________________________________________________
//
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
   .PANEL_XLEDS(0),
   .PANEL_CPU_ID(`NANO9K_CPU_ID),
   .PANEL_BOARD_ID(4),
   .READER(0),
   .MEM_AW(`NANO9K_MEM_AW),
   .GPIO_ADDR(`NANO9K_GPIO_ADDR),
   .GPIO_AMASK(`NANO9K_GPIO_AMASK),
   .GPIO_SEL(`NANO9K_GPIO_SEL),
   .CPU_REGS(`NANO9K_CPU_REGS),
   .ACK_UNMAPPED(`NANO9K_ACK_UNMAPPED),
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
   .ext_bootrom(1'b0),                  // no boot ROM on this board yet (wb_soc BOOT_ROM = 0)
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
   .panel_stat_i(256'd0),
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
