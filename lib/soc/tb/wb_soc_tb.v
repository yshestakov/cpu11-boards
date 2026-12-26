// SPDX-License-Identifier: MIT
//
// Testbench of wb_soc, the same environment as xen/lib/fusesoc/wbc_tb.v for the old SoCs:
// characters written by the test program to the console data register are printed,
// the simulation stops on '@' (the test program termination mark).
//
`timescale 1ns / 100ps

`ifndef WB_SOC_START
`define WB_SOC_START 0               // the start word / BSEL of the CPU (t11: 5 = start at 0)
`endif

`ifndef WB_TB_TIME_LIMIT
`define WB_TB_TIME_LIMIT 5000000
`endif

module wb_soc_tb();

localparam DEBOUNCE_MS = 5;

reg         clk;
wire        sys_us, sys_ms, sys_rst, pwr_rst;
wire        uart_txd, uart_rts;
wire        tty_end, tty_stb;
wire  [7:0] tty_dat;
wire  [7:0] seg_hex0, seg_hex1, seg_hex2, seg_hex3, leds;

//
// Speed up the reset button debouncer for simulation
//
initial
begin
   #100;
   dut.reset.count_db = DEBOUNCE_MS-1;
   dut.reset.key_down = 0;
end

initial
begin
   clk = 0;
   forever #5 clk = ~clk;
end

initial
begin
   #`WB_TB_TIME_LIMIT;
   $display("Time limit reached");
   $finish;
end

always @(posedge clk)
if (tty_stb)
begin
   $display("tty: %06O (%c)", tty_dat, (tty_dat > 8'o37) ? tty_dat : 8'o52);
   if (tty_dat == 8'o100)
   begin
      $display("@ detected");
      $finish;
   end
end

wb_soc #(
`ifdef WB_SOC_T11
   .CPU_REGS(2),
   .ACK_UNMAPPED(1),
`endif
`ifdef WB_SOC_TICK200
   .TIMER_TICK(200),
`endif
`ifdef WB_SOC_MEM32
   .MEM_AW(14),
`endif
`ifdef WB_SOC_GPIO14
   .GPIO_ADDR(22'o17777714),
   .GPIO_AMASK(22'o17777774),
`endif
`ifdef WB_SOC_GPIO_SEL1
   .GPIO_SEL(1),
`endif
`ifdef WB_SOC_VM1
   .CPU_REGS(1),
`endif
`ifdef WB_SOC_END_IO
   .END_ADDR0(22'o17777674),
   .END_ADDR1(22'o17777676),
`endif
   .DEBOUNCE_MS(DEBOUNCE_MS),
   .DCLO_WIDTH(2),
   .BAUD_RATE(921600)
) dut
(
   .osc_clk(clk),
   .sys_clk_p(clk),
   .sys_clk_n(~clk),
   .sys_plock(1'b1),
   .sys_us(sys_us),
   .sys_ms(sys_ms),
   .sys_rst(sys_rst),
   .pwr_rst(pwr_rst),

   .ext_reset(1'b1),
   .ext_ready(1'b1),
   .sup_rst(1'b0),
   .sup_pwr(1'b0),
   .ext_una(`WB_SOC_START),
   .ext_boot(2'b11),
   .ext_halt(1'b0),
   .ena_timer(1'b1),
   .ena_slow(1'b0),

   .uart_rxd(1'b1),
   .uart_txd(uart_txd),
   .uart_cts(1'b0),            // active low transmitter enable
   .uart_rts(uart_rts),
   .ch1_rx_ready_i(1'b1), .ch1_tx_data_i(8'h00), .ch1_tx_valid_i(1'b0),
   .ch2_rx_ready_i(1'b1), .ch2_tx_data_i(8'h00), .ch2_tx_valid_i(1'b0),

   .tty_end(tty_end),
   .tty_stb(tty_stb),
   .tty_dat(tty_dat),

   .seg_hex0(seg_hex0),
   .seg_hex1(seg_hex1),
   .seg_hex2(seg_hex2),
   .seg_hex3(seg_hex3),
   .leds(leds)
);

endmodule
