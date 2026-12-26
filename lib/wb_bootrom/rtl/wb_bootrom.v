// SPDX-License-Identifier: MIT
//
// wb_bootrom - the boot ROM of the SoC: a small read-only Wishbone slave with the absolute loader (sw/absldr.s)
//
// The CPUs of the library can start from 0173000 (the I/O page, flat address 17773000), see the start options of the
// cpu_adapt_* modules and wb_soc BOOT_ROM. The ROM holds the loader that reads an absolute (.lda) tape from the paper tape
// reader and starts the program, so a program can be loaded into any RAM, also one that is empty at the start (DDR3).
//
// The window is 2**ROM_AW 16-bit words (default 256 words = 512 bytes). The content is loaded from the ROMF file
// ($readmemh, one 16-bit hex word per line, made by sw/mkrom.py); words that the file does not cover read as zero.
// A write is acknowledged and ignored (the ROM stays as it is). The acknowledge is registered: it comes on the first clock after the strobe (as in wb_pc11r), the data with it.
//
// Extension point: the module is the place where more could be put behind the same window later, for example a mailbox RAM
// shared with an I/O co-processor that emulates disks; the CPU side (this slave) would not change.
//
module wb_bootrom #(
   parameter ADDR_W  = 22,            // bus address width (bytes)
   parameter ROM_AW  = 8,             // the ROM has 2**ROM_AW words
   parameter ROMF    = "absldr.mem"   // the image
)(
   input                wb_clk_i,
   input  [ADDR_W-1:0]  wb_adr_i,
   output reg [15:0]    wb_dat_o,
   input                wb_cyc_i,
   input                wb_we_i,
   input                wb_stb_i,
   output               wb_ack_o
);
reg [15:0] rom [0:(2**ROM_AW)-1];
reg        ack;
integer    i;

initial
begin
   for (i = 0; i < 2**ROM_AW; i = i + 1)
      rom[i] = 16'h0000;
   $readmemh(ROMF, rom);
end

always @(posedge wb_clk_i)
begin
   if (wb_cyc_i & wb_stb_i)
      wb_dat_o <= rom[wb_adr_i[ROM_AW:1]];
   ack <= wb_cyc_i & wb_stb_i & ~ack;
end

assign wb_ack_o = ack;
endmodule
