// SPDX-License-Identifier: MIT
//
// Test bench of the DE0 top (de0_top.v) with the stand-in PLL: the pins of the board as a user sees them.
// The host side of the multiplexed link is modelled here (serial transmitter/receiver of wb_uart_mux, escape decoder).
//
//  1. the PDP-11 prints its banner on channel 0; the system timer is off while SW0 is down, LED0 follows SW0
//  2. the panel (channel 3) reports INFO: 10 LEDs, 13 keys, CPU vm2, 100 MHz, board de0
//  3. a slide switch, a push button and a virtual key show up as effective keys; BUTTON1 lights LED8
//  4. BUTTON0 is the reset: the PDP-11 prints the banner again; a virtual press of key 10 does the same
//
`timescale 1ns / 100ps

`ifndef DE0_TB_LINK_CLKS
`define DE0_TB_LINK_CLKS 217
`endif

module de0_tb();

localparam ESC     = 8'h10;
localparam TXT     = 4096;

reg         clk50 = 0;
initial forever #10 clk50 = ~clk50;

reg   [2:0] button = 3'b111;               // 0 = pressed
reg   [9:0] sw = 10'b0;
wire  [7:0] hex0, hex1, hex2, hex3;
wire  [9:0] led;
wire        uart_txd, uart_cts;
wire        uart_rxd;

de0 dut
(
   .de0_clock_50_2(clk50),
   .de0_button(button),
   .de0_sw(sw),
   .de0_hex0(hex0), .de0_hex1(hex1), .de0_hex2(hex2), .de0_hex3(hex3),
   .de0_led(led),
   .de0_uart_txd(uart_txd), .de0_uart_rxd(uart_rxd),
   .de0_uart_cts(uart_cts), .de0_uart_rts(1'b0)
);

defparam dut.soc.DEBOUNCE_MS = 1;           // the reset button debounce, 1 ms instead of 5
initial
begin
   #100;
   dut.soc.reset.count_db = 0;
   dut.soc.reset.key_down = 0;
end

wire clk = dut.sys_clk_p;

//
// Host: serial link
//
reg         host_rst = 1;
initial begin repeat (5) @(posedge clk); host_rst = 0; end
wire        h_busy;
reg  [7:0]  h_data = 0;
reg         h_start = 0;
wb_ser_tx #(.BIT_CLKS(`DE0_TB_LINK_CLKS)) host_tx
   (.clk(clk), .rst(host_rst), .data_i(h_data), .start_i(h_start), .busy_o(h_busy), .txd_o(uart_rxd));

task host_byte(input [7:0] b);
begin
   @(posedge clk); while (h_busy) @(posedge clk);
   h_data = b; h_start = 1; @(posedge clk); h_start = 0; @(posedge clk);
   while (!h_busy) @(posedge clk);          // the transmitter has taken the byte
end
endtask

wire [7:0]  r_data;
wire        r_valid, r_ferr;
wb_ser_rx #(.BIT_CLKS(`DE0_TB_LINK_CLKS)) host_rx
   (.clk(clk), .rst(host_rst), .rxd_i(uart_txd), .data_o(r_data), .valid_o(r_valid), .ferr_o(r_ferr));

//
// Host: escape decoder; channel 0 text, channel 3 bytes
//
reg [7:0]  con [0:TXT-1];
reg [7:0]  pan [0:TXT-1];
integer    con_n = 0, pan_n = 0, h_ch = 0, other_n = 0, ferrs = 0;
reg        h_esc = 0;

always @(posedge clk)
begin
   if (r_ferr) ferrs = ferrs + 1;
   if (r_valid)
   begin
      if (h_esc)
      begin
         h_esc = 0;
         if (r_data == ESC) begin if (h_ch == 0) begin con[con_n] = r_data; con_n = con_n + 1; end else if (h_ch == 3) begin pan[pan_n] = r_data; pan_n = pan_n + 1; end else other_n = other_n + 1; end
         else if (r_data == 8'hFF) h_ch = 0;
         else if (r_data[7] && r_data[6:0] < 4) h_ch = r_data[6:0];
      end
      else if (r_data == ESC) h_esc = 1;
      else if (h_ch == 0) begin con[con_n] = r_data; con_n = con_n + 1; end
      else if (h_ch == 3) begin pan[pan_n] = r_data; pan_n = pan_n + 1; end
      else other_n = other_n + 1;
   end
end

function integer count_banner(input integer n);
   integer i, j, hits, ok;
   reg [7:0] pat [0:9];
begin
   pat[0]="P"; pat[1]="r"; pat[2]="e"; pat[3]="s"; pat[4]="s"; pat[5]=" "; pat[6]="z"; pat[7]="e"; pat[8]="r"; pat[9]="o";
   hits = 0;
   for (i = 0; i + 10 <= n; i = i + 1)
   begin
      ok = 1;
      for (j = 0; j < 10; j = j + 1) if (con[i+j] !== pat[j]) ok = 0;
      if (ok) hits = hits + 1;
   end
   count_banner = hits;
end
endfunction

// the host's picture of the panel
reg       got_info [0:7];
reg [3:0] info_v [0:7];
reg [3:0] key_nib [0:3];
reg [3:0] led_nib [0:3];
integer   q;
task pan_decode;
begin
   for (q = 0; q < pan_n; q = q + 1)
      if (pan[q][7]) begin got_info[pan[q][6:4]] = 1; info_v[pan[q][6:4]] = pan[q][3:0]; end
      else if (pan[q][6]) key_nib[pan[q][5:4]] = pan[q][3:0];
      else                led_nib[pan[q][5:4]] = pan[q][3:0];
end
endtask
function key_is(input integer k);
begin key_is = key_nib[k/4][k%4]; end
endfunction

integer errors = 0, checks = 0;
task expect(input cond, input [255:0] what);
begin
   checks = checks + 1;
   if (!cond) begin errors = errors + 1; $display("FAIL t=%0t: %0s", $time, what); end
end
endtask

initial
begin
   #60000000;
   $display("FAIL: watchdog (banners %0d)", count_banner(con_n));
   $finish;
end

integer i, banners;
initial
begin
   for (i = 0; i < 8; i = i + 1) begin got_info[i] = 0; info_v[i] = 0; end
   for (i = 0; i < 4; i = i + 1) begin key_nib[i] = 4'hX; led_nib[i] = 4'hX; end
   while (count_banner(con_n) < 1) @(posedge clk);            // polled: wait() does not see array changes
   repeat (2000) @(posedge clk);
   $display("banner 1 at %0t", $time);
   expect(led[0] === 1'b0, "LED0 (timer enable) is off while SW0 is down");
   sw[0] = 1;                                                  // SW0 up: timer on
   repeat (50) @(posedge clk);
   expect(led[0] === 1'b1, "LED0 follows SW0 (through the panel keys)");

   host_byte(ESC); host_byte(8'h83);                           // the panel channel
   host_byte(8'h81); host_byte(8'h80);                         // INFO, all nibbles
   #800000;
   pan_decode;
   expect(got_info[1] && info_v[1] == 10, "INFO: 10 LEDs");
   expect(got_info[2] && info_v[2] == 13, "INFO: 13 keys");
   expect(got_info[4] && info_v[4] == 2, "INFO: CPU 2 (vm2)");
   expect(got_info[5] && info_v[5] == 10, "INFO: 100 MHz");
   expect(got_info[6] && info_v[6] == 2, "INFO: board 2 (de0)");
   expect(key_is(0) === 1'b1, "key 0 (SW0) is reported up");

   sw[3] = 1;                                                  // a slide switch
   #3000000;
   pan_decode;
   expect(key_is(3) === 1'b1, "key 3 (SW3) is reported");
   button[1] = 1'b0;                                           // BUTTON1 pressed
   #3000000;
   pan_decode;
   expect(key_is(11) === 1'b1, "key 11 (BUTTON1) is reported");
   expect(led[8] === 1'b1, "LED8 follows BUTTON1");
   button[1] = 1'b1;
   expect(led[9] === 1'b0, "LED9 is off");
   host_byte(8'h52);                                           // virtual key 5 (nibble 1, bit 1), no function on the board
   #3000000;
   pan_decode;
   expect(key_is(5) === 1'b1, "a virtual press of key 5 is reported as an effective key");
   host_byte(8'h50);
   #3000000;
   pan_decode;
   expect(key_is(5) === 1'b0, "key 5 released");

   // BUTTON0 = reset
   banners = count_banner(con_n);
   button[0] = 1'b0;
   #3000000;
   button[0] = 1'b1;
   #3000000;
   expect(count_banner(con_n) == banners + 1, "BUTTON0 reset the PDP-11: the banner is printed again");

   // a virtual press of key 10 is a reset as well
   banners = count_banner(con_n);
   host_byte(8'h64);                                           // key 10 (nibble 2, bit 2)
   #3000000;
   host_byte(8'h60);
   #3000000;
   expect(count_banner(con_n) == banners + 1, "virtual key 10 reset the PDP-11 as well");
   expect(ferrs == 0, "no framing errors on the link");
   expect(other_n == 0, "nothing on channels 1 and 2");
   $display("banners %0d, console chars %0d, panel bytes %0d", count_banner(con_n), con_n, pan_n);
   $display("checks=%0d errors=%0d", checks, errors);
   if (errors == 0) $display("PASS"); else $display("FAIL");
   $finish;
end

endmodule
