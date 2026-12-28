// SPDX-License-Identifier: MIT
//
// wb_arb_tb - the arbiter wb_arb (CPU = master 0 with priority, the copy engine = master 1) against random masters and a slave with random latency
//
// Master 0: single accesses and read-modify-write cycles (cyc held high with stb low between the two accesses), a random gap between cycles (0 = cyc stays high
// from one access to the next). Master 1: two writes in a row with cyc and stb held high, as the engine does, then a gap. The slave acknowledges with a registered ack
// after a random latency. Addresses carry the master in bit 21: the slave checks that the acknowledge goes to the master of the request it answers.
// Checked: the bus carries what the owner drives; an ack only to the owner; master 1 never gets the bus while master 0 has a cycle open (a read-modify-write is not split);
// the wait of master 0 for the grant is at most one slave cycle + 3 clocks; master 1 progresses when master 0 leaves a gap of one clock or more.
// Prints a table (gap, slave latency: cycles of both masters, longest waits); ends with PASS or FAIL.
//
`timescale 1ns/1ps
module wb_arb_tb;
reg clk = 0, rst = 1;
always #10 clk = ~clk;

reg  [21:0] a0 = 0, a1 = 22'h200000;
reg  [15:0] d0 = 0, d1 = 0;
reg         c0 = 0, s0 = 0, w0 = 0, c1 = 0, s1 = 0;
wire        k0, k1, gnt;
wire [21:0] ba;
wire [15:0] bd;
wire        bc, bs, bw;
wire  [1:0] bl;
reg         bk = 0;

wb_arb #(.ADDR_W(22)) dut
(
   .clk(clk), .rst(rst),
   .m0_adr_i(a0), .m0_dat_i(d0), .m0_cyc_i(c0), .m0_stb_i(s0), .m0_we_i(w0), .m0_sel_i(2'b11), .m0_ack_o(k0),
   .m1_adr_i(a1), .m1_dat_i(d1), .m1_cyc_i(c1), .m1_stb_i(s1), .m1_we_i(1'b1), .m1_sel_i(2'b01), .m1_ack_o(k1), .m1_gnt_o(gnt),
   .bus_adr_o(ba), .bus_dat_o(bd), .bus_cyc_o(bc), .bus_stb_o(bs), .bus_we_o(bw), .bus_sel_o(bl), .bus_ack_i(bk)
);

integer seed = 32'h0BADCAFE;
function integer rnd(input integer n);
begin seed = seed * 1103515245 + 12345; rnd = ((seed >> 8) & 32'h00FF_FFFF) % n; end
endfunction

integer gap = 0, lat = 0;                // modes
integer errors = 0;
integer n0 = 0, n1 = 0, w0max = 0, w1max = 0;

// the slave: a registered ack after 0 .. lat clocks; one ack per request (the request is seen again after the ack: the ack clock is ignored)
reg        busy = 0;
integer    left = 0;
always @(posedge clk) begin
   bk <= 1'b0;
   if (bc && bs) begin
      if (!busy && !bk) begin busy <= 1; left <= (lat == 0) ? 0 : rnd(lat + 1); end
      else if (busy) begin if (left == 0) begin bk <= 1; busy <= 0; end else left <= left - 1; end
   end else busy <= 0;
end

// the owner of the bus as the testbench sees it: bit 21 of the address of the request the slave answers
reg        own1_seen;
always @(posedge clk) if (!rst) begin
   own1_seen = ba[21];
   if (bk) begin
      if (k0 !== !ba[21] || k1 !== ba[21]) begin $display("FAIL: ack k0=%b k1=%b for the address %o", k0, k1, ba); errors = errors + 1; end
   end
   // the bus shows what the owner drives
   if (gnt) begin if (ba !== a1 || bc !== c1 || bs !== s1 || bd !== d1 || bw !== 1'b1 || bl !== 2'b01) begin $display("FAIL: the bus differs from master 1 while it owns it"); errors = errors + 1; end end
   else     begin if (ba !== a0 || bc !== c0 || bs !== s0 || bd !== d0 || bw !== w0 || bl !== 2'b11) begin $display("FAIL: the bus differs from master 0"); errors = errors + 1; end end
end

// master 1 must not get the bus in the clock after master 0 had a cycle open
reg c0_q = 0, gnt_q = 0;
always @(posedge clk) begin
   if (!rst && gnt && !gnt_q && c0_q) begin $display("FAIL: master 1 got the bus while master 0 had a cycle open (a read-modify-write is split)"); errors = errors + 1; end
   c0_q <= c0; gnt_q <= gnt;
end

// master 0
task cpu_cycle;
integer t, kind;
begin
   kind = rnd(3);                                   // 0, 1: single access, 2: read-modify-write
   a0 <= rnd(1000) * 2; w0 <= (kind == 1); d0 <= rnd(65536);
   @(posedge clk);
   c0 <= 1; s0 <= 1; t = 0;
   @(posedge clk);
   while (!k0) begin @(posedge clk); t = t + 1; end
   s0 <= 0; n0 = n0 + 1; if (t > w0max) w0max = t;
   if (kind == 2) begin
      repeat (1 + rnd(3)) @(posedge clk);          // cyc stays high, stb low
      w0 <= 1; s0 <= 1; t = 0;
      @(posedge clk);
      while (!k0) begin @(posedge clk); t = t + 1; end
      s0 <= 0; n0 = n0 + 1;
   end
   if (gap == 0 && rnd(4) != 0) begin c0 <= 1; end else c0 <= 0;     // gap 0: the next cycle follows with cyc still high (mostly)
   repeat (gap) @(posedge clk);
   c0 <= 0;
end
endtask

// master 1: two writes with cyc held high, then a gap
task eng_cycle;
integer t;
begin
   a1 <= 22'h200000 + rnd(1000) * 2; d1 <= rnd(65536);
   @(posedge clk);
   c1 <= 1; s1 <= 1; t = 0;
   @(posedge clk);
   while (!k1) begin @(posedge clk); t = t + 1; end
   if (t > w1max) w1max = t; n1 = n1 + 1;
   a1 <= a1 + 2; d1 <= rnd(65536);                  // the second write, cyc and stb stay high
   @(posedge clk);
   t = 0;
   while (!k1) begin @(posedge clk); t = t + 1; end
   if (t > w1max) w1max = t; n1 = n1 + 1;
   c1 <= 0; s1 <= 0;
   repeat (rnd(4)) @(posedge clk);
end
endtask

// the wait of master 0 for the bus: from stb to the first clock the bus carries its request (the slave latency is not part of it)
integer wait0 = 0, wait0max = 0;
always @(posedge clk) begin
   if (s0 && !(bs && !gnt)) begin wait0 = wait0 + 1; if (wait0 > wait0max) wait0max = wait0; end
   else wait0 = 0;
end

reg stop = 1;
integer g, l, i;
reg [31:0] r0, r1;
initial begin : main
   integer total0, total1;
   repeat (4) @(posedge clk);
   rst <= 0;
   $display("gap lat | cpu cycles  eng cycles | longest eng wait  longest cpu grant wait (clocks)");
   for (l = 0; l < 3; l = l + 1) begin
      for (g = 0; g < 5; g = g + 1) begin
         gap = (g == 0) ? 0 : (g == 1) ? 1 : (g == 2) ? 2 : (g == 3) ? 5 : 20;
         lat = (l == 0) ? 0 : (l == 1) ? 3 : 20;
         n0 = 0; n1 = 0; w1max = 0; wait0max = 0;
         stop = 0;
         fork
            begin while (!stop) cpu_cycle; end
            begin while (!stop) eng_cycle; end
            begin repeat (30000) @(posedge clk); stop = 1; end
         join
         $display("%3d %3d | %9d  %10d | %10d  %10d", gap, lat, n0, n1, w1max, wait0max);
         if (wait0max > lat + 4 + 1) begin $display("FAIL: master 0 waited %0d clocks for the grant (limit %0d)", wait0max, lat + 5); errors = errors + 1; end
         if (n0 < 100) begin $display("FAIL: master 0 made only %0d cycles", n0); errors = errors + 1; end
         if (gap >= 1 && n1 < 100) begin $display("FAIL: master 1 starved (%0d cycles) with a gap of %0d", n1, gap); errors = errors + 1; end
         c0 <= 0; s0 <= 0; c1 <= 0; s1 <= 0; repeat (40) @(posedge clk);
      end
   end
   if (errors == 0) $display("PASS"); else $display("FAIL: %0d errors", errors);
   $finish;
end
initial begin #60000000; $display("FAIL: timeout"); $finish; end
endmodule
