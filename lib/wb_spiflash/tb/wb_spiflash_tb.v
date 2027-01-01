// SPDX-License-Identifier: MIT
// wb_spiflash_tb - the read-only flash reader against a model of a serial NOR flash (JEDEC ID 9F, status 05, READ 03), run through the Wishbone registers like a CPU.
// The model logs the opcode of every command and FAILs on any opcode other than 9F, 05, 03 (the module must not be able to send a write, erase or power-down opcode).
// Cases: ID, status, READ at several addresses and counts (1 .. 16 bytes), register readback, CTL = 0 and writes while BUSY (no effect), idle levels of CS_N / SCK,
// the gap between two operations, a reset in the middle of an operation, 60 random READs. Ends with the counters that prove it was not vacuous.
`timescale 1ns/1ps
module wb_spiflash_tb;
localparam CLKDIV = 4;
reg clk = 0, rst = 1;
always #22.2 clk = ~clk;                       // 22.5 MHz

reg  [21:0] adr; reg [15:0] dati; wire [15:0] dato; reg cyc, stb, we; reg [1:0] sel; wire ack;
wire sf_clk, sf_cs_n, sf_mosi; reg sf_miso;

wb_spiflash #(.CLKDIV(CLKDIV)) dut (.wb_clk_i(clk), .wb_rst_i(rst), .wb_adr_i(adr), .wb_dat_i(dati), .wb_dat_o(dato), .wb_cyc_i(cyc), .wb_stb_i(stb),
   .wb_we_i(we), .wb_sel_i(sel), .wb_ack_o(ack), .sf_clk_o(sf_clk), .sf_cs_n_o(sf_cs_n), .sf_mosi_o(sf_mosi), .sf_miso_i(sf_miso));

integer errors = 0;
integer nops = 0, nbadop = 0, nbits = 0, ncs = 0;

// the flash model: the content is a function of the address
function [7:0] fmem(input [23:0] a); fmem = (a * 8'd37) ^ a[15:8] ^ 8'h5A; endfunction
reg [7:0]  opc;
reg [31:0] sh;
integer    nb;                                 // bits received in this command
reg [23:0] raddr;
reg [7:0]  tosend;
integer    dout;                               // data bits sent
reg        in_cmd;
time       t_cs_hi;                            // when CS_N last went high
time       gap_min = 1000000;
time       t_cs_lo, t_sck_fall;
reg        first_rise;
integer    nsetup = 0, nhold = 0;
reg        ign_hold = 0;                        // set around the reset in the middle of an operation (CS_N is released at once)

always @(negedge sf_cs_n)
begin
   in_cmd = 1; nb = 0; sh = 0; dout = 0; ncs = ncs + 1; sf_miso <= 1'b0; t_cs_lo = $time; first_rise = 1;
   if (t_cs_hi != 0 && ($time - t_cs_hi) < gap_min) gap_min = $time - t_cs_hi;
end
always @(posedge sf_cs_n)
begin
   in_cmd = 0; t_cs_hi = $time; sf_miso <= 1'b0; nhold = nhold + 1;
   if (!ign_hold && ($time - t_sck_fall) < (CLKDIV - 1) * 44) begin $display("FAIL: CS_N rises %0t after the last SCK fall (hold)", $time - t_sck_fall); errors = errors + 1; end
end

always @(posedge sf_clk) if (!sf_cs_n)
begin
   nbits = nbits + 1;
   if (first_rise) begin first_rise = 0; nsetup = nsetup + 1; if (($time - t_cs_lo) < (CLKDIV - 1) * 44) begin $display("FAIL: first SCK rise %0t after CS_N fell (setup)", $time - t_cs_lo); errors = errors + 1; end end
   if (nb < 8) begin
      sh = {sh[30:0], sf_mosi}; nb = nb + 1;
      if (nb == 8) begin
         opc = sh[7:0]; nops = nops + 1;
         if (opc !== 8'h9F && opc !== 8'h05 && opc !== 8'h03) begin nbadop = nbadop + 1; $display("FAIL: opcode %h reached MOSI", opc); errors = errors + 1; end
         sh = 0;
      end
   end
   else if (opc == 8'h03 && nb < 32) begin sh = {sh[30:0], sf_mosi}; nb = nb + 1; if (nb == 32) raddr = sh[23:0]; end
   else nb = nb + 1;
end
// the model drives MISO after the falling edge of SCK (3 ns later: the sampling must not be early by a whole half period)
always @(negedge sf_clk) if (!sf_cs_n)
begin
   t_sck_fall = $time;
   if (opc == 8'h9F && nb >= 8) begin tosend = (dout < 8) ? 8'h85 : (dout < 16) ? 8'h60 : (dout < 24) ? 8'h16 : 8'hFF; end
   else if (opc == 8'h05 && nb >= 8) tosend = 8'h02;
   else if (opc == 8'h03 && nb >= 32) tosend = fmem(raddr + (dout / 8));
   else tosend = 8'hFF;
   if (nb >= ((opc == 8'h03) ? 32 : 8)) begin #3 sf_miso <= tosend[7 - (dout % 8)]; dout = dout + 1; end
end

task wr16(input [5:0] a, input [15:0] d);
begin
   @(posedge clk); #1 adr = a; dati = d; cyc = 1; stb = 1; we = 1; sel = 2'b11;
   @(posedge clk); while (!ack) @(posedge clk);
   #1 cyc = 0; stb = 0; we = 0;
end
endtask
reg [15:0] rd;
task rd16(input [5:0] a);
begin
   @(posedge clk); #1 adr = a; cyc = 1; stb = 1; we = 0; sel = 2'b11;
   @(posedge clk); while (!ack) @(posedge clk);
   #1 rd = dato; cyc = 0; stb = 0;
end
endtask
task waitdone;
integer n;
begin
   n = 0; rd = 1;
   while (rd[0] && n < 2000) begin rd16(6'h08); n = n + 1; end
   if (rd[0]) begin $display("FAIL: BUSY never fell"); errors = errors + 1; end
   if (!rd[1]) begin $display("FAIL: DONE not set"); errors = errors + 1; end
end
endtask
// one operation
task doop(input [1:0] op, input [23:0] a, input [3:0] c);
begin
   wr16(6'h00, a[15:0]); wr16(6'h02, {8'h0, a[23:16]}); wr16(6'h06, {12'h0, c}); wr16(6'h04, {14'h0, op});
   waitdone;
end
endtask
task chkbyte(input integer k, input [7:0] exp);
reg [15:0] w;
begin
   rd16(6'h20 + (k / 2) * 2); w = rd;
   if ((k % 2 ? w[15:8] : w[7:0]) !== exp) begin $display("FAIL: rx byte %0d = %h, expected %h", k, (k % 2 ? w[15:8] : w[7:0]), exp); errors = errors + 1; end
end
endtask

integer nseq = 0;                                  // bytes taken in the sequential mode
task sqget(input [23:0] a, input integer idx, input integer slow);
integer n;
begin
   n = 0; rd = 0;
   while (!rd[7] && n < 3000) begin rd16(6'h0A); n = n + 1; end
   if (!rd[7]) begin $display("FAIL: no byte ready at %0d", idx); errors = errors + 1; end
   if (slow) #(slow);                                // the byte waits: SCK must stop and keep it
   rd16(6'h0C);
   if (rd !== {8'h00, fmem(a + idx)}) begin $display("FAIL: stream byte %0d = %h, expected %h", idx, rd, fmem(a + idx)); errors = errors + 1; end
   nseq = nseq + 1;
end
endtask
integer k, r, ncnt;
time    gap_b2b;
reg [23:0] ra;
reg [3:0]  rc;
initial
begin
   cyc = 0; stb = 0; we = 0; sel = 0; adr = 0; dati = 0; sf_miso = 0; in_cmd = 0; t_cs_hi = 0; opc = 0; nb = 0; sh = 0; dout = 0; raddr = 0; tosend = 0;
   #200 rst = 0;
   #200;
   if (sf_cs_n !== 1'b1 || sf_clk !== 1'b0) begin $display("FAIL: idle levels cs_n %b sck %b", sf_cs_n, sf_clk); errors = errors + 1; end
   // 1 JEDEC ID: 3 bytes
   doop(2'd1, 24'h0, 4'd2);
   chkbyte(0, 8'h85); chkbyte(1, 8'h60); chkbyte(2, 8'h16);
   // 2 status
   doop(2'd2, 24'h0, 4'd0);
   chkbyte(0, 8'h02);
   // 3 READ, 16 bytes at 0, and at the top of a 4 MB flash
   doop(2'd3, 24'h000000, 4'd15);
   for (k = 0; k < 16; k = k + 1) chkbyte(k, fmem(24'h000000 + k));
   doop(2'd3, 24'h3FFFF0, 4'd15);
   for (k = 0; k < 16; k = k + 1) chkbyte(k, fmem(24'h3FFFF0 + k));
   doop(2'd3, 24'h123456, 4'd0);
   chkbyte(0, fmem(24'h123456));
   // 4 registers read back; ADRH keeps 8 bits
   wr16(6'h00, 16'hABCD); wr16(6'h02, 16'hFFFF); wr16(6'h06, 16'h00F7);
   rd16(6'h00); if (rd !== 16'hABCD) begin $display("FAIL: ADRL %h", rd); errors = errors + 1; end
   rd16(6'h02); if (rd !== 16'h00FF) begin $display("FAIL: ADRH %h", rd); errors = errors + 1; end
   rd16(6'h06); if (rd !== 16'h0007) begin $display("FAIL: CNT %h", rd); errors = errors + 1; end
   // 5 CTL = 0 starts nothing
   k = nops; wr16(6'h04, 16'h0000); #2000;
   if (nops !== k || sf_cs_n !== 1'b1) begin $display("FAIL: CTL = 0 started an operation"); errors = errors + 1; end
   // 6 writes while BUSY are ignored: the READ keeps its address and count
   wr16(6'h00, 16'h0100); wr16(6'h02, 16'h0001); wr16(6'h06, 16'h0003); wr16(6'h04, 16'h0003);
   wr16(6'h00, 16'h7777); wr16(6'h06, 16'h000F); wr16(6'h04, 16'h0001);    // all while BUSY
   waitdone;
   for (k = 0; k < 4; k = k + 1) chkbyte(k, fmem(24'h010100 + k));
   rd16(6'h00); if (rd !== 16'h0100) begin $display("FAIL: ADRL changed while BUSY %h", rd); errors = errors + 1; end
   // 7 a reset in the middle of an operation: CS_N high, SCK low, not BUSY
   wr16(6'h06, 16'h000F); wr16(6'h04, 16'h0003);
   #3000; ign_hold = 1; rst = 1; @(posedge clk); #1;
   if (sf_cs_n !== 1'b1 || sf_clk !== 1'b0) begin $display("FAIL: reset: cs_n %b sck %b", sf_cs_n, sf_clk); errors = errors + 1; end
   rst = 0; #500; ign_hold = 0;
   rd16(6'h08); if (rd[0]) begin $display("FAIL: BUSY after reset"); errors = errors + 1; end
   // 7b back to back: the next start is written as soon as BUSY falls; the CS_N high time is then the gap of the module itself
   wr16(6'h00, 16'h0200); wr16(6'h02, 16'h0000); wr16(6'h06, 16'h0001);
   for (k = 0; k < 6; k = k + 1)
   begin
      wr16(6'h04, 16'h0003);
      rd = 1; while (rd[0]) rd16(6'h08);
   end
   waitdone;
   gap_b2b = gap_min;
   // 7c the sequential mode: a stream with CS# low, bytes taken at different speeds, a stop with a byte unread, a restart
   wr16(6'h00, 16'hF0F0); wr16(6'h02, 16'h0012);
   wr16(6'h0A, 16'h0001);
   rd16(6'h08); if (!rd[0]) begin $display("FAIL: not BUSY in the stream"); errors = errors + 1; end
   rd16(6'h0A); if (!rd[0]) begin $display("FAIL: SQCTL bit 0 not set"); errors = errors + 1; end
   for (k = 0; k < 300; k = k + 1) sqget(24'h12F0F0, k, (k % 7 == 3) ? 5000 : (k % 11 == 5) ? 40000 : 0);
   // while the stream is active nothing else starts and the address does not change
   k = nops; wr16(6'h00, 16'h1111); wr16(6'h04, 16'h0001); wr16(6'h0A, 16'h0001);
   if (nops !== k) begin $display("FAIL: an operation started in the stream"); errors = errors + 1; end
   // the writes of INC of the status (the PC11 loader): 0x02 and 0x82 do not stop the stream, and a 0 does not either
   wr16(6'h0A, 16'h0002); wr16(6'h0A, 16'h0082); wr16(6'h0A, 16'h0000); wr16(6'h0A, 16'h0080);
   rd16(6'h0A); if (!rd[0]) begin $display("FAIL: the stream stopped by a write without bit 6 (%h)", rd); errors = errors + 1; end
   sqget(24'h12F0F0, 300, 0); sqget(24'h12F0F0, 301, 0);
   if (sf_cs_n !== 1'b0) begin $display("FAIL: CS_N high in the stream"); errors = errors + 1; end
   #6000;                                           // the next byte is waiting now
   rd16(6'h0A); if (!rd[7]) begin $display("FAIL: no byte waiting before the stop"); errors = errors + 1; end
   wr16(6'h0C, 16'h0055);                            // a write to SQD must not take the byte
   rd16(6'h0A); if (!rd[7]) begin $display("FAIL: a write to SQD took the byte"); errors = errors + 1; end
   wr16(6'h0A, 16'h0040);                            // stop with a byte waiting
   #3000;
   if (sf_cs_n !== 1'b1 || sf_clk !== 1'b0) begin $display("FAIL: stop: cs_n %b sck %b", sf_cs_n, sf_clk); errors = errors + 1; end
   rd16(6'h08); if (rd[0]) begin $display("FAIL: BUSY after the stop"); errors = errors + 1; end
   rd16(6'h0A); if (rd[0] || rd[7]) begin $display("FAIL: SQCTL after the stop %h", rd); errors = errors + 1; end
   // restart at another address: the first byte is the one of that address (no stale byte)
   wr16(6'h00, 16'h0000); wr16(6'h02, 16'h0001);
   wr16(6'h0A, 16'h0001);
   rd16(6'h0A); if (rd[7]) begin $display("FAIL: a stale byte after the restart"); errors = errors + 1; end
   for (k = 0; k < 40; k = k + 1) sqget(24'h010000, k, 0);
   wr16(6'h0A, 16'h0040); #3000;
   // an ordinary READ after the stream still works
   doop(2'd3, 24'h000040, 4'd3);
   for (k = 0; k < 4; k = k + 1) chkbyte(k, fmem(24'h000040 + k));
   // a stop with no stream does nothing
   k = ncs; wr16(6'h0A, 16'h0040); #2000;
   if (ncs !== k) begin $display("FAIL: a stop without a stream selected the chip"); errors = errors + 1; end
   // bit 0 together with bit 6 is a stop, not a start
   k = ncs; wr16(6'h0A, 16'h0041); #2000; rd16(6'h08);
   if (ncs !== k || rd[0]) begin $display("FAIL: a write of 41 started a stream"); errors = errors + 1; end
   // a stop in the middle of the first byte (right after the start)
   wr16(6'h00, 16'h0100); wr16(6'h02, 16'h0000); wr16(6'h0A, 16'h0001); #2500; wr16(6'h0A, 16'h0040); #3000;
   if (sf_cs_n !== 1'b1 || sf_clk !== 1'b0) begin $display("FAIL: early stop: cs_n %b sck %b", sf_cs_n, sf_clk); errors = errors + 1; end
   wr16(6'h0A, 16'h0001); sqget(24'h000100, 0, 0); sqget(24'h000100, 1, 0); wr16(6'h0A, 16'h0040); #3000;
   // 8 random READs
   for (r = 0; r < 60; r = r + 1)
   begin
      ra = {$random} & 24'h3FFFFF; rc = $random;
      doop(2'd3, ra, rc);
      for (k = 0; k <= rc; k = k + 1) chkbyte(k, fmem(ra + k));
   end
   doop(2'd1, 24'h0, 4'd2);
   chkbyte(2, 8'h16);
   // the counters: non-vacuous
   if (nseq < 340) begin $display("FAIL: only %0d stream bytes", nseq); errors = errors + 1; end
   if (nops < 65) begin $display("FAIL: only %0d commands reached the flash", nops); errors = errors + 1; end
   if (nbits < 3000) begin $display("FAIL: only %0d SCK clocks", nbits); errors = errors + 1; end
   if (nbadop !== 0) begin $display("FAIL: %0d bad opcodes", nbadop); errors = errors + 1; end
   if (nsetup < 65 || nhold < 65) begin $display("FAIL: setup/hold checks ran %0d / %0d times", nsetup, nhold); errors = errors + 1; end
   if (gap_min < 2 * CLKDIV * 44) begin $display("FAIL: CS_N high only %0t between two commands", gap_min); errors = errors + 1; end
   if (errors == 0) $display("PASS: wb_spiflash_tb, %0d commands, %0d SCK clocks, %0d chip selects, %0d stream bytes, shortest CS_N high %0t", nops, nbits, ncs, nseq, gap_min);
   else $display("FAIL: %0d errors", errors);
   $finish;
end
initial begin #200000000; $display("FAIL: timeout"); $finish; end
endmodule
