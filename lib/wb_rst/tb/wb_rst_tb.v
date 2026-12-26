// SPDX-License-Identifier: MIT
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
   .button(button), .sys_ready(sys_ready), .sup_rst_i(1'b0), .sup_pwr_i(1'b0),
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

//
// Supervisor control: a second instance with the button idle, driven by sup_*
//
reg sup_rst = 0, sup_pwr = 0;
wire s_pwr, s_rst, s_dclo, s_aclo;
wb_rst #(.OSCCLK(OSCCLK), .REFCLK(REFCLK), .PWR_WIDTH(7), .DCLO_WIDTH(15),
         .ACLO_DELAY(7), .LONGKEY(20), .DEBOUNCE(3), .SYSTICK(100),
         .SLOW_DIV(20)) sup
(
   .osc_clk(osc_clk), .sys_clk(sys_clk), .pll_lock(pll_lock),
   .button(1'b1), .sys_ready(sys_ready), .sup_rst_i(sup_rst), .sup_pwr_i(sup_pwr),
   .pwr_rst(s_pwr), .sys_rst(s_rst), .sys_dclo(s_dclo), .sys_aclo(s_aclo),
   .sys_us(), .sys_ms(), .sys_slow(), .sys_irq()
);

integer sup_errors = 0, sup_checks = 0;

// Intervals SYS_RST fall -> DCLO fall and DCLO fall -> ACLO fall, measured on the
// supervisor instance (first warm reset) and on the reference one (power-up)
integer gd_s = -1, ga_s = -1, gd_r = -1, ga_r = -1, cd_s = 0, ca_s = 0, cd_r = 0, ca_r = 0;
reg ps_rst = 1, ps_dclo = 1, pr_rst = 1, pr_dclo = 1;
always @(posedge sys_clk)
begin
   if (s_rst === 1'b0 && s_dclo === 1'b1) cd_s = cd_s + 1;
   if (s_dclo === 1'b0 && s_aclo === 1'b1) ca_s = ca_s + 1;
   if (ps_dclo === 1'b1 && s_dclo === 1'b0 && gd_s < 0 && cd_s > 0) gd_s = cd_s;
   if (s_aclo === 1'b0 && ga_s < 0 && ca_s > 0) ga_s = ca_s;
   if (s_rst === 1'b1) begin cd_s = 0; ca_s = 0; end
   ps_dclo <= s_dclo;
   if (o_ref[1] === 1'b0 && o_ref[2] === 1'b1) cd_r = cd_r + 1;
   if (o_ref[2] === 1'b0 && o_ref[3] === 1'b1) ca_r = ca_r + 1;
   if (pr_dclo === 1'b1 && o_ref[2] === 1'b0 && gd_r < 0 && cd_r > 0) gd_r = cd_r;
   if (o_ref[3] === 1'b0 && ga_r < 0 && ca_r > 0) ga_r = ca_r;
   pr_dclo <= o_ref[2];
end
task expect(input cond, input [255:0] what);
begin
   sup_checks = sup_checks + 1;
   if (!cond) begin sup_errors = sup_errors + 1; $display("SUP FAIL t=%0t: %0s", $time, what); end
end
endtask

task sys_clks(input integer n);
begin repeat (n) @(posedge sys_clk); #1; end
endtask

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
   //
   // Supervisor requests. The button is idle, PLL locked, system ready, the
   // instance has long left its power-up reset.
   //
   sys_clks(200);
   expect(!s_pwr && !s_rst && !s_dclo && !s_aclo, "idle: no resets");
   sup_rst = 1;                                   // warm reset held
   sys_clks(3);
   expect(s_rst && s_dclo && s_aclo && !s_pwr, "warm: SYS_RST, DCLO, ACLO asserted, no power reset");
   sys_clks(40);
   expect(s_rst && s_dclo && s_aclo, "warm: still asserted while held");
   sup_rst = 0;
   sys_clks(4);
   expect(!s_rst && s_dclo, "warm: SYS_RST released first, DCLO still on");
   sys_clks(32);
   expect(!s_dclo, "warm: DCLO released");
   sys_clks(20);
   expect(!s_aclo, "warm: ACLO released after the delay");
   sys_clks(20);
   sup_pwr = 1;                                   // power reset held (osc domain sync)
   sys_clks(40);
   expect(s_pwr && s_rst && s_dclo && s_aclo, "power: all asserted");
   sup_pwr = 0;
   sys_clks(60);
   expect(!s_pwr, "power: PWR_RST released after PWR_WIDTH");
   sys_clks(200);
   expect(!s_rst && !s_dclo && !s_aclo, "power: all released in the end");
   sup_rst = 1; sys_clks(1); sup_rst = 0;         // one clock pulse is enough
   sys_clks(3);
   expect(s_rst || s_dclo, "warm: a short pulse still resets");
   sys_clks(300);
   expect(!s_rst && !s_dclo && !s_aclo, "warm: back to run after the pulse");
   expect(gd_s > 0 && gd_s == gd_r, "warm: SYS_RST->DCLO interval equals the original power-up one");
   expect(ga_s > 0 && ga_s == ga_r, "warm: DCLO->ACLO interval equals the original power-up one");
   $display("intervals sup dclo=%0d aclo=%0d, ref dclo=%0d aclo=%0d", gd_s, ga_s, gd_r, ga_r);
   $display("supervisor checks=%0d errors=%0d", sup_checks, sup_errors);
   $display("checks=%0d errors=%0d irq_seen=%0d pwr_resets=%0d sys_resets=%0d",
            checks, errors, seen_irq, pwr_pulses, rst_pulses);
   if (errors == 0 && sup_errors == 0 && seen_irq && pwr_pulses >= 3 && rst_pulses >= 4) $display("PASS"); else $display("FAIL");
   $finish;
end
endmodule
