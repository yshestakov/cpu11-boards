// SPDX-License-Identifier: MIT
// Macros that the library files need before they are parsed (Gowin synthesis keeps a macro for the files that follow it).
// WB_MEM_BYTE_LANES: wb_mem as two byte-wide arrays (inferred as block RAM with byte enables, see lib/wb_mem).
`define WB_MEM_BYTE_LANES 1
