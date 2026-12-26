// SPDX-License-Identifier: MIT
`timescale 1ns/1ps
// wb_hostmem against a behavioural Wishbone RAM (64K words, acknowledge after 3 clocks, one fault injectable)
module wb_hostmem_tb;
reg clk = 1'b0;
always #5 clk = ~clk;
reg rst = 1'b1;

reg  [7:0] rx_data = 8'd0;
reg        rx_valid = 1'b0;
wire       rx_ready;
wire [7:0] tx_data;
wire       tx_valid;
wire [27:0] wb_adr;
wire [15:0] wb_dat_o;
reg  [15:0] wb_dat_i = 16'd0;
wire        wb_cyc, wb_stb, wb_we;
wire [1:0]  wb_sel;
reg         wb_ack = 1'b0;
wire        busy;

wb_hostmem #(.ADDR_W(28), .TX_GAP(6)) dut (
   .clk(clk), .rst(rst),
   .rx_data_i(rx_data), .rx_valid_i(rx_valid), .rx_ready_o(rx_ready),
   .tx_data_o(tx_data), .tx_valid_o(tx_valid),
   .wb_adr_o(wb_adr), .wb_dat_o(wb_dat_o), .wb_dat_i(wb_dat_i), .wb_cyc_o(wb_cyc), .wb_stb_o(wb_stb),
   .wb_we_o(wb_we), .wb_sel_o(wb_sel), .wb_ack_i(wb_ack),
   .calib_i(1'b1), .hit_i(32'h11223344), .miss_i(32'h55667788), .evict_i(32'h99AABBCC), .lat_max_i(16'h0123), .slow_i(32'h0A0B0C0D), .busy_o(busy));

// the memory
reg [15:0] mem [0:65535];
reg [27:0] fault_adr = 28'hFFFFFFF;
integer    lat;
integer    i;
initial for (i = 0; i < 65536; i = i + 1) mem[i] = 16'h0000;
always @(posedge clk)
begin
   wb_ack <= 1'b0;
   if (wb_cyc && wb_stb && !wb_ack)
   begin
      lat <= lat + 1;
      if (lat == 2)
      begin
         lat <= 0;
         wb_ack <= 1'b1;
         if (wb_we) mem[wb_adr[16:1]] <= wb_dat_o;
         else       wb_dat_i <= mem[wb_adr[16:1]] ^ ((wb_adr == fault_adr) ? 16'h0100 : 16'h0000);
      end
   end
   else lat <= 0;
end
initial lat = 0;

// the reply bytes
reg [7:0] rxb [0:1023];
integer   nrx = 0;
always @(posedge clk) if (tx_valid) begin rxb[nrx] <= tx_data; nrx <= nrx + 1; end

integer errors = 0;
task check;
   input cond;
   input [255:0] what;
   begin
      if (!cond) begin errors = errors + 1; $display("FAIL: %0s", what); end
   end
endtask

task send;
   input [7:0] b;
   begin
      @(posedge clk); #1;
      rx_data = b; rx_valid = 1'b1;
      @(posedge clk);
      while (!rx_ready) @(posedge clk);
      #1 rx_valid = 1'b0;
   end
endtask
task send32;
   input [31:0] v;
   begin send(v[7:0]); send(v[15:8]); send(v[23:16]); send(v[31:24]); end
endtask
task send16;
   input [15:0] v;
   begin send(v[7:0]); send(v[15:8]); end
endtask
task wait_idle;
   input integer expected;       // reply bytes expected
   integer t;
   begin
      t = 0;
      while (nrx < expected && t < 200000) begin @(posedge clk); t = t + 1; end
      if (nrx != expected) begin errors = errors + 1; $display("FAIL: %0d reply bytes, expected %0d", nrx, expected); end
      repeat (20) @(posedge clk);
   end
endtask

integer k;
reg [31:0] e, fa, wc, rc;
reg [15:0] fv;
initial
begin
   repeat (5) @(posedge clk); rst = 1'b0; repeat (5) @(posedge clk);

   // I: info
   nrx = 0; send("I"); wait_idle(23);
   check(rxb[0] == "D" && rxb[1] == "3" && rxb[2] == 8'h01 && rxb[3] == 8'd28, "info header");
   check({rxb[7], rxb[6], rxb[5], rxb[4]} == 32'h11223344, "info hits");
   check({rxb[11], rxb[10], rxb[9], rxb[8]} == 32'h55667788, "info misses");
   check({rxb[15], rxb[14], rxb[13], rxb[12]} == 32'h99AABBCC && rxb[22] == "k", "info evictions and k");
   check({rxb[17], rxb[16]} == 16'h0123 && {rxb[21], rxb[20], rxb[19], rxb[18]} == 32'h0A0B0C0D, "info latency");

   // W: 5 words at 0x100, R them back
   nrx = 0; send("W"); send32(32'h100); send16(16'd5);
   for (k = 0; k < 5; k = k + 1) send16(16'hA500 + k);
   wait_idle(1); check(rxb[0] == "k", "W reply k");
   check(mem[16'h80] == 16'hA500 && mem[16'h84] == 16'hA504, "W memory content");
   nrx = 0; send("R"); send32(32'h100); send16(16'd5); wait_idle(11);
   for (k = 0; k < 5; k = k + 1) check({rxb[2*k+1], rxb[2*k]} == 16'hA500 + k, "R data");
   check(rxb[10] == "k", "R reply k");

   // W and R with n = 0
   nrx = 0; send("W"); send32(32'h0); send16(16'd0); wait_idle(1); check(rxb[0] == "k", "W n=0");
   nrx = 0; send("R"); send32(32'h0); send16(16'd0); wait_idle(1); check(rxb[0] == "k", "R n=0");

   // T: 200 words from 0x1000 stride 3, seed 0x1234, no errors
   nrx = 0; send("T"); send32(32'h1000); send32(32'd200); send32(32'd3); send16(16'h1234); send(8'h00);
   wait_idle(20);
   e = {rxb[4], rxb[3], rxb[2], rxb[1]}; wc = {rxb[14], rxb[13], rxb[12], rxb[11]}; rc = {rxb[18], rxb[17], rxb[16], rxb[15]};
   check(rxb[0] == "T" && rxb[19] == "k", "T reply frame");
   check(e == 32'd0, "T no errors");
   check(wc >= 32'd200*4 && rc >= 32'd200*4 && wc < 32'd200*12 && rc < 32'd200*12, "T clock counts");
   $display("T: errors %0d, write clocks %0d, read clocks %0d (200 words, 3 clock memory)", e, wc, rc);
   check(mem[(16'h1000 + 2*3*7)/2] == dut.hash16(28'h1000 + 28'd2*3*7, 16'h1234), "T pattern in memory");

   // T with a fault injected at the 10th word: one error, with its address and value
   fault_adr = 28'h1000 + 28'd2*3*9;
   nrx = 0; send("T"); send32(32'h1000); send32(32'd200); send32(32'd3); send16(16'h1234); send(8'h00);
   wait_idle(20);
   e = {rxb[4], rxb[3], rxb[2], rxb[1]}; fa = {rxb[8], rxb[7], rxb[6], rxb[5]}; fv = {rxb[10], rxb[9]};
   check(e == 32'd1, "T finds the injected fault");
   check(fa == 32'h1000 + 32'd2*3*9, "T first error address");
   check(fv == (dut.hash16(28'h1000 + 28'd2*3*9, 16'h1234) ^ 16'h0100), "T first error value");
   fault_adr = 28'hFFFFFFF;

   // T write only, then read only (retention style), a different seed must fail everywhere
   nrx = 0; send("T"); send32(32'h2000); send32(32'd50); send32(32'd1); send16(16'h0BAD); send(8'h02); wait_idle(20);
   check({rxb[4], rxb[3], rxb[2], rxb[1]} == 32'd0 && rxb[15] == 8'd0, "T write only");
   nrx = 0; send("T"); send32(32'h2000); send32(32'd50); send32(32'd1); send16(16'h0BAD); send(8'h01); wait_idle(20);
   check({rxb[4], rxb[3], rxb[2], rxb[1]} == 32'd0 && rxb[11] == 8'd0, "T read only, same seed");
   nrx = 0; send("T"); send32(32'h2000); send32(32'd50); send32(32'd1); send16(16'h0BAE); send(8'h01); wait_idle(20);
   $display("other seed: errors %0d (expected 50), first addr %h", {rxb[4], rxb[3], rxb[2], rxb[1]}, {rxb[8], rxb[7], rxb[6], rxb[5]});
   check({rxb[4], rxb[3], rxb[2], rxb[1]} == 32'd50, "T read only, other seed: all 50 words differ");

   // an unknown byte is ignored, the next command works
   nrx = 0; send(8'h7F); send("I"); wait_idle(23); check(rxb[0] == "D", "unknown byte ignored");

   if (errors == 0) $display("WB_HOSTMEM TEST PASSED"); else $display("WB_HOSTMEM TEST FAILED: %0d errors", errors);
   $finish;
end
initial begin #50000000; $display("WB_HOSTMEM TEST FAILED: timeout"); $finish; end
endmodule
