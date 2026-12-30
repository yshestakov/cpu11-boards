// SPDX-License-Identifier: MIT
//
// Test bench of wb_ddr3_cc: the cache in wb_clk, the MIG user interface in ui_clk (10 ns), the two clocks with a period ratio that is not a
// multiple (WBP, in ps). A model of the MIG user interface (random app_rdy, app_wdf_rdy and read latency, the command and the data of a write
// are paired, a read after an unfinished write is an error) and a reference memory of bytes; random word and byte reads and writes over 64 KB
// with a cache of 16 lines (so almost every access to another tag evicts a dirty line), random gaps, a reset of the cache side in the middle of
// a miss now and then. Counters: hits, misses, dirty evictions, aborted misses; the run fails if one of them stays 0.
//
`timescale 1ps/1ps
module wb_ddr3_cc_tb;

parameter WBP   = 11719;       // clock period of the SoC in ps (85.33 MHz); ui_clk is 10000
parameter NOPS  = 30000;
parameter SEED  = 1;

reg wb_clk = 0, ui_clk = 0;
always #(WBP/2) wb_clk = ~wb_clk;
always #5000 ui_clk = ~ui_clk;

reg wb_rst = 1, ui_rst = 1;
reg calib = 0;

reg  [21:0] adr;
reg  [15:0] dat_w;
wire [15:0] dat_r;
reg         cyc = 0, stb = 0, we = 0;
reg  [1:0]  sel;
wire        ack;

wire [27:0]  app_addr;
wire [2:0]   app_cmd;
wire         app_en;
reg          app_rdy;
wire [127:0] app_wdf_data;
wire         app_wdf_wren, app_wdf_end;
reg          app_wdf_rdy;
reg  [127:0] app_rd_data;
reg          app_rd_data_valid;
wire [15:0]  app_wdf_mask;
wire [31:0]  cnt_hit, cnt_miss, cnt_evict, cnt_slow;
wire [15:0]  lat_max;

wb_ddr3_cc #(.ADDR_W(22), .CACHE_AW(4)) dut (
   .wb_clk_i(wb_clk), .wb_rst_i(wb_rst), .wb_adr_i(adr), .wb_dat_i(dat_w), .wb_dat_o(dat_r), .wb_cyc_i(cyc), .wb_we_i(we),
   .wb_sel_i(sel), .wb_stb_i(stb), .wb_ack_o(ack),
   .ui_clk_i(ui_clk), .ui_rst_i(ui_rst), .init_calib_complete(calib),
   .app_addr(app_addr), .app_cmd(app_cmd), .app_en(app_en), .app_rdy(app_rdy), .app_wdf_data(app_wdf_data), .app_wdf_mask(app_wdf_mask),
   .app_wdf_wren(app_wdf_wren), .app_wdf_end(app_wdf_end), .app_wdf_rdy(app_wdf_rdy), .app_rd_data(app_rd_data), .app_rd_data_valid(app_rd_data_valid),
   .cnt_hit(cnt_hit), .cnt_miss(cnt_miss), .cnt_evict(cnt_evict), .lat_max(lat_max), .cnt_slow(cnt_slow));

// ---- model of the MIG user interface (ui_clk) -------------------------------------------------------------------------
reg [127:0] mem [0:4095];            // 64 KB, index = app_addr[14:3]
integer     seed = SEED;
integer     i;
initial for (i = 0; i < 4096; i = i + 1) mem[i] = 128'd0;

reg         wcmd_pend, wdat_pend;    // the command or the data of a write taken, the other one not yet
reg [11:0]  wcmd_idx;
reg [127:0] wdat;
integer     rd_cnt;                  // read latency counter
reg [11:0]  rd_idx;
reg         rd_busy;
integer     errors = 0, n_wr_taken = 0, n_rd_taken = 0;

always @(posedge ui_clk)
begin
   app_rdy           <= ($random(seed) & 3) != 0;
   app_wdf_rdy       <= ($random(seed) & 3) != 0;
   app_rd_data_valid <= 1'b0;
   if (app_en && app_rdy)
   begin
      if (app_cmd == 3'b000)
      begin
         if (wcmd_pend) begin errors = errors + 1; $display("ERROR: two write commands"); end
         wcmd_pend <= 1'b1; wcmd_idx <= app_addr[14:3];
         n_wr_taken = n_wr_taken + 1;
      end
      else
      begin
         if (wcmd_pend || wdat_pend || (app_wdf_wren && app_wdf_rdy)) begin errors = errors + 1; $display("ERROR: read after an unfinished write"); end
         rd_busy <= 1'b1; rd_idx <= app_addr[14:3]; rd_cnt <= 2 + ($random(seed) & 15);
         n_rd_taken = n_rd_taken + 1;
      end
   end
   if (app_wdf_wren && app_wdf_rdy)
   begin
      wdat_pend <= 1'b1; wdat <= app_wdf_data;
   end
   // pair a command and the data (they may come in either order or together)
   if ((wcmd_pend || (app_en && app_rdy && app_cmd == 3'b000)) && (wdat_pend || (app_wdf_wren && app_wdf_rdy)))
   begin
      mem[wcmd_pend ? wcmd_idx : app_addr[14:3]] <= wdat_pend ? wdat : app_wdf_data;
      wcmd_pend <= 1'b0; wdat_pend <= 1'b0;
   end
   if (rd_busy)
   begin
      if (rd_cnt == 0)
      begin
         app_rd_data <= mem[rd_idx]; app_rd_data_valid <= 1'b1; rd_busy <= 1'b0;
      end
      else
         rd_cnt <= rd_cnt - 1;
   end
   if (ui_rst) begin wcmd_pend <= 1'b0; wdat_pend <= 1'b0; rd_busy <= 1'b0; end
end

// ---- the master and the reference ---------------------------------------------------------------------------------------
reg [7:0] ref_m [0:65535];
initial for (i = 0; i < 65536; i = i + 1) ref_m[i] = 8'd0;

integer op, gap, k, n_abort = 0, n_rd = 0, n_wr = 0;
reg [15:0] a, exp_w, wv, old_w, new_w;
reg [1:0]  s;
reg [7:0]  tagv;
reg        aborted;
integer    waitc;

task access;
   input [15:0] a_i; input w_i; input [15:0] d_i; input [1:0] s_i;
   begin
      aborted = 0;
      @(posedge wb_clk);
      adr <= {6'd0, a_i[15:1], 1'b0}; we <= w_i; dat_w <= d_i; sel <= w_i ? s_i : 2'b11; cyc <= 1; stb <= 1;
      waitc = 0;
      @(posedge wb_clk);
      while (!ack && !aborted)
      begin
         // a reset of the cache side in the middle of a miss (rarely)
         if (dut.st == 3'd2 && ($random(seed) & 4095) == 0 && waitc > 3)
         begin
            wb_rst <= 1; aborted = 1; n_abort = n_abort + 1;
         end
         waitc = waitc + 1;
         if (waitc > 5000) begin errors = errors + 1; $display("ERROR: no acknowledge, address %h", a_i); aborted = 1; end
         if (!aborted) @(posedge wb_clk);
      end
      cyc <= 0; stb <= 0;
      if (aborted)
      begin
         repeat (3) @(posedge wb_clk);
         wb_rst <= 0;
         repeat (2) @(posedge wb_clk);
         if (w_i)
         begin
            // the reset may have come in the clock in which the line arrived: the write is then done or not done, both are right; read the word back
            old_w = {ref_m[{a_i[15:1], 1'b0} + 1], ref_m[{a_i[15:1], 1'b0}]};
            new_w = old_w;
            if (s_i[0]) new_w[7:0]  = d_i[7:0];
            if (s_i[1]) new_w[15:8] = d_i[15:8];
            @(posedge wb_clk);
            adr <= {6'd0, a_i[15:1], 1'b0}; we <= 0; sel <= 2'b11; cyc <= 1; stb <= 1;
            @(posedge wb_clk);
            while (!ack) @(posedge wb_clk);
            cyc <= 0; stb <= 0;
            if (dat_r !== old_w && dat_r !== new_w) begin errors = errors + 1; $display("ERROR: aborted write %h: %h is neither %h nor %h", a_i, dat_r, old_w, new_w); end
            ref_m[{a_i[15:1], 1'b0}] = dat_r[7:0]; ref_m[{a_i[15:1], 1'b0} + 1] = dat_r[15:8];
         end
      end
      else
      begin
         if (w_i)
         begin
            if (s_i[0]) ref_m[{a_i[15:1], 1'b0}]     = d_i[7:0];
            if (s_i[1]) ref_m[{a_i[15:1], 1'b0} + 1] = d_i[15:8];
            n_wr = n_wr + 1;
         end
         else
         begin
            exp_w = {ref_m[{a_i[15:1], 1'b0} + 1], ref_m[{a_i[15:1], 1'b0}]};
            n_rd = n_rd + 1;
            if (dat_r !== exp_w)
            begin
               errors = errors + 1;
               if (errors < 20) $display("ERROR: read %h = %h, expected %h (op %0d)", a_i, dat_r, exp_w, op);
            end
         end
      end
   end
endtask

initial
begin
   repeat (5) @(posedge ui_clk);
   ui_rst = 0;
   repeat (3) @(posedge wb_clk);
   wb_rst = 0;
   repeat (10) @(posedge ui_clk);
   calib = 1;
   repeat (10) @(posedge wb_clk);
   for (op = 0; op < NOPS; op = op + 1)
   begin
      // addresses: mostly a few tags per index (hits, evictions), sometimes anywhere in 64 KB
      if (($random(seed) & 7) == 0) a = $random(seed); else begin tagv = ($random(seed) & 3) + ((op / 3000) & 3) * 4; a = {tagv, 8'd0} | ($random(seed) & 16'h00FE); end
      wv = $random(seed);
      s  = ($random(seed) & 3);
      if (s == 0) s = 2'b11;
      access(a, ($random(seed) & 1), wv, s);
      gap = $random(seed) & 7;
      if (gap > 4) gap = 0;
      repeat (gap) @(posedge wb_clk);
   end
   // read everything back once more
   for (k = 0; k < 65536; k = k + 2 * 7) access(k[15:0], 0, 16'd0, 2'b11);
   repeat (50) @(posedge wb_clk);
   // the counters of the DUT are cleared by its reset: the numbers are from the model of the MIG (lines read = misses, lines written = dirty evictions)
   $display("accesses %0d (reads %0d, writes %0d), misses %0d, dirty evictions %0d, aborted misses %0d, longest access since the last reset %0d clocks",
            n_rd + n_wr, n_rd, n_wr, n_rd_taken, n_wr_taken, n_abort, lat_max);
   if (n_rd_taken == 0 || n_wr_taken == 0 || n_abort < 5 || n_rd + n_wr <= n_rd_taken) begin errors = errors + 1; $display("ERROR: vacuous"); end
   if (errors == 0) $display("PASS: wb_ddr3_cc (WBP %0d ps)", WBP); else $display("FAIL: %0d errors (WBP %0d ps)", errors, WBP);
   $finish;
end

endmodule
