// SPDX-License-Identifier: MIT
//______________________________________________________________________________
//
// System clock of the Sipeed Tang Nano 9K (Gowin GW1NR-9C, speed grade C6/I5): the rPLL primitive makes the system clock;
// its 180 degree copy (used by the vm2 for its half-cycle paths) is the inverted clock, as on the Nano 20K.
//
//   f(out) = 27 MHz * (FBDIV + 1) / (IDIV + 1)       (ODIV does not change it)
//   VCO    = f(out) * ODIV, must be in 400..1200 MHz (DS117 table 3-21, GW1NR-9 C6/I5), PFD = 27 / (IDIV + 1) in 3..400 MHz
//   ODIV   = 2, 4, 8, 16, 32, 48, 64, 80, 96, 112, 128
//
// clk_ps is the system clock shifted by NANO9K_PLL_PSDA * 22.5 degrees (CLKOUTP; "0100" = 90 degrees, used by the PSRAM clock CK, see lib/wb_psram).
//
// NANO9K_PLL_IDIV, NANO9K_PLL_FBDIV and NANO9K_PLL_ODIV (and NANO9K_PLL_PSDA, default "0000") come from the defs file of the target.
//______________________________________________________________________________
//
`ifndef NANO9K_PLL_PSDA
`define NANO9K_PLL_PSDA "0000"
`endif
module nano9k_pll
(
   input  clkin,           // 27 MHz oscillator
   output clk_p,           // system clock
   output clk_n,           // system clock, 180 degrees
   output clk_ps,          // system clock, NANO9K_PLL_PSDA * 22.5 degrees (not used by the SoC targets)
   output locked
);

rPLL #(
   .FCLKIN("27"),
   .DEVICE("GW1NR-9C"),
   .DYN_IDIV_SEL("false"),  .IDIV_SEL(`NANO9K_PLL_IDIV),
   .DYN_FBDIV_SEL("false"), .FBDIV_SEL(`NANO9K_PLL_FBDIV),
   .DYN_ODIV_SEL("false"),  .ODIV_SEL(`NANO9K_PLL_ODIV),
   .PSDA_SEL(`NANO9K_PLL_PSDA),
   .DYN_DA_EN("false"),
   .DUTYDA_SEL("1000"),
   .CLKOUT_FT_DIR(1'b1),  .CLKOUTP_FT_DIR(1'b1),
   .CLKOUT_DLY_STEP(0),   .CLKOUTP_DLY_STEP(0),
   .CLKFB_SEL("internal"),
   .CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"), .CLKOUTD_BYPASS("false"),
   .DYN_SDIV_SEL(2),
   .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT")
) pll
(
   .CLKIN(clkin),
   .CLKFB(1'b0),
   .RESET(1'b0), .RESET_P(1'b0),
   .FBDSEL(6'b000000), .IDSEL(6'b000000), .ODSEL(6'b000000),
   .PSDA(4'b0000), .DUTYDA(4'b0000), .FDLY(4'b1111),
   .CLKOUT(clk_p),
   .CLKOUTP(clk_ps),
   .CLKOUTD(),
   .CLKOUTD3(),
   .LOCK(locked)
);

assign clk_n = ~clk_p;

endmodule
