// SPDX-License-Identifier: MIT
//
// Lock-step comparison of wb_vic against the original wbc_vic (cpu11 wbc_lib)
// for N=2 and N=5 with constrained-random stimulus: interrupt requests come and
// go, the CPU side starts vector cycles (addressed and unaddressed) and holds
// them until acknowledged or, sometimes, abandons them. All outputs are compared
// every clock with !==.
//
`timescale 1ns / 1ps
module wb_vic_tb;

reg clk = 0, rst = 1;
always #5 clk = ~clk;

reg         stb = 0, una = 0;
reg  [15:0] rsel = 0;

localparam N1 = 2, N2 = 5;
reg  [N1*16-1:0] ivec1;
reg  [N2*16-1:0] ivec2;
reg  [N1-1:0] ireq1 = 0;
reg  [N2-1:0] ireq2 = 0;

wire [7:4]  irq_n1, irq_r1, irq_n2, irq_r2;
wire [15:0] dat_n1, dat_r1, dat_n2, dat_r2;
wire        ack_n1, ack_r1, ack_n2, ack_r2;
wire [N1-1:0] iack_n1, iack_r1;
wire [N2-1:0] iack_n2, iack_r2;

wb_vic #(.N(N1)) dut1 (.wb_clk_i(clk), .wb_rst_i(rst), .wb_irq_o(irq_n1), .wb_dat_o(dat_n1),
   .wb_stb_i(stb), .wb_ack_o(ack_n1), .wb_una_i(una), .rsel(rsel), .ivec(ivec1),
   .ireq(ireq1), .iack(iack_n1));
wbc_vic #(.N(N1)) ref1 (.wb_clk_i(clk), .wb_rst_i(rst), .wb_irq_o(irq_r1), .wb_dat_o(dat_r1),
   .wb_stb_i(stb), .wb_ack_o(ack_r1), .wb_una_i(una), .rsel(rsel), .ivec(ivec1),
   .ireq(ireq1), .iack(iack_r1));
wb_vic #(.N(N2)) dut2 (.wb_clk_i(clk), .wb_rst_i(rst), .wb_irq_o(irq_n2), .wb_dat_o(dat_n2),
   .wb_stb_i(stb), .wb_ack_o(ack_n2), .wb_una_i(una), .rsel(rsel), .ivec(ivec2),
   .ireq(ireq2), .iack(iack_n2));
wbc_vic #(.N(N2)) ref2 (.wb_clk_i(clk), .wb_rst_i(rst), .wb_irq_o(irq_r2), .wb_dat_o(dat_r2),
   .wb_stb_i(stb), .wb_ack_o(ack_r2), .wb_una_i(una), .rsel(rsel), .ivec(ivec2),
   .ireq(ireq2), .iack(iack_r2));

wire [N1+N2+16+16+2+8-1:0] o_n = {irq_n1, dat_n1, ack_n1, iack_n1, irq_n2, dat_n2, ack_n2, iack_n2};
wire [N1+N2+16+16+2+8-1:0] o_r = {irq_r1, dat_r1, ack_r1, iack_r1, irq_r2, dat_r2, ack_r2, iack_r2};

integer errors = 0, checks = 0, acks = 0, unacks = 0, iacks = 0, irqs = 0, drops = 0;
integer seed = 32'h11C0;
integer i, r;

function [15:0] mkvec(input integer prio, input integer val);
begin
   mkvec = 16'h0000;
   mkvec[14:12] = prio;
   mkvec[11:0]  = val;
end
endfunction
reg [31:0] seen_vec;          // vectors seen on dat (distinct values, rough)

always @(posedge clk)
begin
   checks = checks + 1;
   if (o_n !== o_r)
   begin
      errors = errors + 1;
      if (errors < 10) $display("MISMATCH t=%0t new=%h ref=%h", $time, o_n, o_r);
   end
   if (ack_n1 === 1'b1 && una) unacks = unacks + 1;
   if (ack_n1 === 1'b1 && !una) acks = acks + 1;
   if (|iack_n1 === 1'b1) iacks = iacks + 1;
   if (|iack_n2 === 1'b1) iacks = iacks + 1;
   if (|irq_n2 === 1'b1) irqs = irqs + 1;
end

// stimulus, changes shortly after the rising edge
always @(posedge clk)
begin
   #1;
   r = $random(seed);
   if (rst)
      stb <= 1'b0;
   else
   begin
      // CPU side: hold a started cycle until acknowledged, abandon it rarely
      if (stb)
      begin
         if (ack_n1 === 1'b1) stb <= 1'b0;
         else if ((r & 255) == 7) begin stb <= 1'b0; drops = drops + 1; end
      end
      else
      begin
         if ((r & 7) == 0)
         begin
            stb  <= 1'b1;
            una  <= (r[11:8] == 0);
            rsel <= $random(seed);
         end
      end
   end
   // devices: raise requests at random, drop them when acknowledged
   for (i = 0; i < N1; i = i + 1)
      if (iack_n1[i]) ireq1[i] <= 1'b0;
      else if ($random(seed) % 16 == 0) ireq1[i] <= 1'b1;
      else if ($random(seed) % 64 == 0) ireq1[i] <= 1'b0;
   for (i = 0; i < N2; i = i + 1)
      if (iack_n2[i]) ireq2[i] <= 1'b0;
      else if ($random(seed) % 24 == 0) ireq2[i] <= 1'b1;
      else if ($random(seed) % 64 == 0) ireq2[i] <= 1'b0;
end

initial
begin
   for (i = 0; i < N1; i = i + 1) ivec1[i*16 +: 16] = mkvec(4 + (i % 4), 12'o060 + 4*i);
   for (i = 0; i < N2; i = i + 1) ivec2[i*16 +: 16] = mkvec(4 + ((i*3) % 4), 12'o100 + 4*i);
   ivec2[2*16 +: 16] = mkvec(7, 12'o300);        // top priority
   repeat (5) @(posedge clk);
   rst <= 1'b0;
   repeat (4) begin
      repeat (60000) @(posedge clk);
      rst <= 1'b1; repeat (3) @(posedge clk); rst <= 1'b0;   // reset in the middle
      // re-randomise the priorities
      for (i = 0; i < N1; i = i + 1) ivec1[i*16 +: 16] = mkvec(4 + ($random(seed) & 3), 12'o060 + 4*i);
      for (i = 0; i < N2; i = i + 1) ivec2[i*16 +: 16] = mkvec(3 + ($random(seed) & 3) + 1, 12'o100 + 4*i);
   end
   $display("checks=%0d errors=%0d acks=%0d una_acks=%0d iacks=%0d irq_clocks=%0d drops=%0d",
            checks, errors, acks, unacks, iacks, irqs, drops);
   if (errors == 0 && acks > 100 && unacks > 10 && iacks > 100 && irqs > 1000 && drops > 10)
      $display("PASS");
   else
      $display("FAIL");
   $finish;
end
endmodule
