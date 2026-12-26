// SPDX-License-Identifier: MIT
//
// Test bench of wb_soc with MUX = 1: the console of the PDP-11 over the multiplexed serial
// link. The host side is modelled here (serial receiver/transmitter of wb_uart_mux and the
// escape decoder).
//
//  1. the console text arriving on channel 0 of the link is compared with what the
//     program wrote to the console register (the tty_* debug outputs)
//  2. '0' is typed on channel 0 (receive path, interrupts), the program starts its calculation
//  3. ESC 0xFE (warm reset request) is sent, the program restarts and prints its banner again
//
`timescale 1ns / 100ps

`ifndef WB_TB_END_US
`define WB_TB_END_US 4000
`endif

module wb_soc_mux_tb();

localparam DEBOUNCE_MS = 5;
localparam SYSCLK      = 100000000;
localparam LINK_BAUD   = 921600;
localparam BIT_CLKS    = SYSCLK/LINK_BAUD;
localparam ESC         = 8'h10;
localparam TXT         = 4096;

reg         clk;
wire        sys_us, sys_ms, sys_rst, pwr_rst;
wire        uart_txd, uart_rts, tty_end, tty_stb;
wire  [7:0] tty_dat;
wire  [7:0] seg_hex0, seg_hex1, seg_hex2, seg_hex3, leds;
wire        uart_rxd;

initial
begin
   #100;
   dut.reset.count_db = DEBOUNCE_MS-1;
   dut.reset.key_down = 0;
end

initial begin clk = 0; forever #5 clk = ~clk; end

//
// Host: serial link to the SoC
//
reg         host_rst = 1;                  // the serial blocks need a reset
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

wire [7:0]  r_data;
wire        r_valid, r_ferr;
wb_ser_rx #(.BIT_CLKS(BIT_CLKS)) host_rx
   (.clk(clk), .rst(host_rst), .rxd_i(uart_txd), .data_o(r_data), .valid_o(r_valid), .ferr_o(r_ferr));

//
// Host: escape decoder, console text of channel 0 and the other channels' byte counts
//
reg [7:0]  con [0:TXT-1];
reg [7:0]  tty [0:TXT-1];
integer    con_n = 0, tty_n = 0, h_ch = 0, other_n = 0, resyncs = 0, ferrs = 0;
reg        h_esc = 0;

always @(posedge clk)
begin
   if (r_ferr) ferrs = ferrs + 1;
   if (r_valid)
   begin
      if (h_esc)
      begin
         h_esc = 0;
         if (r_data == ESC) begin if (h_ch == 0) begin con[con_n] = r_data; con_n = con_n + 1; end else other_n = other_n + 1; end
         else if (r_data == 8'hFF) begin h_ch = 0; resyncs = resyncs + 1; end
         else if (r_data[7] && r_data[6:0] < 3) h_ch = r_data[6:0];
      end
      else if (r_data == ESC) h_esc = 1;
      else if (h_ch == 0) begin con[con_n] = r_data; con_n = con_n + 1; end
      else other_n = other_n + 1;
   end
   if (tty_stb)
   begin
      tty[tty_n] = tty_dat; tty_n = tty_n + 1;
   end
end

//
// Banner detector in both texts: "Press zero"
//
function integer count_banner(input integer which, input integer n);
   integer i, j, hits, ok;
   reg [7:0] pat [0:9];
begin
   pat[0]="P"; pat[1]="r"; pat[2]="e"; pat[3]="s"; pat[4]="s"; pat[5]=" "; pat[6]="z"; pat[7]="e"; pat[8]="r"; pat[9]="o";
   hits = 0;
   for (i = 0; i + 10 <= n; i = i + 1)
   begin
      ok = 1;
      for (j = 0; j < 10; j = j + 1)
         if ((which ? tty[i+j] : con[i+j]) !== pat[j]) ok = 0;
      if (ok) hits = hits + 1;
   end
   count_banner = hits;
end
endfunction

function integer find_banner(input integer which, input integer n, input integer skip);
   integer i, j, hits, ok;
   reg [7:0] pat [0:9];
begin
   pat[0]="P"; pat[1]="r"; pat[2]="e"; pat[3]="s"; pat[4]="s"; pat[5]=" "; pat[6]="z"; pat[7]="e"; pat[8]="r"; pat[9]="o";
   hits = 0; find_banner = -1;
   for (i = 0; i + 10 <= n && find_banner < 0; i = i + 1)
   begin
      ok = 1;
      for (j = 0; j < 10; j = j + 1)
         if ((which ? tty[i+j] : con[i+j]) !== pat[j]) ok = 0;
      if (ok) begin if (hits == skip) find_banner = i; hits = hits + 1; end
   end
end
endfunction

// watchdog: the run must end by itself
initial
begin
   #((`WB_TB_END_US) * 1000 + 500000);
   $display("FAIL: watchdog, the test did not finish (con_n=%0d tty_n=%0d)", con_n, tty_n);
   $finish;
end

integer errors = 0, checks = 0;
task expect(input cond, input [255:0] what);
begin
   checks = checks + 1;
   if (!cond) begin errors = errors + 1; $display("FAIL t=%0t: %0s", $time, what); end
end
endtask

//
// Test sequence
//
integer i, k, pre_con, pre_tty, b1c, b1t, b2c, b2t, m;

initial
begin
   // wait for the first banner on the link
   while (count_banner(0, con_n) < 1) @(posedge clk);       // polled: wait() does not see array changes
   repeat (2000) @(posedge clk);
   $display("banner 1 on the link at %0t, typing 0", $time);
   host_byte("0");                                     // channel 0 is the default
   #1500000;                                           // the program calculates for a while
   pre_con = con_n; pre_tty = tty_n;
   $display("host sends ESC FE (warm reset) at %0t, console chars so far %0d", $time, con_n);
   host_byte(ESC); host_byte(8'hFE);
   #((`WB_TB_END_US) * 1000 - $time - 0);              // until the end of the run
   //
   // Checks
   //
   $display("console text on the link (%0d chars):", con_n);
   for (i = 0; i < con_n; i = i + 1) $write("%c", (con[i] > 8'o37) ? con[i] : 8'o52);
   $write("\n");
   expect(resyncs >= 1, "ESC FF reset marker seen at start");
   expect(ferrs == 0, "no framing errors on the link");
   expect(other_n == 0, "nothing on channels 1 and 2");
   expect(count_banner(0, con_n) == 2, "banner is printed twice on the link: at start and after the warm reset");
   expect(count_banner(1, tty_n) == 2, "banner is printed twice on the console register as well");
   expect(pre_con > 80, "the program printed more than the banner after '0' was typed");
   // before the reset: link text equals the console register text (the link may lag a char or two)
   expect(pre_tty - pre_con <= 3 && pre_tty >= pre_con, "link lags the console register by at most 3 chars before the reset");
   m = 1;
   for (i = 0; i < pre_con; i = i + 1) if (con[i] !== tty[i]) m = 0;
   expect(m, "link text equals the console register text before the reset");
   // after the reset: from the second banner on
   b2c = find_banner(0, con_n, 1); b2t = find_banner(1, tty_n, 1);
   expect(b2c >= 0 && b2t >= 0, "second banner found in both texts");
   m = 1;
   for (i = 0; b2c + i < con_n && b2t + i < tty_n; i = i + 1) if (con[b2c+i] !== tty[b2t+i]) m = 0;
   expect(m, "link text equals the console register text after the reset");
   $display("checks=%0d errors=%0d link_chars=%0d tty_chars=%0d resyncs=%0d", checks, errors, con_n, tty_n, resyncs);
   if (errors == 0) $display("PASS"); else $display("FAIL");
   $finish;
end

wb_soc #(
   .DEBOUNCE_MS(DEBOUNCE_MS),
   .DCLO_WIDTH(2),
   .BAUD_RATE(921600),
   .MUX(1),
   .LINK_BAUD(LINK_BAUD)
) dut
(
   .osc_clk(clk),
   .sys_clk_p(clk),
   .sys_clk_n(~clk),
   .sys_plock(1'b1),
   .sys_us(sys_us),
   .sys_ms(sys_ms),
   .sys_rst(sys_rst),
   .pwr_rst(pwr_rst),

   .ext_reset(1'b1),
   .ext_ready(1'b1),
   .sup_rst(1'b0),
   .sup_pwr(1'b0),
   .ext_una(16'o000000),
   .ext_boot(2'b11),
   .ext_halt(1'b0),
   .ena_timer(1'b1),
   .ena_slow(1'b0),

   .uart_rxd(uart_rxd),
   .uart_txd(uart_txd),
   .uart_cts(1'b0),
   .uart_rts(uart_rts),
   .ch1_rx_ready_i(1'b1), .ch1_tx_data_i(8'h00), .ch1_tx_valid_i(1'b0),
   .ch2_rx_ready_i(1'b1), .ch2_tx_data_i(8'h00), .ch2_tx_valid_i(1'b0),

   .tty_end(tty_end),
   .tty_stb(tty_stb),
   .tty_dat(tty_dat),

   .seg_hex0(seg_hex0),
   .seg_hex1(seg_hex1),
   .seg_hex2(seg_hex2),
   .seg_hex3(seg_hex3),
   .leds(leds)
);

endmodule
