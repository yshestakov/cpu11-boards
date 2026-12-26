// SPDX-License-Identifier: MIT
//______________________________________________________________________________
//
// System clock of the Sipeed Tang Nano 20K (Gowin GW2AR-18C): the rPLL primitive makes the system clock and
// its copy shifted by 180 degrees (both are used by the CPUs, like the two outputs of the altpll of the DE0).
//
//   f(out) = 27 MHz * (FBDIV + 1) / (IDIV + 1)       (ODIV does not change it)
//   VCO    = f(out) * ODIV, must be in 500..1250 MHz, ODIV = 2, 4, 8, 16, ... (the last one that keeps the VCO in range)
//
// NANO20K_PLL_IDIV, NANO20K_PLL_FBDIV and NANO20K_PLL_ODIV (2, 4, 8, 16, 32, ...) come from the defs file of the target.
//______________________________________________________________________________
//
module nano20k_pll
(
   input  clkin,           // 27 MHz oscillator
   output clk_p,           // system clock
   output clk_n,           // system clock, 180 degrees
   output locked
);

rPLL #(
   .FCLKIN("27"),
   .DEVICE("GW2AR-18C"),
   .DYN_IDIV_SEL("false"),  .IDIV_SEL(`NANO20K_PLL_IDIV),
   .DYN_FBDIV_SEL("false"), .FBDIV_SEL(`NANO20K_PLL_FBDIV),
   .DYN_ODIV_SEL("false"),  .ODIV_SEL(`NANO20K_PLL_ODIV),
   .PSDA_SEL("1000"),       // CLKOUTP: 8 steps of 22.5 degrees = 180 degrees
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
   .PSDA(4'b0000), .DUTYDA(4'b0000), .FDLY(4'b1111),   // FDLY as in the IP generator output (xen/sn9/syn/gowin_rpll)
   .CLKOUT(clk_p),
   .CLKOUTP(),
   .CLKOUTD(),
   .CLKOUTD3(),
   .LOCK(locked)
);

// The 180 degree copy is the inverted clock (CLKOUTP with PSDA_SEL = 1000 was not checked on the hardware).
assign clk_n = ~clk_p;

endmodule
