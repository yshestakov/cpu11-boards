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

module qa7_top
(
   input          qa7_clock_50,     // clock input 50 MHz
                                    //
   input          qa7_reset_n,      // push reset button, core board SW2
   input    [4:0] qa7_button,       // push button [4:0], daughter board
   output   [5:0] qa7_led,          // led outputs: 0 - core board, [5:1] - daughter board
   output   [7:0] qa7_hex,          // seven segment digit mask
   output   [2:0] qa7_hsel,         // seven segment digit select
                                    //
   output         qa7_uart_txd,     // UART transmitter
   input          qa7_uart_rxd,     // UART receiver
                                    //
   inout   [1:0]  qa7_gpio1         // GPIO Connection 1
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
// channel 1 (reader): bytes from the host are discarded, nothing is sent
wire  [7:0] ch1_data;
wire        ch1_valid;

//______________________________________________________________________________
//
// Clock: the PLL feeds both phases of the system clock
//
`QA7_PLL corepll
(
   .inclk0(qa7_clock_50),
   .c0(sys_clk_p),
   .c1(sys_clk_n),
   .locked(sys_plock)
);

//______________________________________________________________________________
//
// The SoC. osc_clk is the system clock (qa7_clock_50 can feed the PLL only),
// so OSCCLK is SYSCLK: the millisecond counters of wb_rst run from it.
//
// The link divisor is SYSCLK / QA7_LINK_BAUD rounded down; QA7_LINK_BAUD is chosen so that
// it is (almost) exact: 95 MHz / 922000 = 103.04, floor 103, the real rate is 922330 baud, 0.08 % from 921600.
//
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
   .MEM_AW(`QA7_MEM_AW),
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
   .ext_ready(1'b1),
   .sup_rst(1'b0),
   .sup_pwr(1'b0),
   .ext_una(`QA7_START),
   .ext_boot(2'b11),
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
   .ch2_tx_data_i(ch2_data),
   .ch2_tx_valid_i(ch2_valid),
   .ch2_tx_ready_o(ch2_ready),

   .mux_rx_drops_o(),
   .mux_tx_drops_o(),

   .dbg_rx_data_i(8'h00), .dbg_rx_valid_i(1'b0), .dbg_tx_ready_i(1'b1),       // the debug module is on the link (channel 4)
   .panel_keys_i(panel_keys_i),
   .panel_keys_o(panel_keys_o),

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

assign qa7_led = leds[5:0];

// PMOD pins: the microsecond and millisecond strobes, for a scope
assign qa7_gpio1[0] = ena_us;
assign qa7_gpio1[1] = ena_ms;

endmodule
