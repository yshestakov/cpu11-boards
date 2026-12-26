// SPDX-License-Identifier: MIT
//
// Test bench of wb_soc with MUX = 1 and DEBUG = 1: the debug module on channel 4 of the serial link, driven like the host does it
// (bytes of the frames, ESC doubled in the data). The vm2 runs lib/soc/tst/dbg_vm2.mem:
//  1. the host selects channel 4, asks ID, enables the module, waits for the BPT (polling STATUS), reads PC and a register
//  2. the console (channel 0) still prints the banner of the test program: the channels do not disturb each other
//
`timescale 1ns / 100ps

`ifndef WB_TB_TIME_LIMIT
`define WB_TB_TIME_LIMIT 20000000
`endif

module wb_soc_dbg_mux_tb();

localparam SYSCLK    = 100000000;
localparam LINK_BAUD = 921600;
localparam BIT_CLKS  = SYSCLK/LINK_BAUD;
localparam ESC       = 8'h10;
localparam TXT       = 4096;

reg         clk;
wire        sys_us, sys_ms, sys_rst, pwr_rst;
wire        uart_txd, uart_rts, tty_end, tty_stb;
wire  [7:0] tty_dat;
wire  [7:0] seg_hex0, seg_hex1, seg_hex2, seg_hex3, leds;
wire        uart_rxd;

initial
begin
   #100;
   dut.reset.count_db = 0;
   dut.reset.key_down = 0;
end

initial begin clk = 0; forever #5 clk = ~clk; end

reg         host_rst = 1;
initial begin repeat (5) @(posedge clk); host_rst = 0; end
wire        h_busy;
reg  [7:0]  h_data = 0;
reg         h_start = 0;
wb_ser_tx #(.BIT_CLKS(BIT_CLKS)) host_tx
   (.clk(clk), .rst(host_rst), .data_i(h_data), .start_i(h_start), .busy_o(h_busy), .txd_o(uart_rxd));

task host_byte(input [7:0] b);
begin
   @(posedge clk); while (h_busy) @(posedge clk);
   h_data = b; h_start = 1; @(posedge clk); h_start = 0; @(posedge clk);
end
endtask

task host_data(input [7:0] b);                      // a data byte: ESC is doubled
begin
   host_byte(b);
   if (b == ESC)
      host_byte(b);
end
endtask

wire [7:0]  r_data;
wire        r_valid, r_ferr;
wb_ser_rx #(.BIT_CLKS(BIT_CLKS)) host_rx
   (.clk(clk), .rst(host_rst), .rxd_i(uart_txd), .data_o(r_data), .valid_o(r_valid), .ferr_o(r_ferr));

//
// the escape decoder of the host: channel 0 (console) and channel 4 (debug) are kept
//
reg [7:0]  con [0:TXT-1];
reg [7:0]  dbc [0:TXT-1];
integer    con_n = 0, dbc_n = 0, h_ch = 0, other_n = 0, ferrs = 0;
reg        h_esc = 0;

task store(input [7:0] b);
begin
   if (h_ch == 0) begin con[con_n] = b; con_n = con_n + 1; end
   else if (h_ch == 4) begin dbc[dbc_n] = b; dbc_n = dbc_n + 1; end
   else other_n = other_n + 1;
end
endtask

always @(posedge clk)
begin
   if (r_ferr) ferrs = ferrs + 1;
   if (r_valid)
   begin
      if (h_esc)
      begin
         h_esc = 0;
         if (r_data == ESC) store(r_data);
         else if (r_data == 8'hFF) h_ch = 0;
         else if (r_data[7] && r_data[6:0] < 5) h_ch = r_data[6:0];
      end
      else if (r_data == ESC) h_esc = 1;
      else store(r_data);
   end
end

// +trace: the first bus cycles of the CPU
integer tr_n = 0;
always @(posedge clk)
if (dut.c_cyc && dut.c_stb && dut.c_ack && $test$plusargs("trace") && (tr_n < 12 || dut.c_adr[21:6] == 0 || dut.c_adr == 22'o1040))
begin
   tr_n = tr_n + 1;
   if (tr_n < 400) $display("%0t %s %06o %06o cs=%0d", $time, dut.c_we ? "W" : "R", dut.c_adr, dut.c_we ? dut.c_out : dut.c_mux, dut.g_dbg.dbg.cs);
end

//
// frames
//
reg  [7:0] pb [0:63];
integer    errors = 0, checks = 0;
integer    base;
reg [31:0] v;
reg  [7:0] st;

task expect(input cond, input [255:0] what);
begin
   checks = checks + 1;
   if (!cond)
   begin
      errors = errors + 1;
      $display("FAIL: %0s", what);
   end
end
endtask

task xfer(input [7:0] cmd, input [7:0] len);        // send a request, wait for the whole response, leave it at dbc[base..]
   integer i, t;
   reg [7:0] s;
begin
   base = dbc_n;
   s = cmd + len;
   host_byte(2); host_data(cmd); host_data(len);
   for (i = 0; i < len; i = i + 1)
   begin
      host_data(pb[i]);
      s = s + pb[i];
   end
   host_data(8'd0 - s);
   t = 0;
   while ((dbc_n - base < 4 || dbc_n - base < dbc[base + 2] + 4) && t < 400000)
   begin
      @(posedge clk);
      t = t + 1;
   end
   st = dbc[base + 1];
   if (dbc_n - base < 4)
      st = 8'hFF;
end
endtask

task rd_reg(input [7:0] r);
begin
   pb[0] = r;
   xfer(8'h01, 8'd1);
   v = {dbc[base + 6], dbc[base + 5], dbc[base + 4], dbc[base + 3]};
end
endtask

task wr_reg(input [7:0] r, input [31:0] val);
begin
   pb[0] = r; pb[1] = val[7:0]; pb[2] = val[15:8]; pb[3] = val[23:16]; pb[4] = val[31:24];
   xfer(8'h02, 8'd5);
end
endtask

initial
begin
   #(`WB_TB_TIME_LIMIT);
   $display("FAIL: watchdog (con_n=%0d dbc_n=%0d)", con_n, dbc_n);
   $finish;
end

integer n, i, sum;
initial
begin
   #2000;
   host_byte(ESC); host_byte(8'h84);                  // channel 4
   wr_reg(8'h01, 32'd1);                              // ENABLE first: the delay loop of the program is short
   expect(st == 0, "enable");
   xfer(8'h7F, 8'd0);
   expect(st == 0 && dbc[base + 2] == 8, "ID answered");
   expect(dbc[base + 3] == "D" && dbc[base + 4] == "B" && dbc[base + 5] == "G" && dbc[base + 6] == "1", "ID magic");
   expect(dbc[base + 8] == 4, "ID: four comparators");
   sum = 0;
   for (i = 1; i < 12; i = i + 1) sum = sum + dbc[base + i];
   expect((sum & 255) == 0, "checksum of the ID response");
   n = 0; v = 0;
   while (!v[0] && n < 3000)
   begin
      #5000;
      rd_reg(8'h02);
      if ($test$plusargs("dbg") && n < 20) $display("%0t poll %0d st=%0h v=%0h cs=%0d en=%0d", $time, n, st, v, dut.g_dbg.dbg.cs, dut.g_dbg.dbg.enable);
      n = n + 1;
   end
   expect(v[0] === 1'b1, "the CPU parked at the BPT");
   expect(((v >> 2) & 7) == 3, "reason BPT");
   rd_reg(8'h03);
   expect(v == 32'o1040, "PC is the address of the BPT");
   rd_reg(8'h08);
   expect(v == 1, "R0 = 1");
   wr_reg(8'h09, 32'h1010);                           // R1 = 0x1010: ESC bytes in the data, doubled on the link
   expect(st == 0, "write R1 with ESC bytes");
   rd_reg(8'h09);
   expect(v == 32'h1010, "R1 read back (ESC bytes in the response)");
   // a read of 64 bytes answers with a frame of 68 bytes, more than the FIFO of a channel (64): the module must pace its bytes
   pb[0] = 8'h00; pb[1] = 8'h08; pb[2] = 8'h00; pb[3] = 8'd64;
   xfer(8'h03, 8'd4);
   expect(st == 0 && dbc[base + 2] == 64 && dbc_n - base == 68, "a read of 64 bytes arrives whole over the link");
   sum = 0;
   for (i = 1; i < 68; i = i + 1) sum = sum + dbc[base + i];
   expect((sum & 255) == 0, "checksum of the long response");
   expect(other_n == 0, "nothing on the other channels");
   expect(ferrs == 0, "no framing errors on the link");
   $display("checks=%0d errors=%0d, console chars %0d", checks, errors, con_n);
   if (errors == 0) $display("PASS"); else $display("FAIL");
   $finish;
end

wb_soc #(
   .DEBOUNCE_MS(1),
   .DCLO_WIDTH(2),
   .BAUD_RATE(921600),
   .MUX(1),
   .DEBUG(1),
   .LINK_BAUD(LINK_BAUD)
) dut
(
   .osc_clk(clk), .sys_clk_p(clk), .sys_clk_n(~clk), .sys_plock(1'b1),
   .sys_us(sys_us), .sys_ms(sys_ms), .sys_rst(sys_rst), .pwr_rst(pwr_rst),
   .ext_reset(1'b1), .ext_ready(1'b1), .sup_rst(1'b0), .sup_pwr(1'b0),
   .ext_una(16'o000000), .ext_boot(2'b11), .ext_halt(1'b0), .ena_timer(1'b1), .ena_slow(1'b0),
   .uart_rxd(uart_rxd), .uart_txd(uart_txd), .uart_cts(1'b0), .uart_rts(uart_rts),
   .ch1_rx_ready_i(1'b1), .ch1_tx_data_i(8'h00), .ch1_tx_valid_i(1'b0),
   .ch2_rx_ready_i(1'b1), .ch2_tx_data_i(8'h00), .ch2_tx_valid_i(1'b0),
   .panel_keys_i(1'b0),
   .tty_end(tty_end), .tty_stb(tty_stb), .tty_dat(tty_dat),
   .seg_hex0(seg_hex0), .seg_hex1(seg_hex1), .seg_hex2(seg_hex2), .seg_hex3(seg_hex3), .leds(leds)
);

endmodule
