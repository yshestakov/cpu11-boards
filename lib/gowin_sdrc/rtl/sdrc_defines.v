// The two macros that the Gowin IP generator writes into sdrc_defines.v for the embedded SDRAM of the GW2AR-18 (IPUG279, SDRC_EMB);
// the widths of the SDRAM (32 bit data, 2 bank bits, 11 row bits, 8 column bits: 8 MB) are inside the encrypted IP files.
`define MODULE_NAME SDRAM_controller_top_SIP
`define GW2AR18
