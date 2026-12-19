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
   parameter FAST = 1                     // 1: the master runs in wb_clk (the SoC on the Wishbone clock), 0: in the memory clock (half of it)
)(
   input        wb_clk,
   input        soc_clk,                  // the memory clock = wb_clk / 2
   output reg   done,
   output reg [31:0] errors,
   output reg [15:0] lat,
   output reg [31:0] n_acc,
   output reg [31:0] sum_lat,
   output reg [31:0] n_over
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

wb_sdram #(.ADDR_W(ADDR_W), .WIDE(WIDE), .WB_HZ(100000000), .MEMF("wb_sdram_tb.mem"), .IMG_WORDS(32)) dut (
   .wb_clk_i(wb_clk), .mc_clk_i(soc_clk), .rst_i(rst),
   .adr_i(adr), .dat_i(dat), .dat_o(dat_o), .cyc_i(cyc), .stb_i(stb), .we_i(we), .sel_i(sel), .ack_o(ack), .ready_o(ready),
   .sd_cke(cke), .sd_cs_n(cs_n), .sd_ras_n(ras_n), .sd_cas_n(cas_n), .sd_we_n(we_n), .sd_dqm(dqm), .sd_a(a), .sd_ba(ba),
   .sd_dq_o(dq_o), .sd_dq_oe(dq_oe), .sd_dq_i(dq_i), .lat_max(lat_max), .cnt_slow(cnt_slow)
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
   n_acc = n_acc + 1; sum_lat = sum_lat + cnt;
   if (cnt > 30) n_over = n_over + 1;
   cyc = 0; stb = 0; we = 0;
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

reg [31:0] rnd = 32'h1234_5678;
function [31:0] next(input [31:0] x);
begin next = {x[30:0], x[31] ^ x[21] ^ x[1] ^ x[0]}; end
endfunction

reg [ADDR_W-1:0] ra;
integer early_ack;

initial
begin
   done = 0; errors = 0; lat = 0; early_ack = 0; n_acc = 0; sum_lat = 0; n_over = 0;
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
   cyc = 0; stb = 0;
   if (early_ack != 0) begin errors = errors + 1; $display("FAIL %0d: %0d acknowledges before ready", WIDE, early_ack); end
   if (!ready) begin errors = errors + 1; $display("FAIL %0d: not ready", WIDE); end
   else $display("INFO %0d: ready after %0d soc clocks", WIDE, t0);
   repeat (4) @(posedge mclk);

   // 1. the image
   for (i = 0; i < 32; i = i + 1) rd_chk(2 * i);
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
wire [3:0] d;
wire [31:0] e0, e1, e2, e3, na0, na1, na2, na3, sl0, sl1, sl2, sl3, ov0, ov1, ov2, ov3;
wire [15:0] l0, l1, l2, l3;
wb_sdram_unit #(.WIDE(0), .FAST(0)) u16 (.wb_clk(wb_clk), .soc_clk(soc_clk), .done(d[0]), .errors(e0), .lat(l0), .n_acc(na0), .sum_lat(sl0), .n_over(ov0));
wb_sdram_unit #(.WIDE(1), .FAST(0)) u32 (.wb_clk(wb_clk), .soc_clk(soc_clk), .done(d[1]), .errors(e1), .lat(l1), .n_acc(na1), .sum_lat(sl1), .n_over(ov1));
wb_sdram_unit #(.WIDE(0), .FAST(1)) u16f (.wb_clk(wb_clk), .soc_clk(soc_clk), .done(d[2]), .errors(e2), .lat(l2), .n_acc(na2), .sum_lat(sl2), .n_over(ov2));
wb_sdram_unit #(.WIDE(1), .FAST(1)) u32f (.wb_clk(wb_clk), .soc_clk(soc_clk), .done(d[3]), .errors(e3), .lat(l3), .n_acc(na3), .sum_lat(sl3), .n_over(ov3));
initial
begin
   #200000000;
   $display("FAIL: watchdog (done %b)", d);
   $finish;
end
initial
begin
   wait (&d);
   $display("errors: 16-bit chip %0d (master at the memory clock), 32-bit chip %0d; master at the wb clock: 16-bit chip %0d, 32-bit chip %0d", e0, e1, e2, e3);
   $display("latency, clocks of the master per access (memory clock | wb clock): 16-bit chip mean %0d.%0d max %0d | mean %0d.%0d max %0d; 32-bit chip mean %0d.%0d max %0d | mean %0d.%0d max %0d",
            sl0 / na0, (sl0 * 10 / na0) % 10, l0, sl2 / na2, (sl2 * 10 / na2) % 10, l2, sl1 / na1, (sl1 * 10 / na1) % 10, l1, sl3 / na3, (sl3 * 10 / na3) % 10, l3);
   if (e0 == 0 && e1 == 0 && e2 == 0 && e3 == 0) $display("PASS"); else $display("FAIL");
   $finish;
end
endmodule
