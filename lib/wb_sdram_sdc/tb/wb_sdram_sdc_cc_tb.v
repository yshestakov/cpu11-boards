// SPDX-License-Identifier: MIT
//
// Test bench of wb_sdram_sdc_cc (the cache in the clock of the SoC, any period, a line at a time into the clock of the controller) with sdram_ctrl and the Micron model
// of the 4M x 16 SDRAM of the DE0 (mt48lc4m16a2). Four units, each with its own SoC clock against the controller clock of 10 ns (100 MHz), periods that are not a ratio of it:
//   10.53 ns (95 MHz), 8.7 ns (115 MHz), 20 ns (50 MHz) and 7.3 ns (137 MHz), cache lines and burst lengths 32 x 8, 16 x 4, 32 x 8 and 16 x 8.
// Per unit:
//  1. ready_o goes high after the initialisation, the image (32 words) is in the SDRAM; no request is acknowledged before ready_o
//  2. 16-bit writes and reads at random addresses of the 4 MB window, byte writes, aborted requests (the bus timeout of a CPU), the data read back equals a model all through
//  3. back to back requests, a write then a read of the same word, requests of a line whose dirty victim was written, the run is long enough for several refresh cycles
// The test is not vacuous if evictions (dirty victims written) and misses happen in every unit: PASS needs them.
//
`timescale 1ns / 1ps

module wb_sdram_cc_unit #(
   parameter WIDE = 1,
   parameter NRND = 400,
   parameter PERNS = 10.0,                // the period of wb_clk, ns (only for the benchmark figures)
   parameter CAW  = 0,                    // log2 of the number of cache lines (0: no cache)
   parameter BLP  = 8,                    // burst length / words per line
   parameter PGAP = 12                    // clocks of the master between the accesses of the paced passes
)(
   input        wb_clk,                   // the clock of the SoC and of the cache: any period
   input        mem_clk,                  // the clock of the controller, 100 MHz
   input        dram_clk,                 // the clock of the chip, mem_clk 2 ns behind
   output reg   done,
   output reg [31:0] errors,
   output reg [15:0] lat,
   output reg [31:0] n_acc,
   output reg [31:0] sum_lat,
   output reg [31:0] n_over,
   output [31:0] c_hit,
   output [31:0] c_miss,
   output [31:0] c_evict,
   output reg [31:0] b_rd,                // benchmark: clocks of the master for 2048 sequential reads, the same words again, 2048 sequential writes
   output reg [31:0] b_rd2,
   output reg [31:0] b_wr
);
localparam ADDR_W = 22;

reg          rst = 1;
reg  [ADDR_W-1:0] adr;
reg  [15:0]  dat;
wire [15:0]  dat_o;
reg          cyc = 0, stb = 0, we = 0;
reg  [1:0]   sel = 2'b11;
wire         ack, ready;

wire [15:0]  lat_max;
wire [31:0]  cnt_slow;
wire         d_clk, d_cke, d_cs_n, d_cas_n, d_ras_n, d_we_n, d_ldqm, d_udqm, d_ba0, d_ba1;
wire [11:0]  d_addr;
wire [15:0]  d_dq;

// wb_clk is the clock of the cache and of the SoC, mem_clk the clock of the controller, dram_clk (the chip) lags it by 2 ns
wb_sdram_sdc_cc #(.ADDR_W(ADDR_W), .CLK_HZ(100000000), .MEMF("wb_sdram_tb.mem"), .IMG_WORDS(32), .CACHE_AW(CAW), .BL(BLP)) dut (
   .wb_clk_i(wb_clk), .mem_clk_i(mem_clk), .dram_clk_i(dram_clk), .rst_i(rst),
   .adr_i(adr), .dat_i(dat), .dat_o(dat_o), .cyc_i(cyc), .stb_i(stb), .we_i(we), .sel_i(sel), .ack_o(ack), .ready_o(ready),
   .dram_clk_o(d_clk), .dram_cke_o(d_cke), .dram_cs_n_o(d_cs_n), .dram_ras_n_o(d_ras_n), .dram_cas_n_o(d_cas_n), .dram_we_n_o(d_we_n),
   .dram_ldqm_o(d_ldqm), .dram_udqm_o(d_udqm), .dram_addr_o(d_addr), .dram_ba0_o(d_ba0), .dram_ba1_o(d_ba1), .dram_dq_io(d_dq),
   .lat_max(lat_max), .cnt_slow(cnt_slow), .cnt_hit(c_hit), .cnt_miss(c_miss), .cnt_evict(c_evict)
);
mt48lc4m16a2 chip (.Dq(d_dq), .Addr(d_addr), .Ba({d_ba1, d_ba0}), .Clk(d_clk), .Cke(d_cke), .Cs_n(d_cs_n), .Ras_n(d_ras_n), .Cas_n(d_cas_n), .We_n(d_we_n), .Dqm({d_udqm, d_ldqm}));

// ---- the model of the memory: the image, then what the test wrote -----------------------------------------------------------------------
reg [15:0] mem [0:(1<<(ADDR_W-1))-1];
reg        known [0:(1<<(ADDR_W-1))-1];
integer    i, n, t0;
real       tr0;
reg [15:0] img [0:31];
initial
begin
   $readmemh("wb_sdram_tb.mem", img);
   for (i = 0; i < (1<<(ADDR_W-1)); i = i + 1) known[i] = 0;
   for (i = 0; i < 32; i = i + 1) begin mem[i] = img[i]; known[i] = 1; end
end

// ---- a master in the clock of the SoC ---------------------------------------------------------------------------------------------------
wire mclk = wb_clk;
integer lastcnt;
integer acks_seen;
task bus(input [ADDR_W-1:0] a_, input w_, input [15:0] d_, input [1:0] s_);
   integer cnt;
begin
   @(posedge mclk); #1;
   adr = a_; we = w_; dat = d_; sel = s_; cyc = 1; stb = 1;
   cnt = 0;
   @(posedge mclk);
   while (!ack && cnt < 4000) begin cnt = cnt + 1; @(posedge mclk); end
   if (cnt >= 4000) begin errors = errors + 1; $display("FAIL %0d: timeout at %05x", WIDE, a_); end
   #1;
   if (cnt > lat) lat = cnt;
   lastcnt = cnt;
   n_acc = n_acc + 1; sum_lat = sum_lat + cnt;
   if (cnt > 30) n_over = n_over + 1;
   cyc = 0; stb = 0; we = 0;
end
endtask

// back to back: the next request is put on the bus in the clock after the acknowledge, cyc and stb are not released in between (a CPU does that)
task bb(input [ADDR_W-1:0] a_, input w_, input [15:0] d_, input [1:0] s_);
   integer cnt;
begin
   adr = a_; we = w_; dat = d_; sel = s_; cyc = 1; stb = 1;
   cnt = 0;
   @(posedge mclk);
   while (!ack && cnt < 4000) begin cnt = cnt + 1; @(posedge mclk); end
   if (cnt >= 4000) begin errors = errors + 1; $display("FAIL: b2b timeout at %05x", a_); end
   bbv = dat_o;
   #1;
   n_acc = n_acc + 1; sum_lat = sum_lat + cnt;
end
endtask
reg [15:0] bbv;
reg [15:0] bbw;
task bb_chk(input [ADDR_W-1:0] a_);
begin
   bb(a_, 0, 16'h0000, 2'b11);
   if (known[a_[ADDR_W-1:1]] && bbv !== mem[a_[ADDR_W-1:1]])
   begin errors = errors + 1; $display("FAIL: b2b read %06x got %04x want %04x (%0t)", a_, bbv, mem[a_[ADDR_W-1:1]], $time); end
end
endtask
task bb_wr(input [ADDR_W-1:0] a_, input [15:0] d_);
begin
   bb(a_, 1, d_, 2'b11);
   mem[a_[ADDR_W-1:1]] = d_; known[a_[ADDR_W-1:1]] = 1;
end
endtask

reg [15:0] rdv;
task rd_chk(input [ADDR_W-1:0] a_);
begin
   bus(a_, 0, 16'h0000, 2'b11);
   rdv = dat_o;
   if (known[a_[ADDR_W-1:1]] && rdv !== mem[a_[ADDR_W-1:1]])
   begin errors = errors + 1; $display("FAIL %0d: read %06x got %04x want %04x (%0t)", WIDE, a_, rdv, mem[a_[ADDR_W-1:1]], $time); end
end
endtask

task wr(input [ADDR_W-1:0] a_, input [15:0] d_, input [1:0] s_);
   reg [15:0] old;
begin
   bus(a_, 1, d_, s_);
   old = known[a_[ADDR_W-1:1]] ? mem[a_[ADDR_W-1:1]] : 16'h0000;
   mem[a_[ADDR_W-1:1]] = { s_[1] ? d_[15:8] : old[15:8], s_[0] ? d_[7:0] : old[7:0] };
   // a byte write into a word that was never written leaves the other byte undefined in the chip: only a whole word makes it known
   if (s_ == 2'b11 || known[a_[ADDR_W-1:1]]) known[a_[ADDR_W-1:1]] = 1;
end
endtask

// a request that the master drops before the acknowledge (the bus timeout of a CPU), then another request: it must be answered correctly
task abort_rd(input [ADDR_W-1:0] a_, input [ADDR_W-1:0] b_);
begin
   @(posedge mclk); #1;
   adr = a_; we = 0; sel = 2'b11; cyc = 1; stb = 1;
   repeat (3) @(posedge mclk);
   #1; cyc = 0; stb = 0;
   @(posedge mclk);
   rd_chk(b_);
end
endtask
task abort_wr(input [ADDR_W-1:0] a_, input [ADDR_W-1:0] b_);
begin
   @(posedge mclk); #1;
   adr = a_; we = 1; dat = 16'hBEEF; sel = 2'b11; cyc = 1; stb = 1;
   repeat (3) @(posedge mclk);
   #1; cyc = 0; stb = 0; we = 0;
   @(posedge mclk);
   rd_chk(b_);
   rd_chk(a_);                                          // the aborted write has not happened
end
endtask

reg [31:0] rnd = 32'h1234_5678;
function [31:0] next(input [31:0] x);
begin next = {x[30:0], x[31] ^ x[21] ^ x[1] ^ x[0]}; end
endfunction

reg [ADDR_W-1:0] ra;
integer early_ack;

initial
begin
   done = 0; errors = 0; lat = 0; early_ack = 0; b_rd = 0; b_rd2 = 0; b_wr = 0; n_acc = 0; sum_lat = 0; n_over = 0;
   repeat (10) @(posedge mclk);
   rst = 0;
   // 4. nothing is acknowledged before ready
   cyc = 1; stb = 1; adr = 22'h000100; we = 0;
   t0 = 0;
   while (!ready && t0 < 100000) begin
      @(posedge mclk);
      if (ack) early_ack = early_ack + 1;
      t0 = t0 + 1;
   end
   while (!ack && t0 < 200000) begin @(posedge mclk); t0 = t0 + 1; end        // a request is held until it is acknowledged
   cyc = 0; stb = 0;
   if (early_ack != 0) begin errors = errors + 1; $display("FAIL %0d: %0d acknowledges before ready", WIDE, early_ack); end
   if (!ready) begin errors = errors + 1; $display("FAIL %0d: not ready", WIDE); end
   else $display("INFO %0d: ready after %0d soc clocks", WIDE, t0);
   repeat (4) @(posedge mclk);

   // 1. the image
   for (i = 0; i < 32; i = i + 1) rd_chk(2 * i);
   // aborted requests: the answer of the aborted one must not reach the next one
   wr(22'h2A0010, 16'h1111, 2'b11);
   wr(22'h1A0010, 16'h2222, 2'b11);
   wr(22'h000040, 16'h3333, 2'b11);
   abort_rd(22'h2A0010, 22'h1A0010);                    // a read of a line that is not in the cache, aborted, then a read in the same cache line
   abort_rd(22'h1A0010, 22'h000040);
   if (CAW > 0)                                         // an aborted write of a line that is not in the cache (a hit is answered within two clocks: not an abort)
   begin
      abort_wr(22'h2A0010, 22'h1A0010);
      wr(22'h3A0010, 16'h4444, 2'b11);
      wr(22'h1A0010, 16'h2222, 2'b11);                  // the same cache line: 3A0010 is written back and gone
      abort_wr(22'h3A0010, 22'h000040);
   end
   // 2. random accesses
   for (n = 0; n < NRND; n = n + 1)
   begin
      rnd = next(next(next(rnd)));
      ra = {rnd[21:1], 1'b0};
      if (rnd[24]) ra = {rnd[30:26], 17'd0} + {rnd[8:1], 1'b0};          // spread over rows and banks
      case (rnd[29:27])
         0, 1, 2: wr(ra, rnd[15:0], 2'b11);
         3:       wr(ra, rnd[31:16], 2'b01);
         4:       wr(ra, rnd[31:16], 2'b10);
         default: rd_chk(ra);
      endcase
      if (n % 100 == 99) $display("INFO %0d: %0d accesses, %0d errors", WIDE, n + 1, errors);
   end
   // read everything the test wrote
   for (n = 0; n < NRND; n = n + 1)
   begin
      rnd = next(next(next(rnd)));
      rd_chk({rnd[21:1], 1'b0});
   end
   // the latency of an isolated miss, the worst position in the line (the last word), the write-behind idle: first a miss with a dirty victim, then one with a clean victim
   if (CAW > 0)
   begin
      wr(22'h300000 + 22'h20 + 16 - 2, 16'h5555, 2'b11);              // makes the line dirty (a miss)
      repeat (800) @(posedge mclk);
      bus(22'h340000 + 22'h20 + 16 - 2, 0, 16'h0, 2'b11);             // same cache line (the index bits are the same), dirty victim: copy, fill, answer
      $display("INFO %0d: CAW %0d BL %0d: isolated read miss with a dirty victim, last word of the line: %0d clocks of the master", WIDE, CAW, BLP, lastcnt);
      repeat (800) @(posedge mclk);
      bus(22'h380000 + 22'h20 + 16 - 2, 0, 16'h0, 2'b11);             // clean victim
      $display("INFO %0d: CAW %0d BL %0d: isolated read miss with a clean victim, last word of the line: %0d clocks", WIDE, CAW, BLP, lastcnt);
      repeat (800) @(posedge mclk);
      bus(22'h3C0000 + 22'h20 + 0, 0, 16'h0, 2'b11);                  // a miss on the first word of a line
      $display("INFO %0d: CAW %0d BL %0d: isolated read miss, first word (clean victim): %0d clocks", WIDE, CAW, BLP, lastcnt);
   end
   // a CPU-like load: a write pass and a read pass over 4 KB, one access every GAP clocks of the master (a CPU is not back to back), the longest access of the passes
   if (CAW > 0)
   begin
      lat = 0;
      for (i = 0; i < 2048; i = i + 1) begin wr(22'h002000 + 2 * i, 16'hA5A5 + i, 2'b11); repeat (PGAP) @(posedge mclk); end
      $display("INFO %0d: CAW %0d: paced write pass of 4 KB (gap %0d clocks): the longest access %0d clocks of the master", WIDE, CAW, PGAP, lat);
      lat = 0;
      for (i = 0; i < 2048; i = i + 1) begin rd_chk(22'h002000 + 2 * i); repeat (PGAP) @(posedge mclk); end
      $display("INFO %0d: CAW %0d: paced read pass of 4 KB: the longest access %0d clocks", WIDE, CAW, lat);
   end
   // benchmark: sequential words (instruction fetch, a string copy): first read (misses), the same again (hits if the cache is big enough: 2048 words
   // are 4 KB, more than the small caches of the test, so the second pass is mostly misses again), then a hit loop over 64 words, then sequential writes
   tr0 = $realtime;
   for (i = 0; i < 2048; i = i + 1) rd_chk(22'h100000 + 2 * i);
   b_rd = ($realtime - tr0) / PERNS;
   tr0 = $realtime;
   for (n = 0; n < 32; n = n + 1)
      for (i = 0; i < 64; i = i + 1) rd_chk(22'h100000 + 2 * i);
   b_rd2 = ($realtime - tr0) / PERNS;
   tr0 = $realtime;
   for (i = 0; i < 2048; i = i + 1) wr(22'h200000 + 2 * i, 16'hA000 + i, 2'b11);
   b_wr = ($realtime - tr0) / PERNS;
   // back to back accesses (no gap between the requests): writes, reads, a read of the same word twice, a write then a read of it
   @(posedge mclk); #1;
   for (i = 0; i < 300; i = i + 1) bb_wr(22'h012000 + 2 * i, 16'hC000 + i);
   for (i = 0; i < 300; i = i + 1) bb_chk(22'h012000 + 2 * i);
   for (i = 0; i < 100; i = i + 1) begin bb_chk(22'h012000 + 2 * i); bb_chk(22'h012000 + 2 * i); end
   for (i = 0; i < 100; i = i + 1) begin bb_wr(22'h013000 + 2 * i, 16'hD000 + i); bb_chk(22'h013000 + 2 * i); end
   cyc = 0; stb = 0; we = 0;
   $display("INFO: back to back accesses done, %0d errors", errors);
   // 3. a pause of several refresh intervals, then the image again
   repeat (20000) @(posedge mclk);
   for (i = 0; i < 32; i = i + 1) rd_chk(2 * i);
   done = 1;
end
endmodule

module wb_sdram_sdc_cc_tb();
reg mem_clk = 0, dram_clk = 0;
reg ck0 = 0, ck1 = 0, ck2 = 0, ck3 = 0;
always #5 mem_clk = ~mem_clk;
initial begin #7 dram_clk = 1; forever #5 dram_clk = ~dram_clk; end     // 2 ns behind mem_clk
always #5.265 ck0 = ~ck0;       // 10.53 ns
always #4.35  ck1 = ~ck1;       // 8.7 ns
always #10    ck2 = ~ck2;       // 20 ns
always #3.65  ck3 = ~ck3;       // 7.3 ns
wire [3:0] d;
wire [31:0] e [0:3];
wire [31:0] na [0:3], sl [0:3], ov [0:3], h [0:3], m [0:3], v [0:3], br [0:3], bs [0:3], bw [0:3];
wire [15:0] l [0:3];
wb_sdram_cc_unit #(.PERNS(10.53), .CAW(5), .BLP(8)) u0 (.wb_clk(ck0), .mem_clk(mem_clk), .dram_clk(dram_clk), .done(d[0]), .errors(e[0]), .lat(l[0]), .n_acc(na[0]), .sum_lat(sl[0]), .n_over(ov[0]), .c_hit(h[0]), .c_miss(m[0]), .c_evict(v[0]), .b_rd(br[0]), .b_rd2(bs[0]), .b_wr(bw[0]));
wb_sdram_cc_unit #(.PERNS(8.7),  .CAW(4), .BLP(4)) u1 (.wb_clk(ck1), .mem_clk(mem_clk), .dram_clk(dram_clk), .done(d[1]), .errors(e[1]), .lat(l[1]), .n_acc(na[1]), .sum_lat(sl[1]), .n_over(ov[1]), .c_hit(h[1]), .c_miss(m[1]), .c_evict(v[1]), .b_rd(br[1]), .b_rd2(bs[1]), .b_wr(bw[1]));
wb_sdram_cc_unit #(.PERNS(20.0), .CAW(5), .BLP(8)) u2 (.wb_clk(ck2), .mem_clk(mem_clk), .dram_clk(dram_clk), .done(d[2]), .errors(e[2]), .lat(l[2]), .n_acc(na[2]), .sum_lat(sl[2]), .n_over(ov[2]), .c_hit(h[2]), .c_miss(m[2]), .c_evict(v[2]), .b_rd(br[2]), .b_rd2(bs[2]), .b_wr(bw[2]));
wb_sdram_cc_unit #(.PERNS(7.3),  .CAW(4), .BLP(8)) u3 (.wb_clk(ck3), .mem_clk(mem_clk), .dram_clk(dram_clk), .done(d[3]), .errors(e[3]), .lat(l[3]), .n_acc(na[3]), .sum_lat(sl[3]), .n_over(ov[3]), .c_hit(h[3]), .c_miss(m[3]), .c_evict(v[3]), .b_rd(br[3]), .b_rd2(bs[3]), .b_wr(bw[3]));
integer q;
initial begin #400000000; $display("FAIL: watchdog (done %b)", d); $finish; end
initial
begin
   wait (&d);
   for (q = 0; q < 4; q = q + 1)
      $display("unit %0d: errors %0d, latency mean %0d.%0d max %0d clocks of the SoC (%0d hits %0d misses %0d evictions); benchmark clocks per word: %0d | %0d | %0d",
               q, e[q], sl[q] / na[q], (sl[q] * 10 / na[q]) % 10, l[q], h[q], m[q], v[q], br[q] / 2048, bs[q] / 2048, bw[q] / 2048);
   if (e[0] == 0 && e[1] == 0 && e[2] == 0 && e[3] == 0 && v[0] != 0 && v[1] != 0 && v[2] != 0 && v[3] != 0 && m[0] != 0 && m[1] != 0 && m[2] != 0 && m[3] != 0) $display("PASS"); else $display("FAIL");
   $finish;
end
endmodule
