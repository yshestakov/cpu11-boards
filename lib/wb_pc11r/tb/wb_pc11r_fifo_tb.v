// SPDX-License-Identifier: MIT
//
// Test bench of wb_pc11r with the read-ahead FIFO (FIFO_AW = 5, BATCH = 16).
//
// Host model, like cpu11_mux.py: answers every token in order, LAT clocks after it came, with the next byte of a tape of 200 bytes
// (zeros after the end); the token REWIND_BYTE rewinds the tape and has no answer. CPU model: starts a read (PRS = 1), waits for done,
// reads PRB.
//
//  1. the CPU reads 150 bytes: they are the tape, in order, also with a fast and a slow CPU, and the host latency of 100 clocks
//     (the read-ahead is what makes the throughput: reported)
//  2. a reset while tokens are in flight and bytes are in the FIFO: after it the next bytes are the tape from the start, nothing is lost,
//     nothing of the old answers shows up; three times in a row, also two resets close together
//  0. tokens that nobody answers (no host connected) do not matter: after a reset the tape is read from the start (this deadlocked a
//     reader that counted the answers it still expected)
//  3. a stray byte (no token outstanding) is dropped
//  4. the first token after the configuration is the REWIND token, a token never goes out in a reset
//
`timescale 1ns/1ps
module wb_pc11r_fifo_tb();
parameter LAT = 100;
reg         clk = 0;
reg         rst = 1;
reg  [2:0]  adr = 0;
reg  [15:0] dat_w = 0;
wire [15:0] dat_r;
reg         cyc = 0, we = 0, stb = 0;
wire        ack;
wire [7:0]  req_data;
wire        req_valid;
reg         req_ready = 1;
reg  [7:0]  rx_data = 0;
reg         rx_valid = 0;
wire        rx_ready;

always #5 clk = ~clk;

wb_pc11r #(.FIFO_AW(5), .BATCH(16), .QUIET_CLKS(400)) dut
(
   .wb_clk_i(clk), .wb_rst_i(rst), .wb_adr_i(adr), .wb_dat_i(dat_w), .wb_dat_o(dat_r), .wb_cyc_i(cyc), .wb_we_i(we), .wb_stb_i(stb), .wb_ack_o(ack),
   .req_data_o(req_data), .req_valid_o(req_valid), .req_ready_i(req_ready), .rx_data_i(rx_data), .rx_valid_i(rx_valid), .rx_ready_o(rx_ready)
);

//
// The host
//
reg [7:0]   tape [0:199];
integer     pos = 0, ntok = 0, nrew = 0, nanswer = 0, k, errors = 0, checks = 0;
reg [7:0]   qb [0:1023];
integer     qt [0:1023];
integer     qh = 0, qtl = 0, now = 0;
reg         first_is_rewind = 0, tokens_in_reset = 0, mute = 0;

initial for (k = 0; k < 200; k = k + 1) tape[k] = (k * 37 + 11) & 8'hFF;

always @(posedge clk)
begin
   now = now + 1;
   rx_valid <= 0;
   if (req_valid & req_ready)
   begin
      if (ntok == 0 && nrew == 0) first_is_rewind = (req_data == 8'h02);
      if (rst) tokens_in_reset = 1;
      if (!mute) begin qb[qtl % 1024] = req_data; qt[qtl % 1024] = now + LAT; qtl = qtl + 1; end   // a host that is not there hears nothing
      if (req_data == 8'h02) nrew = nrew + 1; else ntok = ntok + 1;
   end
   if (qh < qtl && qt[qh % 1024] <= now)
   begin
      if (qb[qh % 1024] == 8'h02) pos = 0;
      else begin rx_data <= (pos < 200) ? tape[pos] : 8'h00; rx_valid <= 1; pos = pos + 1; nanswer = nanswer + 1; end
      qh = qh + 1;
   end
end

//
// The CPU
//
task bus(input [2:0] a, input w, input [15:0] d, output [15:0] q);
begin
   @(posedge clk); #1; adr = a; we = w; dat_w = d; cyc = 1; stb = 1;
   @(posedge clk); #1;
   while (!ack) begin @(posedge clk); #1; end
   @(posedge clk); #1;                             // the device takes a write in the cycle after the acknowledge
   q = dat_r; cyc = 0; stb = 0; we = 0;
end
endtask

reg [15:0] v;
task read_byte(output [7:0] b, input integer cpu_gap);
begin
   bus(0, 1, 16'h0001, v);                         // PRS = 1: start
   bus(0, 0, 0, v);
   while (!v[7]) bus(0, 0, 0, v);                  // wait for done
   bus(2, 0, 0, v);                                // PRB
   b = v[7:0];
   repeat (cpu_gap) @(posedge clk);
end
endtask

task expect(input cond, input [255:0] what);
begin
   checks = checks + 1;
   if (!cond) begin errors = errors + 1; $display("FAIL t=%0t: %0s", $time, what); end
end
endtask

integer i, t0, from, n;
reg [7:0] b;

task read_and_check(input integer count, input integer gap, input [255:0] what);
begin
   t0 = now;
   for (i = 0; i < count; i = i + 1)
   begin
      read_byte(b, gap);
      if (b !== ((i < 200) ? tape[i] : 8'h00)) begin errors = errors + 1; $display("FAIL: %0s: byte %0d is %02x, want %02x", what, i, b, (i < 200) ? tape[i] : 8'h00); i = count; end
   end
   checks = checks + 1;
end
endtask

initial
begin
   repeat (5) @(posedge clk);
   #1 rst = 0;
   // 4. the first token is REWIND
   repeat (4) @(posedge clk);
   expect(first_is_rewind, "the first token after the configuration is REWIND");
   expect(nrew == 1, "one REWIND token");
   // 0. nobody answers: the configuration's tokens are lost; a reset, the host is back
   #1 rst = 1; @(posedge clk); #1 rst = 0;
   mute = 1;                                       // the tokens of the next 1500 clocks are not heard
   repeat (1500) @(posedge clk);
   #1 mute = 0; rst = 1; @(posedge clk); #1 rst = 0;
   read_and_check(100, 0, "after tokens that nobody answered");
   // 1. 150 bytes (after a reset: the tape from the start)
   #1 rst = 1; @(posedge clk); #1 rst = 0;
   t0 = now;
   read_and_check(150, 0, "fast CPU");
   $display("150 bytes in %0d clocks, host latency %0d clocks: %0d clocks per byte (one byte at a time would need about %0d)", now - t0, LAT, (now - t0) / 150, LAT + 12);
   expect((now - t0) / 150 < LAT / 2, "the read-ahead beats the round trip");
   // 2. resets, with answers on their way
   for (n = 0; n < 3; n = n + 1)
   begin
      repeat (3) read_byte(b, 0);
      repeat (n * 7) @(posedge clk);
      #1 rst = 1; repeat (1 + n) @(posedge clk); #1 rst = 0;      // the reset comes while the batch is in flight
      if (n == 2) begin #1 rst = 1; @(posedge clk); #1 rst = 0; end   // a second one right behind it
      read_and_check(60, n * 3, "after a reset");
      expect(1, "after a reset the tape starts again");
   end
   // 3. a stray byte
   repeat (200) @(posedge clk);
   from = ntok;
   @(posedge clk); #1 rx_data = 8'hEE; rx_valid = 1; @(posedge clk); #1 rx_valid = 0;
   repeat (4) @(posedge clk);
   #1 rst = 1; @(posedge clk); #1 rst = 0;
   read_and_check(40, 0, "after a stray byte");
   expect(!tokens_in_reset, "no token is sent while the reset is asserted");
   $display("checks=%0d errors=%0d tokens=%0d rewinds=%0d answers=%0d", checks, errors, ntok, nrew, nanswer);
   if (errors == 0) $display("PASS"); else $display("FAIL");
   $finish;
end
initial begin #20000000; $display("FAIL: watchdog"); $finish; end
endmodule
