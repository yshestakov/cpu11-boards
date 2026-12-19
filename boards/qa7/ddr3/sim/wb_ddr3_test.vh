// Included by the generated testbench (mk_tb.py) in place of the traffic generator test: a Wishbone master with a
// byte level reference model drives wb_ddr3_mig (the real MIG, the real PHY, the Micron DDR3 model).
//
// Directed tests: sequential writes then reads, byte writes, conflict misses (same line index) that go through the DDR3 and back,
// then random reads and writes with random byte selects over a working set larger than the cache. Every read of a byte that was
// written is compared with the model. Prints "WB_DDR3 TEST PASSED" or "WB_DDR3 TEST FAILED".

localparam NB     = 1 << 18;                  // byte model: 256 KB
localparam LINEB  = 16;
localparam CBYTES = LINEB << `WB_DDR3_TB_CACHE_AW;      // cache size in bytes

reg [7:0] refb [0:NB-1];
reg       refv [0:NB-1];
integer   errors, nops, nreads, nwrites, ncmp;
integer   seed;

task wb_cycle;
   input         we;
   input [21:0]  adr;
   input [15:0]  dat;
   input [1:0]   sel;
   output [15:0] q;
   integer       t;
   reg           done;
   begin
      @(posedge mclk); #1;
      wb_adr = adr; wb_dat_w = dat; wb_we = we; wb_sel = sel; wb_cyc = 1'b1; wb_stb = 1'b1;
      done = 1'b0; t = 0; q = 16'hxxxx;
      while (!done)
      begin
         @(posedge mclk);
         if (wb_ack) begin q = wb_dat_r; done = 1'b1; end
         t = t + 1;
         if (t > 5000) begin
            $display("WB_DDR3 TEST FAILED: no acknowledge for %0d clocks (adr %h)", t, adr);
            $finish;
         end
      end
      #1; wb_cyc = 1'b0; wb_stb = 1'b0; wb_we = 1'b0;
   end
endtask

task wr;
   input [21:0] adr;
   input [15:0] dat;
   input [1:0]  sel;
   reg [15:0]   dummy;
   begin
      wb_cycle(1'b1, adr, dat, sel, dummy);
      if (sel[0]) begin refb[adr & ~22'd1]     = dat[7:0];  refv[adr & ~22'd1]     = 1'b1; end
      if (sel[1]) begin refb[(adr & ~22'd1)+1] = dat[15:8]; refv[(adr & ~22'd1)+1] = 1'b1; end
      nwrites = nwrites + 1; nops = nops + 1;
   end
endtask

task rd;
   input [21:0] adr;
   reg [15:0]   q;
   reg [21:0]   a;
   begin
      a = adr & ~22'd1;
      wb_cycle(1'b0, a, 16'h0000, 2'b11, q);
      if (refv[a]   && q[7:0]  !== refb[a])   begin errors = errors + 1; $display("ERROR: read %h low byte %h, expected %h", a, q[7:0], refb[a]); end
      if (refv[a+1] && q[15:8] !== refb[a+1]) begin errors = errors + 1; $display("ERROR: read %h high byte %h, expected %h", a, q[15:8], refb[a+1]); end
      if (refv[a] || refv[a+1]) ncmp = ncmp + 1;
      nreads = nreads + 1; nops = nops + 1;
   end
endtask

function [31:0] rnd;
   input dummy;
   begin
      seed = seed * 1103515245 + 12345;
      rnd = seed;
   end
endfunction

integer t_i, t_k;
reg [21:0] t_a;
reg [15:0] t_d;
reg [1:0]  t_s;

initial
begin : wb_test
   errors = 0; nops = 0; nreads = 0; nwrites = 0; ncmp = 0; seed = 32'h1234_5678;
   for (t_i = 0; t_i < NB; t_i = t_i + 1) begin refb[t_i] = 8'h00; refv[t_i] = 1'b0; end

`ifdef WB_DDR3_TB_PRELOAD_CHECK
   // the image preloaded into the cache (tb_img.mem, word i = i * 9E37 + 1234): the model starts with it
   for (t_i = 0; t_i < `WB_DDR3_TB_PRELOAD * 8; t_i = t_i + 1)
   begin
      t_d = t_i * 16'h9E37 + 16'h1234;
      refb[2*t_i] = t_d[7:0]; refv[2*t_i] = 1'b1; refb[2*t_i+1] = t_d[15:8]; refv[2*t_i+1] = 1'b1;
   end
`endif
   wait (init_calib_complete);
   $display("Calibration Done at %0t", $time);
   repeat (20) @(posedge mclk);

`ifdef WB_DDR3_TB_PRELOAD_CHECK
   // 0. the preloaded image reads back from the cache without a DDR3 access (hits only)
   for (t_i = 0; t_i < `WB_DDR3_TB_PRELOAD * 8; t_i = t_i + 7) rd(2*t_i);
   if (cnt_miss != 0) begin errors = errors + 1; $display("ERROR: the preloaded image caused %0d misses", cnt_miss); end
   $display("directed 0 (preloaded image) done, %0d errors, %0d misses", errors, cnt_miss);
`endif
   // 1. sequential words (cold misses, write allocate), read back (hits)
   for (t_i = 0; t_i < 64; t_i = t_i + 1) wr(2*t_i, 16'hA000 + t_i, 2'b11);
   for (t_i = 0; t_i < 64; t_i = t_i + 1) rd(2*t_i);
   $display("directed 1 (sequential) done, %0d errors", errors);

   // 2. byte writes into words and back
   wr(22'h100, 16'h1234, 2'b11);
   wr(22'h100, 16'hFF56, 2'b01);          // low byte only
   rd(22'h100);                           // 12 56
   wr(22'h100, 16'h78FF, 2'b10);          // high byte only
   rd(22'h100);                           // 78 56
   $display("directed 2 (byte writes) done, %0d errors", errors);

   // 3. conflict misses: the lines at A, A+cache size and A+2*cache size share an index; the dirty lines are written to the
   //    DDR3 and read back through the cache
   for (t_k = 0; t_k < 4; t_k = t_k + 1) wr(22'h2000 + 2*t_k, 16'hC0DE + t_k, 2'b11);
   for (t_k = 0; t_k < 4; t_k = t_k + 1) wr(22'h2000 + CBYTES + 2*t_k, 16'hBEEF + t_k, 2'b11);
   for (t_k = 0; t_k < 4; t_k = t_k + 1) wr(22'h2000 + 2*CBYTES + 2*t_k, 16'hD00D + t_k, 2'b11);
   for (t_k = 0; t_k < 4; t_k = t_k + 1) rd(22'h2000 + 2*t_k);                      // line comes back from the DDR3
   for (t_k = 0; t_k < 4; t_k = t_k + 1) rd(22'h2000 + CBYTES + 2*t_k);
   for (t_k = 0; t_k < 4; t_k = t_k + 1) rd(22'h2000 + 2*CBYTES + 2*t_k);
   $display("directed 3 (conflicts through the DDR3) done, %0d errors", errors);

   // 4. random: t_a working set of 8 KB at the base and t_a far one up to 256 KB, byte selects at random
   for (t_i = 0; t_i < `WB_DDR3_TB_RANDOM_OPS; t_i = t_i + 1)
   begin
      t_a = (rnd(0) & 32'h3) == 0 ? (rnd(0) % NB) : (rnd(0) % 8192);
      t_d = rnd(0);
      t_s = rnd(0);
      if (t_s == 2'b00) t_s = 2'b11;
      if (rnd(0) & 1) wr(t_a, t_d, t_s); else rd(t_a);
   end
   $display("directed 4 (%0d random operations) done, %0d errors", `WB_DDR3_TB_RANDOM_OPS, errors);

   // 5. read back everything that was written in the first 8 KB
   for (t_i = 0; t_i < 8192; t_i = t_i + 64) rd(t_i);

   $display("operations %0d (reads %0d, writes %0d), compared reads %0d; cache: hits %0d misses %0d evictions %0d",
            nops, nreads, nwrites, ncmp, cnt_hit, cnt_miss, cnt_evict);
   if (errors == 0 && ncmp > 0) $display("WB_DDR3 TEST PASSED");
   else                         $display("WB_DDR3 TEST FAILED: %0d errors", errors);
   $finish;
end

initial
begin : wb_watchdog
   #5000000000.0;                             // 5 ms
   $display("WB_DDR3 TEST FAILED: timeout");
   $finish;
end

`ifdef WB_DDR3_TB_TRACE
// the transactions on the user interface of the MIG
always @(posedge mclk)
begin
   if (u_ip_top.app_en && u_ip_top.app_rdy)
      $display("TRACE %0t cmd %0d app_addr %h", $time, u_ip_top.app_cmd, u_ip_top.app_addr);
   if (u_ip_top.app_wdf_wren && u_ip_top.app_wdf_rdy)
      $display("TRACE %0t wdf data %h", $time, u_ip_top.app_wdf_data);
   if (u_ip_top.app_rd_data_valid)
      $display("TRACE %0t rd  data %h", $time, u_ip_top.app_rd_data);
end
`endif
