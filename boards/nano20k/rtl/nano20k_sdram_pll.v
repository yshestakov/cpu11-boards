// SPDX-License-Identifier: MIT
//______________________________________________________________________________
//
// Clocks of the SDRAM designs of the Tang Nano 20K (Gowin GW2AR-18C): one rPLL, 27 MHz in,
//   clk_wb   = CLKOUT   the Wishbone clock of the SDRAM controller and of the SoC / test master
//   clk_mc   = CLKOUTD  = clk_wb / 2, from the same divider chain, aligned: the memory clock (the controller wants it so, mc_doc.pdf 2.9);
//                       it is also the clock of the SDRAM chip (no phase shift: at 27 MHz the margins are large)
// f(CLKOUT) = 27 MHz * (FBDIV + 1) / (IDIV + 1), VCO = f * ODIV in 500..1250 MHz (see nano20k_pll.v); the divisors come from the defs file of the target.
//______________________________________________________________________________
//
`ifndef NANO20K_PLL_PSDA
`define NANO20K_PLL_PSDA "0000"           // phase of CLKOUTP, 4 bits: steps of 22.5 degrees
`endif
module nano20k_sdram_pll
(
   input  clkin,           // 27 MHz oscillator
   output clk_wb,
   output clk_mc,
   output clk_ps,          // CLKOUTP: clk_wb shifted by PSDA_SEL * 22.5 degrees (the clock of the chip of the Gowin controller)
   output locked
);

rPLL #(
   .FCLKIN("27"),
   .DEVICE("GW2AR-18C"),
   .DYN_IDIV_SEL("false"),  .IDIV_SEL(`NANO20K_PLL_IDIV),
   .DYN_FBDIV_SEL("false"), .FBDIV_SEL(`NANO20K_PLL_FBDIV),
   .DYN_ODIV_SEL("false"),  .ODIV_SEL(`NANO20K_PLL_ODIV),
   .PSDA_SEL(`NANO20K_PLL_PSDA),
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
   .CLKOUT(clk_wb),
   .CLKOUTP(clk_ps),
   .CLKOUTD(clk_mc),
   .CLKOUTD3(),
   .LOCK(locked)
);

endmodule
