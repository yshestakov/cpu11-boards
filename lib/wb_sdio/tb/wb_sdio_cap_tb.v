// SPDX-License-Identifier: MIT
//
// wb_sdio_cap_tb - the limit of the SD clock: a write of the divider into the PHY register (register 4, low byte) is raised to DIV_MIN when CLK_HZ is set
// (wb_sdio parameters CLK_HZ and SD_MAX_HZ). Four instances: CLK_HZ = 0 (no limit), 50 MHz (wb_clk_i / 2 = 25 MHz is allowed), 100 MHz (smallest divider 3: 100 / 4 = 25 MHz)
// and 400 MHz (divider 6: 400 / 16 = 25 MHz); the SD clock period is counted on sd_clk_o. Each writes the dividers 0, 1, 2, 3, 4, 5 and 0xFC (high bytes of the word 0x4400 stay), reads the register
// back through the 16-bit bridge and compares. No card: the pins are open. Ends with PASS or FAIL.
//
`timescale 1ns/1ps
module cap_chk #(parameter CLK_HZ = 0, parameter MIN = 0)
(
   input  clk, input rst, output reg done, output reg [31:0] errs, output reg [31:0] n
);
reg  [21:0] adr = 0;
reg  [15:0] dat_i = 0;
wire [15:0] dat_o;
reg         cyc = 0, stb = 0, we = 0;
wire        ack;
wire        sdck;
tri1        sd_cmd;
tri1  [3:0] sd_dat;

wb_sdio #(.ADDR_W(22), .LGFIFO(10), .NUMIO(4), .BSWAP(1), .CSR(1), .CLK_HZ(CLK_HZ), .SD_MAX_HZ(25000000)) dut
(
   .wb_clk_i(clk), .wb_rst_i(rst), .sdclk_i(clk), .wb_adr_i(adr), .wb_dat_i(dat_i), .wb_dat_o(dat_o),
   .wb_cyc_i(cyc), .wb_stb_i(stb), .wb_we_i(we), .wb_sel_i(2'b11), .wb_ack_o(ack),
   .sd_clk_o(sdck), .sd_cmd_io(sd_cmd), .sd_dat_io(sd_dat), .irq_o(), .init_i(1'b0),
   .cp_adr_o(), .cp_dat_o(), .cp_cyc_o(), .cp_stb_o(), .cp_we_o(), .cp_sel_o(), .cp_ack_i(1'b0), .cp_gnt_i(1'b0),
   .m_cyc_i(1'b0), .m_stb_i(1'b0), .m_we_i(1'b0), .m_adr_i(4'h0), .m_dat_i(32'h0), .m_sel_i(4'h0), .m_stall_o(), .m_ack_o(), .m_dat_o()
);

task acc(input w, input [21:0] a, input [15:0] d, output [15:0] q);
begin
   @(posedge clk); adr <= a; dat_i <= d; we <= w; cyc <= 1; stb <= 1;
   @(posedge clk); while (!ack) @(posedge clk);
   q = dat_o; cyc <= 0; stb <= 0; we <= 0;
   @(posedge clk);
end
endtask

integer i, k;
// the period of sd_clk_o in clocks of wb_clk_i: the smallest distance between two rising edges, over a window
integer cnt, pmin;
reg sdck_q;
always @(posedge clk) begin
   sdck_q <= sdck;
   cnt <= cnt + 1;
   if (sdck && !sdck_q) begin if (cnt < pmin) pmin <= cnt; cnt <= 1; end
end
reg [15:0] q, lo;
reg  [7:0] want;
integer want_p;
reg [15:0] ds [0:6];
initial begin
   done = 0; errs = 0; n = 0;
   ds[0] = 0; ds[1] = 1; ds[2] = 2; ds[3] = 3; ds[4] = 4; ds[5] = 5; ds[6] = 16'h00FC;
   wait (!rst); repeat (10) @(posedge clk);
   for (i = 0; i < 7; i = i + 1) begin
      acc(1, 22'h10, ds[i], q);          // low half of the PHY register (latched)
      acc(1, 22'h12, 16'h4400, q);       // high half: the write to the controller
      repeat (4000) @(posedge clk);      // the new divider takes effect at the next edge of the SD clock (the first one is at the slow default divider)
      pmin = 100000; cnt = 0;
      repeat (3000) @(posedge clk);       // measure the SD clock period
      acc(0, 22'h10, 0, lo);
      want = (ds[i][7:0] < MIN) ? MIN : ds[i][7:0];
      if (want < 2) want = 2;            // the controller itself reads 0 and 1 back as 2 (sdckgen.v: the fastest clock is wb_clk_i / 2)
      n = n + 1;
      // sdckgen.v: the period is 2 clocks for the divider 0 .. 2 and 4 (n - 2) clocks from 3 on; with a limit it must not be shorter than CLK_HZ / SD_MAX_HZ clocks
      // (the testbench clock is 50 MHz, CLK_HZ only tells the module what the clock would be: the check is on the ratio)
      want_p = (want <= 2) ? 2 : 4 * (want - 2);
      if (pmin !== want_p) begin errs = errs + 1; $display("FAIL CLK_HZ %0d: divider %0d, SD clock period %0d clocks, want %0d", CLK_HZ, want, pmin, want_p); end
      if (CLK_HZ != 0 && (CLK_HZ / pmin) > 25000000) begin errs = errs + 1; $display("FAIL CLK_HZ %0d: SD clock %0d Hz is over 25 MHz", CLK_HZ, CLK_HZ / pmin); end
      if (lo[7:0] !== want) begin errs = errs + 1; $display("FAIL CLK_HZ %0d: wrote %0d, read %0d, want %0d", CLK_HZ, ds[i], lo[7:0], want); end
   end
   done = 1;
end
endmodule

module wb_sdio_cap_tb;
reg clk = 0, rst = 1;
always #10 clk = ~clk;
initial #200 rst = 0;
wire [3:0] d; wire [31:0] e0, e1, e2, e3, n0, n1, n2, n3;
cap_chk #(0,   0) c0 (clk, rst, d[0], e0, n0);
cap_chk #(50000000,  0) c1 (clk, rst, d[1], e1, n1);
cap_chk #(100000000, 3) c2 (clk, rst, d[2], e2, n2);
cap_chk #(400000000, 6) c3 (clk, rst, d[3], e3, n3);
initial begin
   #8000000;
   $display("FAIL timeout");
   $finish;
end
always @(posedge clk) if (&d) begin
   if (e0 + e1 + e2 + e3 == 0) $display("PASS wb_sdio_cap_tb: %0d register reads, 0 errors", n0 + n1 + n2 + n3);
   else $display("FAIL wb_sdio_cap_tb: %0d errors", e0 + e1 + e2 + e3);
   $finish;
end
endmodule
