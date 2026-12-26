// SPDX-License-Identifier: MIT
//
// Test bench of wb_pc11r: registers, one request token per read, answers, the bootstrap
// loader's access pattern (INC @PRS, TSTB @PRS, read PRB) and reset.
//
`timescale 1ns / 1ps
module wb_pc11r_tb;

reg         clk = 0, rst = 1;
always #5 clk = ~clk;

reg  [2:0]  adr = 0;
reg  [15:0] dat = 0;
reg         cyc = 0, stb = 0, we = 0;
wire [15:0] dat_o;
wire        ack_o;
wire [7:0]  req_data;
wire        req_valid, rx_ready;
reg         req_ready = 1;
reg  [7:0]  rx_data = 0;
reg         rx_valid = 0;

wb_pc11r #(.REQ_BYTE(8'h01)) dut (
   .wb_clk_i(clk), .wb_rst_i(rst), .wb_adr_i(adr), .wb_dat_i(dat), .wb_dat_o(dat_o),
   .wb_cyc_i(cyc), .wb_we_i(we), .wb_stb_i(stb), .wb_ack_o(ack_o),
   .req_data_o(req_data), .req_valid_o(req_valid), .req_ready_i(req_ready),
   .rx_data_i(rx_data), .rx_valid_i(rx_valid), .rx_ready_o(rx_ready));

integer errors = 0, checks = 0, tokens = 0;
task expect(input cond, input [255:0] what);
begin
   checks = checks + 1;
   if (!cond) begin errors = errors + 1; $display("FAIL t=%0t: %0s", $time, what); end
end
endtask

always @(posedge clk) if (req_valid && req_ready) begin tokens = tokens + 1; if (req_data !== 8'h01) $display("FAIL: token %h", req_data); end

reg [15:0] rd;
task wb_write(input [2:0] a, input [15:0] d);
begin
   @(negedge clk); adr = a; dat = d; we = 1; cyc = 1; stb = 1;
   @(posedge ack_o); @(posedge clk); @(negedge clk); cyc = 0; stb = 0; we = 0; @(negedge clk);
end
endtask
task wb_read(input [2:0] a);
begin
   @(negedge clk); adr = a; we = 0; cyc = 1; stb = 1;
   @(posedge ack_o); rd = dat_o; @(posedge clk); @(negedge clk); cyc = 0; stb = 0; @(negedge clk);
end
endtask
task idle(input integer n); begin repeat (n) @(negedge clk); end endtask
task host_byte(input [7:0] b);       // the host answers
begin @(negedge clk); rx_data = b; rx_valid = 1; @(posedge clk); while (!rx_ready) @(posedge clk); @(negedge clk); rx_valid = 0; end
endtask

integer i, t0;
reg [7:0] got [0:7];
initial
begin
   idle(4); rst = 0; idle(3);
   wb_read(3'd0); expect(rd == 16'h0000, "PRS after reset is 0");
   wb_read(3'd2); expect(rd == 16'h0000, "PRB after reset is 0");
   // a write without the enable bit starts nothing, the interrupt enable bit is stored
   wb_write(3'd0, 16'o000100); wb_read(3'd0); expect(rd == 16'o000100, "IE stored, not busy");
   idle(5); expect(tokens == 0, "no token without a start");
   wb_write(3'd0, 16'o000000);
   // read with no byte waiting: busy, one token
   wb_write(3'd0, 16'o000001);
   idle(5); wb_read(3'd0); expect(rd == 16'o004000, "busy after the start (PRS = 4000)");
   expect(tokens == 1, "one request token");
   wb_write(3'd0, 16'o000001); wb_write(3'd0, 16'o000001); idle(5);   // enable while busy
   expect(tokens == 1, "enable while busy gives no second token");
   host_byte(8'h5A); idle(3);
   wb_read(3'd0); expect(rd == 16'o000200, "done after the byte (PRS = 200)");
   wb_read(3'd2); expect(rd == 16'h005A, "PRB holds the byte");
   wb_read(3'd0); expect(rd == 16'o000000, "reading PRB cleared done");
   wb_write(3'd2, 16'h00FF); wb_read(3'd2); expect(rd == 16'h005A, "PRB is read only");
   // a byte that is already waiting needs no token
   t0 = tokens;
   @(negedge clk); rx_data = 8'hA7; rx_valid = 1;                    // the host sent it before anybody asked
   idle(4);
   wb_write(3'd0, 16'o000001); idle(4);
   wb_read(3'd0); expect(rd[7] == 1'b1 && rd[11] == 1'b0, "done at once with a waiting byte");
   @(negedge clk); rx_valid = 0;
   wb_read(3'd2); expect(rd == 16'h00A7, "the waiting byte was read");
   expect(tokens == t0, "no token for a waiting byte");
   // the bootstrap loader: INC @PRS, wait for done, read PRB, 6 times, the host answers each token
   t0 = tokens;
   for (i = 0; i < 6; i = i + 1)
   begin
      wb_read(3'd0); wb_write(3'd0, rd + 16'd1);                     // INC @PRS
      idle(2);
      wb_read(3'd0);                                                  // TSTB @PRS
      expect(rd[11] == 1'b1 && rd[7] == 1'b0, "busy while waiting for the host");
      host_byte(8'hC0 + i);
      idle(2); wb_read(3'd0); expect(rd[7] == 1'b1, "done after the answer");
      wb_read(3'd2); got[i] = rd[7:0];
   end
   expect(tokens == t0 + 6, "one token per byte");
   for (i = 0; i < 6; i = i + 1) expect(got[i] == 8'hC0 + i, "bytes in order");
   // INC when done is set: PRS = 0200 + 1 starts a read and clears done
   wb_write(3'd0, 16'o000001); host_byte(8'h11); idle(2);            // done = 1
   wb_read(3'd0); wb_write(3'd0, rd + 16'd1);
   idle(2); wb_read(3'd0); expect(rd[7] == 1'b0 && rd[11] == 1'b1, "INC with done set starts a new read");
   // reset while busy
   rst = 1; idle(3); rst = 0; idle(3);
   wb_read(3'd0); expect(rd == 16'h0000, "reset clears busy");
   idle(5); expect(rx_ready == 1'b0, "not ready for bytes when idle");
   $display("checks=%0d errors=%0d tokens=%0d", checks, errors, tokens);
   if (errors == 0) $display("PASS"); else $display("FAIL");
   $finish;
end
initial begin #20000000; $display("FAIL timeout"); $finish; end
endmodule
