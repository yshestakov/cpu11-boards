// SPDX-License-Identifier: MIT
//
// Test bench of wb_bootrom: every word of the image reads back, writes change nothing, the acknowledge comes on the first clock after the strobe,
// nothing happens without a strobe.
//
`timescale 1ns/1ps
module wb_bootrom_tb();
localparam ROM_AW = 8;
reg         clk = 0;
reg  [21:0] adr = 0;
reg         cyc = 0, stb = 0, we = 0;
wire [15:0] dat;
wire        ack;
reg  [15:0] ref [0:(2**ROM_AW)-1];
integer     i, errors = 0, lat;

always #5 clk = ~clk;

wb_bootrom #(.ADDR_W(22), .ROM_AW(ROM_AW), .ROMF("wb_bootrom_tb.mem")) dut
(.wb_clk_i(clk), .wb_adr_i(adr), .wb_dat_o(dat), .wb_cyc_i(cyc), .wb_we_i(we), .wb_stb_i(stb), .wb_ack_o(ack));

task access(input [21:0] a, input w, output [15:0] d);
begin
   @(posedge clk); #1; adr = a; we = w; cyc = 1; stb = 1; lat = 0;
   @(posedge clk); #1;
   while (!ack) begin @(posedge clk); #1; lat = lat + 1; end
   d = dat;
   cyc = 0; stb = 0; we = 0;
   @(posedge clk); #1;
end
endtask

reg [15:0] v;
initial
begin
   $readmemh("wb_bootrom_tb.mem", ref);
   // 1. every word, at the addresses of the window (the base is the decoder's business)
   for (i = 0; i < 2**ROM_AW; i = i + 1)
   begin
      access(22'o17773000 + 2 * i, 0, v);
      if (v !== ref[i]) begin errors = errors + 1; $display("FAIL: word %0d reads %04x, want %04x", i, v, ref[i]); end
      if (lat != 0) begin errors = errors + 1; $display("FAIL: acknowledge after %0d extra clocks, want 0 (the first clock after the strobe)", lat); end
   end
   // 2. writes are acknowledged and ignored
   access(22'o17773010, 1, v);
   access(22'o17773012, 1, v);
   access(22'o17773010, 0, v);
   if (v !== ref[4]) begin errors = errors + 1; $display("FAIL: a write changed the ROM: %04x, want %04x", v, ref[4]); end
   access(22'o17773012, 0, v);
   if (v !== ref[5]) begin errors = errors + 1; $display("FAIL: a write changed the ROM: %04x, want %04x", v, ref[5]); end
   // 3. no strobe, no acknowledge
   @(posedge clk); #1; adr = 22'o17773000; cyc = 1; stb = 0;
   repeat (6) begin @(posedge clk); #1; if (ack) begin errors = errors + 1; $display("FAIL: acknowledge without a strobe"); end end
   cyc = 0;
   if (ref[0] === 16'hxxxx) begin errors = errors + 1; $display("FAIL: the image was not read"); end
   if (errors == 0) $display("PASS"); else $display("FAIL: %0d errors", errors);
   $finish;
end
initial begin #2000000; $display("FAIL: watchdog"); $finish; end
endmodule
