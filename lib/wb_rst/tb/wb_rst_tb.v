//
// Lock-step comparison of wb_rst against the original wbc_rst (cpu11 wbc_lib)
// with scaled-down parameters. Any output mismatch (X included) fails the test.
//
`timescale 1ns / 1ps
module wb_rst_tb;

localparam OSCCLK = 100000;         // 100 osc clocks per ms
localparam REFCLK = 10000000;       // 10 sys clocks per us

reg osc_clk = 0, sys_clk = 0;
reg pll_lock = 0, button = 1, sys_ready = 0;

always #50 osc_clk = ~osc_clk;      // 10 MHz in the model (time scale is arbitrary)
always #7  sys_clk = ~sys_clk;

wire [7:0] o_new, o_ref;

wb_rst #(.OSCCLK(OSCCLK), .REFCLK(REFCLK), .PWR_WIDTH(7), .DCLO_WIDTH(15),
         .ACLO_DELAY(7), .LONGKEY(20), .DEBOUNCE(3), .SYSTICK(100),
         .SLOW_DIV(20)) dut
(
   .osc_clk(osc_clk), .sys_clk(sys_clk), .pll_lock(pll_lock),
   .button(button), .sys_ready(sys_ready),
   .pwr_rst(o_new[0]), .sys_rst(o_new[1]), .sys_dclo(o_new[2]),
   .sys_aclo(o_new[3]), .sys_us(o_new[4]), .sys_ms(o_new[5]),
   .sys_slow(o_new[6]), .sys_irq(o_new[7])
);

wbc_rst #(.OSCCLK(OSCCLK), .REFCLK(REFCLK), .PWR_WIDTH(7), .DCLO_WIDTH(15),
          .ACLO_DELAY(7), .LONGKEY(20), .DEBOUNCE(3), .SYSTICK(100),
          .SLOW_DIV(20)) ref
(
   .osc_clk(osc_clk), .sys_clk(sys_clk), .pll_lock(pll_lock),
   .button(button), .sys_ready(sys_ready),
   .pwr_rst(o_ref[0]), .sys_rst(o_ref[1]), .sys_dclo(o_ref[2]),
   .sys_aclo(o_ref[3]), .sys_us(o_ref[4]), .sys_ms(o_ref[5]),
   .sys_slow(o_ref[6]), .sys_irq(o_ref[7])
);

integer errors = 0, checks = 0, seen_irq = 0, pwr_pulses = 0, rst_pulses = 0;
reg [7:0] last = 8'bx;

always @(posedge sys_clk)
begin
   checks = checks + 1;
   if (o_new !== o_ref)
   begin
      errors = errors + 1;
      if (errors < 10)
         $display("MISMATCH t=%0t new=%b ref=%b", $time, o_new, o_ref);
   end
   if (o_new[7]) seen_irq = 1;
   if (last[0] === 1'b1 && o_new[0] === 1'b0) pwr_pulses = pwr_pulses + 1;
   if (last[1] === 1'b1 && o_new[1] === 1'b0) rst_pulses = rst_pulses + 1;
   last = o_new;
end

initial
begin
   #2000    pll_lock = 1;
   #3000    sys_ready = 1;
   #400000  button = 0;            // short press: warm reset
   #8000    button = 1;
   #400000  button = 0;            // long press: power reset
   #3000000 button = 1;
   #1500000 pll_lock = 0;          // PLL failure
   #20000   pll_lock = 1;
   #1500000;
   $display("checks=%0d errors=%0d irq_seen=%0d pwr_resets=%0d sys_resets=%0d",
            checks, errors, seen_irq, pwr_pulses, rst_pulses);
   if (errors == 0 && seen_irq && pwr_pulses >= 3 && rst_pulses >= 4) $display("PASS"); else $display("FAIL");
   $finish;
end
endmodule
