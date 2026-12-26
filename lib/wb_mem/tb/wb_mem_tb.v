// SPDX-License-Identifier: MIT
`timescale 1ns / 1ps
//
// wb_mem_tb - wb_mem against a behavioural model: random reads and writes with random byte enables, a Wishbone
// master that holds CYC/STB until ACK. The same test runs for both implementations of wb_mem (the default one and
// WB_MEM_BYTE_LANES, targets sim and sim_byte_lanes of wb_mem.core). The image (wb_mem_tb.mem) is checked by reading
// every word once before the random traffic.
//
module wb_mem_tb;
localparam AW = 8;                      // 256 words
localparam N  = 20000;                  // random operations

reg         clk = 0;
reg  [AW:0] adr = 0;                    // byte address: [AW:1] is the word
reg  [15:0] dat = 0;
reg         cyc = 0, stb = 0, we = 0;
reg  [1:0]  sel = 2'b11;
wire [15:0] q;
wire        ack;

wb_mem #(.ADDR_W(AW+1), .ADDR_WIDTH(AW), .MEMF("wb_mem_tb.mem")) dut (
   .wb_clk_i(clk), .wb_adr_i(adr), .wb_dat_i(dat), .wb_dat_o(q),
   .wb_cyc_i(cyc), .wb_we_i(we), .wb_sel_i(sel), .wb_stb_i(stb), .wb_ack_o(ack));

always #5 clk = ~clk;

reg [15:0] model [0:(2**AW)-1];
integer errors = 0, checks = 0, i, n;
reg [31:0] seed = 32'h1234_5678;

function [31:0] rnd(input [31:0] s);    // xorshift32
   reg [31:0] x;
   begin
      x = s;
      x = x ^ (x << 13);
      x = x ^ (x >> 17);
      x = x ^ (x << 5);
      rnd = x;
   end
endfunction

// one Wishbone cycle: drive after the clock edge, wait for ACK, sample at the edge of the ACK
task bus(input [AW-1:0] a, input w, input [1:0] s, input [15:0] d, output [15:0] r);
   begin
      @(negedge clk);
      adr = {a, 1'b0}; we = w; sel = s; dat = d; cyc = 1; stb = 1;
      @(posedge clk);
      while (!ack) @(posedge clk);
      r = q;
      @(negedge clk);
      cyc = 0; stb = 0; we = 0;
   end
endtask

reg [15:0] r, exp;
reg [AW-1:0] a;
reg [1:0]  s;
reg        w;
reg [15:0] d;

initial
begin
   for (i = 0; i < 2**AW; i = i + 1) model[i] = 16'h0000;
   $readmemh("wb_mem_tb.mem", model, 0, 2**AW-1);
   repeat (3) @(posedge clk);

   for (i = 0; i < 2**AW; i = i + 1)               // the image
   begin
      bus(i[AW-1:0], 1'b0, 2'b11, 16'h0000, r);
      checks = checks + 1;
      if (r !== model[i]) begin errors = errors + 1; $display("ERROR image word %0d: %h, expected %h", i, r, model[i]); end
   end

   for (n = 0; n < N; n = n + 1)                    // random traffic, 3 writes in 5
   begin
      seed = rnd(seed); a = seed[AW-1:0] ^ seed[15:8];
      seed = rnd(seed); w = (seed[3:0] % 5) < 3; s = seed[5:4]; d = seed[31:16];
      if (w && s == 2'b00) s = 2'b01;
      exp = model[a];                               // a read returns the content before this cycle's write
      bus(a, w, s, d, r);
      if (w)
      begin
         if (s[0]) model[a][7:0]  = d[7:0];
         if (s[1]) model[a][15:8] = d[15:8];
      end
      else
      begin
         checks = checks + 1;
         if (r !== exp) begin errors = errors + 1; if (errors < 10) $display("ERROR read %h: %h, expected %h", a, r, exp); end
      end
   end

   for (i = 0; i < 2**AW; i = i + 1)                // the final content
   begin
      bus(i[AW-1:0], 1'b0, 2'b11, 16'h0000, r);
      checks = checks + 1;
      if (r !== model[i]) begin errors = errors + 1; if (errors < 10) $display("ERROR final word %0d: %h, expected %h", i, r, model[i]); end
   end

   if (errors == 0) $display("PASS: %0d checks, 0 errors", checks);
   else             $display("FAIL: %0d checks, %0d errors", checks, errors);
   $finish;
end

initial begin #50000000; $display("FAIL: timeout"); $finish; end
endmodule
