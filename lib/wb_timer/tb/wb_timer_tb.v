// SPDX-License-Identifier: MIT
`timescale 1ns/1ps
// wb_timer: atomic read, clear on write, the bus cycle counter, KHZ
module wb_timer_tb;
reg clk = 0, rst = 1;
reg [21:0] adr = 0; reg [15:0] dat = 0; reg stb = 0, we = 0, bus = 0;
wire [15:0] q; wire ack;
integer errors = 0;
wb_timer #(.ADDR_W(22), .SYSCLK(50000000)) dut
 (.wb_clk_i(clk), .wb_rst_i(rst), .wb_adr_i(adr), .wb_dat_i(dat), .wb_dat_o(q), .wb_cyc_i(stb), .wb_stb_i(stb),
  .wb_we_i(we), .wb_sel_i(2'b11), .wb_ack_o(ack), .bus_cycle_i(bus));
always #10 clk = ~clk;

reg [15:0] r;
task rd(input [21:0] a); begin
   @(negedge clk); adr = a; we = 0; stb = 1; #1 r = q; if (!ack) begin errors = errors + 1; $display("FAIL: no ack"); end
   @(negedge clk); stb = 0;
end endtask
task wr(input [21:0] a, input [15:0] d); begin
   @(negedge clk); adr = a; dat = d; we = 1; stb = 1; @(negedge clk); stb = 0; we = 0;
end endtask

reg [31:0] c, b;
initial begin
   repeat (3) @(negedge clk); rst = 0;
   // run to a value with a carry out of the low word: set the counter near 0xFFFF by waiting (65534 clocks)
   repeat (65530) @(negedge clk);
   rd(0); c[15:0] = r; rd(22'o2); c[31:16] = r;
   $display("CLK = %h", c);
   if (c[31:16] !== 16'h0000 && c[31:16] !== 16'h0001) begin errors = errors + 1; $display("FAIL: high word"); end
   // atomic: the low word read just below the wrap, the high word read after it must still be that of the low read
   repeat (20) @(negedge clk);
   rd(0); c[15:0] = r; repeat (70000) @(negedge clk); rd(22'o2); c[31:16] = r;
   $display("atomic: low %h, latched high %h", c[15:0], c[31:16]);
   if (c[31:16] !== 16'h0001) begin errors = errors + 1; $display("FAIL: latched high word not 1"); end
   // bus counter
   wr(0, 0);
   repeat (3) @(negedge clk);
   repeat (10) begin bus = 1; @(negedge clk); bus = 0; @(negedge clk); end
   rd(22'o4); b[15:0] = r; rd(22'o6); b[31:16] = r;
   $display("BUS = %h", b);
   if (b !== 32'd10) begin errors = errors + 1; $display("FAIL: BUS != 10"); end
   // clear: the clock counter is small again
   rd(0);
   if (r > 16'd60) begin errors = errors + 1; $display("FAIL: CLK not cleared, %0d", r); end
   // KHZ
   rd(22'o10); if (r !== 16'd50000) begin errors = errors + 1; $display("FAIL: KHZ %0d", r); end
   // the odd byte address reads the same register
   rd(1); $display("byte 1: %h", r);
   $display("%0d errors", errors);
   if (errors) $display("FAIL"); else $display("PASS");
   $finish;
end
endmodule
