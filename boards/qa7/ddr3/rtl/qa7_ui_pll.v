// SPDX-License-Identifier: MIT
//
// qa7_ui_pll - the clock of the SoC from ui_clk of the MIG: ui_clk (100 MHz) / DIV * 8 / 8: DIV = 16 gives 50 MHz, DIV = 8 gives 100 MHz, both phases
//
// The clocks of the SoC and of the bridge (wb_ddr3) come from MMCMs of one source, so they are related and the paths between them are
// timed (no synchronizers). A ratio of 1 or 2 keeps the edges aligned every 10 or 20 ns; ratios like 4/5 would leave 2.5 ns windows.
// Structure as the wrappers of xpll.v, but the input is an internal clock (no input buffer).
//
module qa7_ui_pll #(
   parameter DIV = 16,       // VCO 800 MHz / DIV: 16 - 50 MHz, 8 - 100 MHz
   parameter MULT10 = 80,    // the VCO is 100 MHz * MULT10 / 10: 80 - 800 MHz, 85 - 850 MHz (85 MHz with DIV = 10, the SD clock 50 MHz with SD_DIV = 17), the range of the MMCM is 600 to 1200 MHz
   parameter SD_DIV = 0      // 0: no third clock; else c2 = 800 MHz / SD_DIV (16: 50 MHz), the clock of the SD controller (wb_sdio ASYNC = 1), unrelated to the SoC clock in the design
)
(
   input  clk_in,        // ui_clk, 100 MHz
   output c0,            // 800 / DIV MHz
   output c1,            // the same, 180 degrees
   output c2,            // SD_DIV <> 0: 800 / SD_DIV MHz (not used, 0, otherwise)
   output locked
);
wire clkfbout, clkfbout_buf, c0_i, c1_i, c2_i, locked_int;
wire clkfboutb_unused, clkout1b_unused, clkout2_unused, clkout2b_unused, clkout3_unused, clkout3b_unused;
wire clkout4_unused, clkout5_unused, clkout6_unused, drdy_unused, psdone_unused, clkinstopped_unused, clkfbstopped_unused;
wire [15:0] do_unused;

MMCME2_ADV
#(.BANDWIDTH            ("OPTIMIZED"),
  .CLKOUT4_CASCADE      ("FALSE"),
  .COMPENSATION         ("ZHOLD"),
  .STARTUP_WAIT         ("FALSE"),
  .DIVCLK_DIVIDE        (1),
  .CLKFBOUT_MULT_F      (MULT10 / 10.0),   // the VCO
  .CLKFBOUT_PHASE       (0.000),
  .CLKFBOUT_USE_FINE_PS ("FALSE"),
  .CLKOUT0_DIVIDE_F     (DIV * 1.0),       // 800 / DIV MHz
  .CLKOUT0_PHASE        (0.000),
  .CLKOUT0_DUTY_CYCLE   (0.500),
  .CLKOUT0_USE_FINE_PS  ("FALSE"),
  .CLKOUT1_DIVIDE       ((SD_DIV == 0) ? 16 : SD_DIV),     // 800 / SD_DIV MHz
  .CLKOUT1_PHASE        (0.000),
  .CLKOUT1_DUTY_CYCLE   (0.500),
  .CLKOUT1_USE_FINE_PS  ("FALSE"),
  .CLKIN1_PERIOD        (10.000))
mmcm_adv_inst
(
   .CLKFBOUT (clkfbout), .CLKFBOUTB (clkfboutb_unused),
   .CLKOUT0 (c0_i), .CLKOUT0B (c1_i),
   .CLKOUT1 (c2_i), .CLKOUT1B (clkout1b_unused), .CLKOUT2 (clkout2_unused), .CLKOUT2B (clkout2b_unused),
   .CLKOUT3 (clkout3_unused), .CLKOUT3B (clkout3b_unused), .CLKOUT4 (clkout4_unused), .CLKOUT5 (clkout5_unused), .CLKOUT6 (clkout6_unused),
   .CLKFBIN (clkfbout_buf), .CLKIN1 (clk_in), .CLKIN2 (1'b0), .CLKINSEL (1'b1),
   .DADDR (7'h0), .DCLK (1'b0), .DEN (1'b0), .DI (16'h0), .DO (do_unused), .DRDY (drdy_unused), .DWE (1'b0),
   .PSCLK (1'b0), .PSEN (1'b0), .PSINCDEC (1'b0), .PSDONE (psdone_unused),
   .LOCKED (locked_int), .CLKINSTOPPED (clkinstopped_unused), .CLKFBSTOPPED (clkfbstopped_unused),
   .PWRDWN (1'b0), .RST (1'b0)
);

assign locked = locked_int;
BUFG clkf_buf (.O (clkfbout_buf), .I (clkfbout));
BUFG clk0_buf (.O (c0), .I (c0_i));
BUFG clk1_buf (.O (c1), .I (c1_i));
generate if (SD_DIV != 0) begin : g_sd
   BUFG clk2_buf (.O (c2), .I (c2_i));
end else begin : g_nosd
   assign c2 = 1'b0;
end endgenerate
endmodule
