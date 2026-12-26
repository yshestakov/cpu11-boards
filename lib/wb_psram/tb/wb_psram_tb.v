// SPDX-License-Identifier: MIT
//
// Test bench of wb_psram: the whole chain (cache, psram_hb, psram_io_gw with models of the Gowin DDR primitives) against hyperram_x8, a model written from the
// datasheet of the W955D8MBYA. The SoC runs on the clock of the controller (31.5 MHz), clk_p is clk shifted by a quarter of a period.
//
//  1. ready_o goes high after the initialisation: ID0 'h005F read, CR0 'h8FEF in the memory, the image (37 words, not a multiple of the line) is in the array
//  2. 16-bit and byte writes and reads at random addresses of a small window (the cache has 8 lines: many evictions) and of the whole 4 MB, every read is compared
//     with a model; the memory model finds no violation of the datasheet timing (tCSM, tRWR, tVCS, CK idle level, CA complete)
//  3. a request dropped by the master before the answer is not answered and a dropped write is not done
//  4. no request is acknowledged before ready_o
//
`timescale 1ns / 1ps

module wb_psram_tb;

localparam ADDR_W = 22;
reg clk = 1'b0;
always #15.873 clk = ~clk;                         // 31.5 MHz
wire clk_p;
assign #7.9365 clk_p = clk;

reg               rst = 1'b1;
reg  [ADDR_W-1:0] adr = 0;
reg  [15:0]       dat = 0;
wire [15:0]       dat_o;
reg               cyc = 1'b0, stb = 1'b0, we = 1'b0;
reg  [1:0]        sel = 2'b11;
wire              ack, ready;

wire        phy_reset_n, cs_n, ck_en, dq_oe, rwds_a, rwds_b, rwds_oe;
wire [7:0]  dq_a, dq_b, cap_a, cap_b;
wire [15:0] id;
wire [15:0] lat_max; wire [31:0] cnt_slow, cnt_hit, cnt_miss, cnt_evict;
wire [17:0] raw0;

wire [1:0]  O_ck, O_ck_n, O_cs_n, O_rst_n;
wire [1:0]  rwds;
wire [15:0] dq;

wb_psram #(.ADDR_W(ADDR_W), .MEMF("wb_psram_tb.mem"), .IMG_WORDS(37), .CACHE_AW(3), .CLK_MHZ(32)) dut (
   .wb_clk_i(clk), .rst_i(rst), .lock_i(1'b1),
   .adr_i(adr), .dat_i(dat), .dat_o(dat_o), .cyc_i(cyc), .stb_i(stb), .we_i(we), .sel_i(sel), .ack_o(ack), .ready_o(ready),
   .phy_reset_n(phy_reset_n), .cs_n(cs_n), .ck_en(ck_en), .dq_a(dq_a), .dq_b(dq_b), .dq_oe(dq_oe), .rwds_a(rwds_a), .rwds_b(rwds_b), .rwds_oe(rwds_oe),
   .cap_a(cap_a), .cap_b(cap_b), .id_o(id),
   .lat_max(lat_max), .cnt_slow(cnt_slow), .cnt_hit(cnt_hit), .cnt_miss(cnt_miss), .cnt_evict(cnt_evict));

psram_io_gw io (.clk(clk), .clk_p(clk_p), .phy_reset_n(phy_reset_n),
   .cs_n(cs_n), .ck_en(ck_en), .dq_a(dq_a), .dq_b(dq_b), .dq_oe(dq_oe), .rwds_a(rwds_a), .rwds_b(rwds_b), .rwds_oe(rwds_oe),
   .cap_a(cap_a), .cap_b(cap_b), .raw0(raw0),
   .O_psram_ck(O_ck), .O_psram_ck_n(O_ck_n), .IO_psram_rwds(rwds), .IO_psram_dq(dq), .O_psram_reset_n(O_rst_n), .O_psram_cs_n(O_cs_n));

hyperram_x8 mem0 (.ck(O_ck[0]), .ck_n(O_ck_n[0]), .cs_n(O_cs_n[0]), .reset_n(O_rst_n[0]), .rwds(rwds[0]), .dq(dq[7:0]));

integer errors = 0;
integer nacc = 0;

// ---- bus ----------------------------------------------------------------------------------------------------------------------------------
reg early_ack;
always @(posedge clk) if (!ready && ack) early_ack <= 1'b1;
initial early_ack = 1'b0;

task bus(input w, input [ADDR_W-1:0] a, input [15:0] d, input [1:0] s, output [15:0] q);
   integer n;
begin
   @(posedge clk); #1;
   adr = a; dat = d; we = w; sel = s; cyc = 1'b1; stb = 1'b1;
   n = 0;
   @(posedge clk);
   while (!ack && n < 2000) begin @(posedge clk); n = n + 1; end
   if (!ack) begin errors = errors + 1; $display("%0t ERROR timeout at %h", $time, a); end
   q = dat_o;
   #1; cyc = 1'b0; stb = 1'b0; we = 1'b0;
   nacc = nacc + 1;
end
endtask

// ---- the reference --------------------------------------------------------------------------------------------------------------------------
localparam NW = 4096;                               // words of the window
reg [15:0] ref_w [0:NW-1];
reg        known [0:NW-1];
reg [15:0] far_ref [0:15];
integer    i, j, r;
reg [15:0] q, v;
reg [1:0]  s;
reg [21:0] a;
reg [31:0] seed = 32'h1badcafe;
function [31:0] rnd(input dummy);
begin
   seed = seed * 32'd1664525 + 32'd1013904223;
   rnd = seed >> 8;
end
endfunction

task wr_ref(input integer idx, input [15:0] d, input [1:0] s2);
begin
   if (!known[idx]) begin ref_w[idx] = 16'h0000; end
   if (s2[0]) ref_w[idx][7:0]  = d[7:0];
   if (s2[1]) ref_w[idx][15:8] = d[15:8];
   known[idx] = known[idx] | (&s2);
end
endtask

initial
begin
   for (i = 0; i < NW; i = i + 1) begin ref_w[i] = 16'h0; known[i] = 1'b0; end
   for (i = 0; i < 37; i = i + 1) begin ref_w[i] = 16'h1000 + i * 16'h0111; known[i] = 1'b1; end
   repeat (10) @(posedge clk);
   rst = 1'b0;
   // 4. nothing is acknowledged before ready
   cyc = 1'b1; stb = 1'b1; adr = 0; we = 1'b0; sel = 2'b11;
   wait (ready);
   @(posedge clk); #1; cyc = 1'b0; stb = 1'b0;
   $display("%0t ready, id %h, CR0 %h", $time, id, mem0.cr0);
   if (id !== 16'h005F) begin errors = errors + 1; $display("ERROR id %h", id); end
   if (mem0.cr0 !== 16'h8FEF) begin errors = errors + 1; $display("ERROR CR0 %h", mem0.cr0); end

   // 1. the image
   for (i = 0; i < 37; i = i + 1)
   begin
      bus(1'b0, i * 2, 0, 2'b11, q);
      if (q !== 16'h1000 + i * 16'h0111) begin errors = errors + 1; $display("ERROR image word %0d: %h", i, q); end
   end

   // 2. random accesses in the window (byte address < 2 * NW): reads of known words are compared; writes of 16 bits and of bytes
   for (r = 0; r < 3000; r = r + 1)
   begin
      j = rnd(0) % NW;
      s = (rnd(0) % 4 == 0) ? (rnd(0) % 2 ? 2'b01 : 2'b10) : 2'b11;
      v = rnd(0);
      if (rnd(0) % 5 < 2)
      begin
         bus(1'b1, j * 2, v, s, q);
         wr_ref(j, v, s);
      end
      else
      begin
         bus(1'b0, j * 2, 0, 2'b11, q);
         if (known[j] && q !== ref_w[j]) begin errors = errors + 1; $display("ERROR read %h: %h, expected %h", j * 2, q, ref_w[j]); end
         if (!known[j]) begin ref_w[j] = q; end
      end
   end
   // sweeps: write all, read all
   for (j = 0; j < NW; j = j + 1) begin v = rnd(0); bus(1'b1, j * 2, v, 2'b11, q); wr_ref(j, v, 2'b11); end
   for (j = 0; j < NW; j = j + 1)
   begin
      bus(1'b0, j * 2, 0, 2'b11, q);
      if (q !== ref_w[j]) begin errors = errors + 1; $display("ERROR sweep %h: %h, expected %h", j * 2, q, ref_w[j]); end
   end
   // the whole 4 MB: the first and the last words and powers of two
   for (j = 0; j < 16; j = j + 1)
   begin
      a = (j == 15) ? 22'h3FFFFE : (22'h1 << (j + 7)) & 22'h3FFFFE;
      far_ref[j] = rnd(0);
      bus(1'b1, a, far_ref[j], 2'b11, q);
   end
   for (j = 0; j < NW; j = j + 1) bus(1'b0, j * 2, 0, 2'b11, q);          // push the far lines out of the cache
   for (j = 0; j < 16; j = j + 1)
   begin
      a = (j == 15) ? 22'h3FFFFE : (22'h1 << (j + 7)) & 22'h3FFFFE;
      bus(1'b0, a, 0, 2'b11, q);
      if (q !== far_ref[j] && !(j < 15 && ((22'h1 << (j + 7)) & 22'h3FFFFE) < 22'h2000 && 0)) begin errors = errors + 1; $display("ERROR far %h: %h, expected %h", a, q, far_ref[j]); end
   end

   // 3. a request dropped before the answer: a miss in the middle, then a write dropped after 2 clocks
   a = 22'h200000 + 22'h40;                                                 // not in the window, a miss
   @(posedge clk); #1; adr = a; we = 1'b0; sel = 2'b11; cyc = 1'b1; stb = 1'b1;
   repeat (3) @(posedge clk);
   #1; cyc = 1'b0; stb = 1'b0;
   repeat (60) begin @(posedge clk); if (ack) begin errors = errors + 1; $display("ERROR ack after the request was dropped"); end end
   a = 22'h1F0010;
   @(posedge clk); #1; adr = a; dat = 16'hDEAD; we = 1'b1; sel = 2'b11; cyc = 1'b1; stb = 1'b1;
   repeat (2) @(posedge clk);
   #1; cyc = 1'b0; stb = 1'b0; we = 1'b0;
   repeat (60) @(posedge clk);
   bus(1'b0, a, 0, 2'b11, q);
   if (q === 16'hDEAD) begin errors = errors + 1; $display("ERROR the dropped write was done"); end
   bus(1'b1, a, 16'hBEEF, 2'b11, q);
   bus(1'b0, a, 0, 2'b11, q);
   if (q !== 16'hBEEF) begin errors = errors + 1; $display("ERROR write after the drop: %h", q); end

   repeat (200) @(posedge clk);
   errors = errors + mem0.nerr;
   if (early_ack) begin errors = errors + 1; $display("ERROR acknowledge before ready_o"); end
   if (cnt_miss == 0 || cnt_evict == 0) begin errors = errors + 1; $display("ERROR cache not exercised: miss %0d evict %0d", cnt_miss, cnt_evict); end
   $display("accesses %0d, hits %0d, misses %0d, evictions %0d, max latency %0d clocks, memory model violations %0d", nacc, cnt_hit, cnt_miss, cnt_evict, lat_max, mem0.nerr);
   if (errors == 0) $display("PASS"); else $display("FAIL: %0d errors", errors);
   $finish;
end

initial begin #200000000; $display("FAIL: timeout"); $finish; end

endmodule
