// SPDX-License-Identifier: MIT
// The phase shift (ps) of the SDRAM clock c1 of de0_pll_sdram against c0 (the cache clock), 100 MHz: 10000 ps is a period. A string macro: Quartus takes it only from a source file.
// Found on the board by sweeping (docs/mem_ctrl.md): the link test passes with 9750, 0, 250, 500 and 750 ps and fails with 9000, 9500 and 1000 ps. TimeQuest closes the crossing of the two
// clocks only with 0 (+3.0 ns at the 85 C model, -4.1 ns with 250 ps: a small shift leaves a few hundred ps to one of the two directions), and 0 is inside the window, so it is 0.
`define DE0_SDRAM_PHASE "0"
