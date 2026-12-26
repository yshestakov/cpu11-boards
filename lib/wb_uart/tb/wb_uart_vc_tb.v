// SPDX-License-Identifier: MIT
//
// Test bench of wb_uart_vc: register behaviour against wb_uart (reset state and
// the read/write bits), then the stream side - transmit pacing, receive, overrun,
// interrupts, maintenance loopback, the character time.
//
`timescale 1ns / 1ps
module wb_uart_vc_tb;

localparam REFCLK = 10000000;
localparam BAUD   = 100000;           // 100 clocks per bit, 1000 per 10-bit character
localparam CHAR   = 1000;

reg         clk = 0, rst = 1;
reg  [2:0]  adr = 0;
reg  [15:0] dat = 0;
reg         cyc = 0, stb = 0, we = 0;
always #50 clk = ~clk;

// device under test
wire [15:0] dat_o;
wire        ack_o, txi, rxi;
wire [7:0]  tx_data;
wire        tx_valid, rx_ready;
reg         tx_ready = 1, rx_valid = 0, tx_ack = 0, rx_ack = 0;
reg  [7:0]  rx_data = 0;

wb_uart_vc #(.REFCLK(REFCLK), .BAUD(BAUD), .CHAR_BITS(10)) dut (
   .wb_clk_i(clk), .wb_rst_i(rst), .wb_adr_i(adr), .wb_dat_i(dat), .wb_dat_o(dat_o),
   .wb_cyc_i(cyc), .wb_we_i(we), .wb_stb_i(stb), .wb_ack_o(ack_o),
   .tx_data_o(tx_data), .tx_valid_o(tx_valid), .tx_ready_i(tx_ready),
   .rx_data_i(rx_data), .rx_valid_i(rx_valid), .rx_ready_o(rx_ready),
   .tx_irq_o(txi), .tx_ack_i(tx_ack), .rx_irq_o(rxi), .rx_ack_i(rx_ack));

// reference: the serial wb_uart, only for the register view
wire [15:0] dat_r;
wire        ack_r, txd_r;
wb_uart #(.REFCLK(REFCLK)) ref (
   .wb_clk_i(clk), .wb_rst_i(rst), .wb_adr_i(adr), .wb_dat_i(dat), .wb_dat_o(dat_r),
   .wb_cyc_i(cyc), .wb_we_i(we), .wb_stb_i(stb), .wb_ack_o(ack_r),
   .tx_dat_o(txd_r), .tx_cts_i(1'b0), .rx_dat_i(1'b1), .rx_dtr_o(),
   .tx_irq_o(), .tx_ack_i(1'b0), .rx_irq_o(), .rx_ack_i(1'b0),
   .cfg_bdiv(16'd0), .cfg_nbit(2'b11), .cfg_nstp(1'b0), .cfg_pena(1'b0), .cfg_podd(1'b0));

integer errors = 0, checks = 0;
task expect(input cond, input [255:0] what);
begin
   checks = checks + 1;
   if (!cond) begin errors = errors + 1; $display("FAIL t=%0t: %0s", $time, what); end
end
endtask

reg [15:0] rd, rd_ref;
task wb_write(input [2:0] a, input [15:0] d);
begin
   @(negedge clk); adr = a; dat = d; we = 1; cyc = 1; stb = 1;
   @(posedge ack_o); @(posedge clk); @(negedge clk); cyc = 0; stb = 0; we = 0;
   @(negedge clk);
end
endtask
task wb_read(input [2:0] a);
begin
   @(negedge clk); adr = a; we = 0; cyc = 1; stb = 1;
   @(posedge ack_o); rd = dat_o; rd_ref = dat_r; @(posedge clk); @(negedge clk); cyc = 0; stb = 0;
   @(negedge clk);
end
endtask
task idle(input integer n); begin repeat (n) @(negedge clk); end endtask

// stream monitor on the transmit side
integer tx_count = 0, t_first = 0, t_second = 0;
reg [7:0] tx_log [0:15];
always @(posedge clk)
   if (tx_valid && tx_ready)
   begin
      tx_log[tx_count] = tx_data;
      if (tx_count == 0) t_first = $time;
      if (tx_count == 1) t_second = $time;
      tx_count = tx_count + 1;
   end

task rx_send(input [7:0] b);
begin
   @(negedge clk); rx_data = b; rx_valid = 1;
   while (!rx_ready) @(negedge clk);
   @(negedge clk); rx_valid = 0;
end
endtask

integer t0, t1, i, rxi_seen, txi_seen;
always @(posedge clk) begin if (rxi) rxi_seen = rxi_seen + 1; if (txi) txi_seen = txi_seen + 1; end

initial
begin
   rxi_seen = 0; txi_seen = 0;
   idle(5); rst = 0; idle(5);
   //
   // Register view against wb_uart
   //
   wb_read(3'd0); expect(rd === rd_ref, "RCSR after reset equals wb_uart");
   wb_read(3'd2); expect(rd === rd_ref, "RBUF after reset equals wb_uart");
   wb_read(3'd4); expect(rd === rd_ref && rd[7], "XCSR after reset equals wb_uart, ready");
   wb_write(3'd0, 16'o000100); wb_read(3'd0); expect(rd === rd_ref && rd[6], "RCSR interrupt enable bit");
   wb_write(3'd4, 16'o000104); wb_read(3'd4); expect(rd === rd_ref, "XCSR IE and maintenance bits equal wb_uart");
   wb_write(3'd4, 16'o000000); wb_write(3'd0, 16'o000000);
   //
   // Transmit: two bytes, paced one character time apart
   //
   wb_write(3'd6, 16'h0041);
   idle(3);
   wb_read(3'd4); expect(rd[7], "XCSR ready again once the byte has left XBUF");
   wb_write(3'd6, 16'h0042);
   wb_read(3'd4); expect(!rd[7], "XCSR not ready while the second byte waits");
   idle(CHAR + 50);
   expect(tx_count == 2 && tx_log[0] == 8'h41 && tx_log[1] == 8'h42, "stream got A then B");
   $display("char spacing %0d ns, expected %0d", t_second - t_first, CHAR*100);
   expect((t_second - t_first) == CHAR*100, "two characters are one character time apart");
   wb_read(3'd4); expect(rd[7], "XCSR ready after both");
   //
   // Stream stall: ready low holds the byte
   //
   tx_ready = 0; wb_write(3'd6, 16'h0043); idle(CHAR + 100);
   expect(tx_count == 2, "no byte while the stream is not ready");
   wb_read(3'd4); expect(!rd[7], "XCSR stays busy while stalled");
   tx_ready = 1; idle(10);
   expect(tx_count == 3 && tx_log[2] == 8'h43, "byte goes out when the stream is ready");
   idle(CHAR + 50);
   //
   // Receive, overrun, read clears
   //
   rx_send(8'h58);
   idle(5);
   wb_read(3'd0); expect(rd[7] && !rd[12], "RCSR done after a byte");
   wb_read(3'd2); expect(rd[7:0] == 8'h58, "RBUF holds X");
   wb_read(3'd0); expect(!rd[7], "RCSR done cleared by reading RBUF");
   rx_send(8'h59); rx_send(8'h5A);
   idle(5);
   wb_read(3'd0); expect(rd[7] && rd[12], "RCSR overrun when a byte is not read");
   wb_read(3'd2); expect(rd[7:0] == 8'h5A, "RBUF holds the last byte");
   wb_read(3'd0); expect(!rd[7] && !rd[12], "flags cleared by the read");
   // receive pacing: ready is low for a character time after a byte
   rx_data = 8'h31; rx_valid = 1; @(negedge clk); @(negedge clk);
   expect(rx_valid && !rx_ready, "stream ready low during the character time");
   rx_valid = 0; idle(CHAR + 10); wb_read(3'd2);
   //
   // Interrupts
   //
   wb_write(3'd0, 16'o000100);                       // RX interrupt enable
   rxi_seen = 0; rx_send(8'h4D); idle(10);
   expect(rxi_seen > 0, "receiver interrupt request");
   @(negedge clk); rx_ack = 1; @(negedge clk); rx_ack = 0; idle(5);
   expect(!rxi, "receiver request cleared by the acknowledge");
   wb_read(3'd2);
   wb_write(3'd0, 16'o000000);
   txi_seen = 0; wb_write(3'd4, 16'o000100);         // TX interrupt enable
   idle(10); expect(txi_seen > 0, "transmitter interrupt request when ready");
   @(negedge clk); tx_ack = 1; @(negedge clk); tx_ack = 0; idle(5);
   expect(!txi, "transmitter request cleared by the acknowledge");
   wb_write(3'd4, 16'o000000);
   //
   // Maintenance mode: the byte comes back, nothing goes out
   //
   t0 = tx_count;
   idle(CHAR + 50);                                  // let the receiver pacing run out
   wb_write(3'd4, 16'o000004);
   wb_write(3'd6, 16'h0055); idle(20);
   wb_read(3'd0); expect(rd[7], "loopback: receiver done");
   wb_read(3'd2); expect(rd[7:0] == 8'h55, "loopback: byte returned");
   expect(tx_count == t0, "loopback: nothing on the stream");
   wb_write(3'd4, 16'o000000);
   $display("checks=%0d errors=%0d tx_bytes=%0d", checks, errors, tx_count);
   if (errors == 0) $display("PASS"); else $display("FAIL");
   $finish;
end
initial begin #200000000; $display("FAIL timeout"); $finish; end
endmodule
