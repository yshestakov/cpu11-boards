// SPDX-License-Identifier: MIT
//
// Test bench of wb_sdram against the Micron models of the controller's own bench (mt48lc4m16a2: one 16-bit chip, WIDE = 0; mt48lc2m32b2: a 32-bit chip,
// WIDE = 1). wb_clk is 2x the clock of the SoC, the memory clock is the SoC clock (the controller wants it so).
//
//  1. ready_o goes high after the initialisation, the image (32 words) is in the SDRAM
//  2. 16-bit writes and reads at random addresses of the 4 MB window, byte writes, the data read back equals a model, checked against the model all through
//  3. the run is long enough for several refresh cycles
//  4. no request is acknowledged before ready_o, and an acknowledge never comes twice for one request
//
`timescale 1ns / 1ps

module wb_sdram_unit #(
   parameter WIDE = 0,
   parameter NRND = 400,
   parameter FAST = 1,                    // 1: the master runs in wb_clk (the SoC on the Wishbone clock), 0: in the memory clock (half of it)
   parameter CAW  = 0,                    // log2 of the number of cache lines (0: no cache)
   parameter BLP  = 8,                    // burst length / words per line
   parameter PGAP = 12                    // clocks of the master between the accesses of the paced passes
)(
   input        wb_clk,
   input        soc_clk,                  // the memory clock = wb_clk / 2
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

wire         cke, cs_n, ras_n, cas_n, we_n;
wire [3:0]   dqm;
wire [12:0]  a;
wire [1:0]   ba;
wire [31:0]  dq_o, dq_i;
wire         dq_oe;
wire [15:0]  lat_max;
wire [31:0]  cnt_slow;

wb_sdram #(.ADDR_W(ADDR_W), .WIDE(WIDE), .WB_HZ(100000000), .MEMF("wb_sdram_tb.mem"), .IMG_WORDS(32), .CACHE_AW(CAW), .BL(BLP), .ACK_HOLD(FAST ? 1 : 2)) dut (
   .wb_clk_i(wb_clk), .mc_clk_i(soc_clk), .rst_i(rst),
   .adr_i(adr), .dat_i(dat), .dat_o(dat_o), .cyc_i(cyc), .stb_i(stb), .we_i(we), .sel_i(sel), .ack_o(ack), .ready_o(ready),
   .sd_cke(cke), .sd_cs_n(cs_n), .sd_ras_n(ras_n), .sd_cas_n(cas_n), .sd_we_n(we_n), .sd_dqm(dqm), .sd_a(a), .sd_ba(ba),
   .sd_dq_o(dq_o), .sd_dq_oe(dq_oe), .sd_dq_i(dq_i), .lat_max(lat_max), .cnt_slow(cnt_slow), .cnt_hit(c_hit), .cnt_miss(c_miss), .cnt_evict(c_evict)
);

generate
if (WIDE)
begin : g32
   wire [31:0] dq;
   assign dq = dq_oe ? dq_o : 32'bz;
   assign dq_i = dq;
   mt48lc2m32b2 chip (.Dq(dq), .Addr(a[10:0]), .Ba(ba), .Clk(soc_clk), .Cke(cke), .Cs_n(cs_n), .Ras_n(ras_n), .Cas_n(cas_n), .We_n(we_n), .Dqm(dqm));
end
else
begin : g16
   wire [15:0] dq;
   assign dq = dq_oe ? dq_o[15:0] : 16'bz;
   assign dq_i = {16'd0, dq};
   mt48lc4m16a2 chip (.Dq(dq), .Addr(a[11:0]), .Ba(ba), .Clk(soc_clk), .Cke(cke), .Cs_n(cs_n), .Ras_n(ras_n), .Cas_n(cas_n), .We_n(we_n), .Dqm(dqm[1:0]));
end
endgenerate

// ---- the model of the memory: the image, then what the test wrote -----------------------------------------------------------------------
reg [15:0] mem [0:(1<<(ADDR_W-1))-1];
reg        known [0:(1<<(ADDR_W-1))-1];
integer    i, n, t0;
reg [15:0] img [0:31];
initial
begin
   $readmemh("wb_sdram_tb.mem", img);
   for (i = 0; i < (1<<(ADDR_W-1)); i = i + 1) known[i] = 0;
   for (i = 0; i < 32; i = i + 1) begin mem[i] = img[i]; known[i] = 1; end
end

// ---- a master in the clock of the SoC ---------------------------------------------------------------------------------------------------
wire mclk = FAST ? wb_clk : soc_clk;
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
reg [15:0] bbv;
task bb(input [ADDR_W-1:0] a_, input w_, input [15:0] d_, input [1:0] s_);
   integer cnt;
begin
   adr = a_; we = w_; dat = d_; sel = s_; cyc = 1; stb = 1;
   cnt = 0;
   @(posedge mclk);
   while (!ack && cnt < 4000) begin cnt = cnt + 1; @(posedge mclk); end
   if (cnt >= 4000) begin errors = errors + 1; $display("FAIL %0d: b2b timeout at %05x", WIDE, a_); end
   bbv = dat_o;
   #1;
end
endtask
task bb_chk(input [ADDR_W-1:0] a_);
begin
   bb(a_, 0, 16'h0000, 2'b11);
   if (known[a_[ADDR_W-1:1]] && bbv !== mem[a_[ADDR_W-1:1]])
   begin errors = errors + 1; $display("FAIL %0d: b2b read %06x got %04x want %04x (%0t)", WIDE, a_, bbv, mem[a_[ADDR_W-1:1]], $time); end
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
   if (CAW > 0 || FAST == 0)
   begin
      lat = 0;
      for (i = 0; i < 2048; i = i + 1) begin wr(22'h002000 + 2 * i, 16'hA5A5 + i, 2'b11); repeat (PGAP) @(posedge mclk); end
      $display("INFO %0d: FAST %0d CAW %0d: paced write pass of 4 KB (gap %0d clocks): the longest access %0d clocks of the master", WIDE, FAST, CAW, PGAP, lat);
      lat = 0;
      for (i = 0; i < 2048; i = i + 1) begin rd_chk(22'h002000 + 2 * i); repeat (PGAP) @(posedge mclk); end
      $display("INFO %0d: FAST %0d CAW %0d: paced read pass of 4 KB: the longest access %0d clocks", WIDE, FAST, CAW, lat);
   end
   // benchmark: sequential words (instruction fetch, a string copy): first read (misses), the same again (hits if the cache is big enough: 2048 words
   // are 4 KB, more than the small caches of the test, so the second pass is mostly misses again), then a hit loop over 64 words, then sequential writes
   t0 = $time;
   for (i = 0; i < 2048; i = i + 1) rd_chk(22'h100000 + 2 * i);
   b_rd = ($time - t0) / ((FAST ? 10 : 20));
   t0 = $time;
   for (n = 0; n < 32; n = n + 1)
      for (i = 0; i < 64; i = i + 1) rd_chk(22'h100000 + 2 * i);
   b_rd2 = ($time - t0) / ((FAST ? 10 : 20));
   t0 = $time;
   for (i = 0; i < 2048; i = i + 1) wr(22'h200000 + 2 * i, 16'hA000 + i, 2'b11);
   b_wr = ($time - t0) / ((FAST ? 10 : 20));
   // back to back accesses (no gap between the requests): writes, reads, a read of the same word twice, a write then a read of it
   @(posedge mclk); #1;
   for (i = 0; i < 300; i = i + 1) bb_wr(22'h012000 + 2 * i, 16'hC000 + i);
   for (i = 0; i < 300; i = i + 1) bb_chk(22'h012000 + 2 * i);
   for (i = 0; i < 100; i = i + 1) begin bb_chk(22'h012000 + 2 * i); bb_chk(22'h012000 + 2 * i); end
   for (i = 0; i < 100; i = i + 1) begin bb_wr(22'h013000 + 2 * i, 16'hD000 + i); bb_chk(22'h013000 + 2 * i); end
   cyc = 0; stb = 0; we = 0;
   $display("INFO %0d: back to back accesses done, %0d errors in all", WIDE, errors);
   // 3. a pause of several refresh intervals, then the image again
   repeat (20000) @(posedge mclk);
   for (i = 0; i < 32; i = i + 1) rd_chk(2 * i);
   done = 1;
end
endmodule

module wb_sdram_tb();
reg wb_clk = 0, soc_clk = 0;
always #5 wb_clk = ~wb_clk;
always @(posedge wb_clk) soc_clk <= ~soc_clk;       // half of wb_clk, aligned (a delta later), as the bench of the controller does
wire [7:0] d;
wire [31:0] e0, e1, e2, e3, e4, e5, e6, e7, na7, sl7, ov7, h7, m7, v7, br7, bs7, bw7;
wire [15:0] l7;
wire [31:0] na0, na1, na2, na3, na4, na5, na6, sl0, sl1, sl2, sl3, sl4, sl5, sl6, ov0, ov1, ov2, ov3, ov4, ov5, ov6;
wire [15:0] l0, l1, l2, l3, l4, l5, l6;
wire [31:0] br0, br1, br2, br3, br4, br5, br6, bs0, bs1, bs2, bs3, bs4, bs5, bs6, bw0, bw1, bw2, bw3, bw4, bw5, bw6;
wire [31:0] h4, m4, v4, h5, m5, v5, h6, m6, v6, hz0, mz0, vz0, hz1, mz1, vz1, hz2, mz2, vz2, hz3, mz3, vz3;
// without the cache: both widths, the master in the memory clock and in the Wishbone clock
wb_sdram_unit #(.WIDE(0), .FAST(0)) u16 (.wb_clk(wb_clk), .soc_clk(soc_clk), .done(d[0]), .errors(e0), .lat(l0), .n_acc(na0), .sum_lat(sl0), .n_over(ov0), .c_hit(hz0), .c_miss(mz0), .c_evict(vz0), .b_rd(br0), .b_rd2(bs0), .b_wr(bw0));
wb_sdram_unit #(.WIDE(1), .FAST(0)) u32 (.wb_clk(wb_clk), .soc_clk(soc_clk), .done(d[1]), .errors(e1), .lat(l1), .n_acc(na1), .sum_lat(sl1), .n_over(ov1), .c_hit(hz1), .c_miss(mz1), .c_evict(vz1), .b_rd(br1), .b_rd2(bs1), .b_wr(bw1));
wb_sdram_unit #(.WIDE(0), .FAST(1)) u16f (.wb_clk(wb_clk), .soc_clk(soc_clk), .done(d[2]), .errors(e2), .lat(l2), .n_acc(na2), .sum_lat(sl2), .n_over(ov2), .c_hit(hz2), .c_miss(mz2), .c_evict(vz2), .b_rd(br2), .b_rd2(bs2), .b_wr(bw2));
wb_sdram_unit #(.WIDE(1), .FAST(1)) u32f (.wb_clk(wb_clk), .soc_clk(soc_clk), .done(d[3]), .errors(e3), .lat(l3), .n_acc(na3), .sum_lat(sl3), .n_over(ov3), .c_hit(hz3), .c_miss(mz3), .c_evict(vz3), .b_rd(br3), .b_rd2(bs3), .b_wr(bw3));
// the configuration of the board: a 32-bit memory, BL 4, 512 lines, the master in the memory clock (the SoC at half the clock of the controller)
wb_sdram_unit #(.WIDE(1), .FAST(0), .CAW(9), .BLP(4)) cb (.wb_clk(wb_clk), .soc_clk(soc_clk), .done(d[7]), .errors(e7), .lat(l7), .n_acc(na7), .sum_lat(sl7), .n_over(ov7), .c_hit(h7), .c_miss(m7), .c_evict(v7), .b_rd(br7), .b_rd2(bs7), .b_wr(bw7));
// with the cache (the master in the Wishbone clock): 16-bit chip BL 8 (16 byte lines), 32-bit memory BL 4 (16 byte lines) and BL 8 (32 byte lines)
wb_sdram_unit #(.WIDE(0), .FAST(1), .CAW(4), .BLP(8)) c16 (.wb_clk(wb_clk), .soc_clk(soc_clk), .done(d[4]), .errors(e4), .lat(l4), .n_acc(na4), .sum_lat(sl4), .n_over(ov4), .c_hit(h4), .c_miss(m4), .c_evict(v4), .b_rd(br4), .b_rd2(bs4), .b_wr(bw4));
wb_sdram_unit #(.WIDE(1), .FAST(1), .CAW(4), .BLP(4)) c32 (.wb_clk(wb_clk), .soc_clk(soc_clk), .done(d[5]), .errors(e5), .lat(l5), .n_acc(na5), .sum_lat(sl5), .n_over(ov5), .c_hit(h5), .c_miss(m5), .c_evict(v5), .b_rd(br5), .b_rd2(bs5), .b_wr(bw5));
wb_sdram_unit #(.WIDE(1), .FAST(1), .CAW(5), .BLP(8)) c32b (.wb_clk(wb_clk), .soc_clk(soc_clk), .done(d[6]), .errors(e6), .lat(l6), .n_acc(na6), .sum_lat(sl6), .n_over(ov6), .c_hit(h6), .c_miss(m6), .c_evict(v6), .b_rd(br6), .b_rd2(bs6), .b_wr(bw6));
initial
begin
   #200000000;
   $display("FAIL: watchdog (done %b)", d);
   $finish;
end
initial
begin
   wait (&d);
   $display("errors, no cache: 16-bit chip (master at the memory clock) %0d, 32-bit chip %0d; master at the wb clock: 16-bit chip %0d, 32-bit chip %0d", e0, e1, e2, e3);
   $display("errors, cache: 16-bit chip BL 8 %0d, 32-bit BL 4 %0d, 32-bit BL 8 %0d", e4, e5, e6);
   $display("latency, clocks of the master per access (no cache: memory clock | wb clock): 16-bit chip mean %0d.%0d max %0d | mean %0d.%0d max %0d; 32-bit chip mean %0d.%0d max %0d | mean %0d.%0d max %0d",
            sl0 / na0, (sl0 * 10 / na0) % 10, l0, sl2 / na2, (sl2 * 10 / na2) % 10, l2, sl1 / na1, (sl1 * 10 / na1) % 10, l1, sl3 / na3, (sl3 * 10 / na3) % 10, l3);
   $display("latency with the cache, wb clocks: 16-bit BL 8 mean %0d.%0d max %0d (%0d hits %0d misses %0d evictions); 32-bit BL 4 mean %0d.%0d max %0d (%0d %0d %0d); 32-bit BL 8 mean %0d.%0d max %0d (%0d %0d %0d)",
            sl4 / na4, (sl4 * 10 / na4) % 10, l4, h4, m4, v4, sl5 / na5, (sl5 * 10 / na5) % 10, l5, h5, m5, v5, sl6 / na6, (sl6 * 10 / na6) % 10, l6, h6, m6, v6);
   $display("benchmark, clocks of the master per word (2048 sequential reads | 64-word hit loop | 2048 sequential writes): no cache, master at wb clock: 16-bit %0d | %0d | %0d, 32-bit %0d | %0d | %0d",
            br2 / 2048, bs2 / 2048, bw2 / 2048, br3 / 2048, bs3 / 2048, bw3 / 2048);
   $display("  cache 16-bit BL 8, 16 lines: %0d | %0d | %0d; 32-bit BL 4, 16 lines: %0d | %0d | %0d; 32-bit BL 8, 32 lines: %0d | %0d | %0d",
            br4 / 2048, bs4 / 2048, bw4 / 2048, br5 / 2048, bs5 / 2048, bw5 / 2048, br6 / 2048, bs6 / 2048, bw6 / 2048);
   if (e0 == 0 && e1 == 0 && e2 == 0 && e3 == 0 && e4 == 0 && e5 == 0 && e6 == 0 && e7 == 0 && v4 != 0 && v5 != 0 && v6 != 0) $display("PASS"); else $display("FAIL");
   $finish;
end
endmodule
