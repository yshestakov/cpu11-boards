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
`ifndef DE0_PANEL
`define DE0_PANEL 1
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

// channel 2 (supervisor console): echo, a link test that needs no PDP-11
wire  [7:0] ch2_data;
wire        ch2_valid, ch2_ready;
// channel 1 (reader): bytes from the host are discarded, nothing is sent
wire  [7:0] ch1_data;
wire        ch1_valid;

//______________________________________________________________________________
//
// Clock: the PLL feeds both phases of the system clock
//
`DE0_PLL corepll
(
   .inclk0(de0_clock_50_2),
   .c0(sys_clk_p),
   .c1(sys_clk_n),
   .locked(sys_plock)
);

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
   .BAUD_RATE(115200),
   .MUX(1),
   .DEBUG(`DE0_DEBUG),
   .PANEL(`DE0_PANEL),
   .PANEL_KEYS(13),
   .PANEL_XLEDS(2),
   .PANEL_CPU_ID(`DE0_CPU_ID),
   .PANEL_BOARD_ID(2),
   .READER(`DE0_READER),
   .MEM_AW(`DE0_MEM_AW),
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
   .ext_ready(1'b1),
   .sup_rst(1'b0),
   .sup_pwr(1'b0),
   .ext_una(`DE0_START),
   .ext_boot(2'b11),
   .ext_bootrom(1'b0),                  // no boot ROM on this board yet (wb_soc BOOT_ROM = 0)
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
   .ch2_tx_data_i(ch2_data),
   .ch2_tx_valid_i(ch2_valid),
   .ch2_tx_ready_o(ch2_ready),

   .mux_rx_drops_o(),
   .mux_tx_drops_o(),

   .panel_xleds_i({2'b00, keys_eff[12], keys_eff[11]}),   // LED8, LED9 show BUTTON1, BUTTON2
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
   .leds(leds)
);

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
