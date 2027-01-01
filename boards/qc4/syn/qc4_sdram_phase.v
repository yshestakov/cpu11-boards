// SPDX-License-Identifier: MIT
// The phase shift of the SDRAM chip clock (c1 of qc4_pll_sdram) relative to the controller clock (c0), in ps.
// Increasing the phase pushes the clock edge later, which shifts the capture window.
// The value was not yet tuned on the board; 2500 ps (90 degrees of 100 MHz) is a starting point.
`define QC4_SDRAM_PHASE "2500"
