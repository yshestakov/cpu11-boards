// SPDX-License-Identifier: MIT
//
// Test bench of wb_soc with MUX = 1 and PANEL = 1: the virtual GPIO panel on channel 3 of the link
// (the host side of the multiplexer is modelled here as in wb_soc_mux_tb.v).
//
//  1. after the banner the host selects channel 3 and asks for INFO and all nibbles: the sizes, CPU, clock and
//     board arrive, and the LED nibbles equal the LEDs of the SoC
//  2. the host presses virtual key 0 which is wired to the reset input, as qa7_top does: the PDP-11 restarts
//     and prints its banner again, the effective key is reported; after the release the program runs
//  3. the console channel is not disturbed (no stray bytes on channels 1 and 2)
//
`timescale 1ns / 100ps

`ifndef WB_TB_END_US
`define WB_TB_END_US 4000
`endif

module wb_soc_panel_tb();

localparam DEBOUNCE_MS = 1;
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
wire  [5:0] panel_keys_o;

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
reg [7:0]  pan [0:TXT-1];
integer    con_n = 0, tty_n = 0, pan_n = 0, h_ch = 0, other_n = 0, resyncs = 0, ferrs = 0;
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
         else if (r_data == 8'hFF) begin h_ch = 0; resyncs = resyncs + 1; end
         else if (r_data[7] && r_data[6:0] < 4) h_ch = r_data[6:0];
      end
      else if (r_data == ESC) h_esc = 1;
      else if (h_ch == 0) begin con[con_n] = r_data; con_n = con_n + 1; end
      else if (h_ch == 3) begin pan[pan_n] = r_data; pan_n = pan_n + 1; end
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
   #20000000;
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
integer i, k, m, n_info, pan_mark;
reg [3:0] nib [0:1];
reg       got_info [0:7];
reg [3:0] info_v [0:7];

task pan_decode(input integer from);
   integer q;
begin
   for (q = from; q < pan_n; q = q + 1)
      if (pan[q][7]) begin got_info[pan[q][6:4]] = 1; info_v[pan[q][6:4]] = pan[q][3:0]; end
end
endtask

function integer rec_value(input integer upto);       // the clock record (op 7: 0xFA, five digits 0xF0|d, 0xFB) in pan[]: its value, -1 if there is none
   integer q, n, v;
   reg     open;
begin
   rec_value = -1; open = 0; n = 0; v = 0;
   for (q = 0; q < upto; q = q + 1)
      if (pan[q] == 8'hFA) begin open = 1; n = 0; v = 0; end
      else if (pan[q] == 8'hFB) begin if (open && n == 5) rec_value = v; open = 0; end
      else if (open && pan[q][7:4] == 4'hF && pan[q][3:0] <= 9) begin v = v * 10 + pan[q][3:0]; n = n + 1; end
end
endfunction

function integer mem_value(input integer upto);       // the memory record (op 7: 0xFC, five digits 0xF0|d, 0xFD: t mm ww) in pan[]: its value t*10000 + mm*100 + ww, -1 if there is none
   integer q, n, v;
   reg     open;
begin
   mem_value = -1; open = 0; n = 0; v = 0;
   for (q = 0; q < upto; q = q + 1)
      if (pan[q] == 8'hFC) begin open = 1; n = 0; v = 0; end
      else if (pan[q] == 8'hFD) begin if (open && n == 5) mem_value = v; open = 0; end
      else if (open && pan[q][7:4] == 4'hF && pan[q][3:0] <= 9) begin v = v * 10 + pan[q][3:0]; n = n + 1; end
end
endfunction

function [143:0] stat_value(input integer upto);        // the statistics record (0xFE, the type 0xB1, 36 nibbles 0xB0|n, 0xFF) in pan[]: its 144 bits, x if there is none
   integer q, n;
   reg     open;
   reg [143:0] v;
begin
   stat_value = {144{1'bx}}; open = 0; n = 0; v = 0;
   for (q = 0; q < upto; q = q + 1)
      if (pan[q] == 8'hFE) begin open = 1; n = 0; v = 0; end
      else if (pan[q] == 8'hFF) begin if (open && n == 37) stat_value = v; open = 0; end
      else if (open && pan[q][7:4] == 4'hB) begin if (n > 0) v = {v[139:0], pan[q][3:0]}; else if (pan[q][3:0] != 4'd1) open = 0; n = n + 1; end
end
endfunction

function [3:0] last_nib(input integer cls, input integer nn, input integer upto);   // last value of a nibble in pan[]
   integer q;
begin
   last_nib = 4'hX;
   for (q = 0; q < upto; q = q + 1)
      if (!pan[q][7] && pan[q][6] == cls && pan[q][5:4] == nn) last_nib = pan[q][3:0];
end
endfunction

initial
begin
   for (i = 0; i < 8; i = i + 1) begin got_info[i] = 0; info_v[i] = 0; end
   while (count_banner(0, con_n) < 1) @(posedge clk);       // polled: wait() does not see array changes
   repeat (2000) @(posedge clk);
   $display("banner 1 on the link at %0t, the host selects the panel channel", $time);
   host_byte(ESC); host_byte(8'h83);                    // channel 3
   host_byte(8'h81); host_byte(8'h80); host_byte(8'h82);   // INFO, all nibbles, the statistics
   #2500000;
   pan_decode(0);
   expect(got_info[1] && info_v[1] == 8, "INFO: 8 LEDs");
   expect(got_info[2] && info_v[2] == 6, "INFO: 6 keys");
   expect(got_info[4] && info_v[4] == 2, "INFO: CPU 2 (vm2)");
   expect(got_info[5] && info_v[5] == 10, "INFO: 100 MHz");
   expect(got_info[6] && info_v[6] == 1, "INFO: board 1 (qa7)");
   expect(rec_value(pan_n) == 10000, "INFO: clock record 100.00 MHz");
   expect(stat_value(pan_n) === {32'h00000A01, 32'h00000064, 32'h00000007, 32'h00000000, 16'h0039}, "INFO: statistics record");
   expect(mem_value(pan_n) == 10404, "INFO: memory record, block RAM 16 KB (MEM_AW 13), the window is all of it");
   expect(last_nib(1, 0, pan_n) === 4'h0 && last_nib(1, 1, pan_n) === 4'h0, "key nibbles reported, none pressed");
   // the LEDs: bits 0..6 are steady at this point, bit 7 follows the console interrupt
   expect(last_nib(0, 0, pan_n) === dut.leds[3:0], "LED nibble 0 equals the SoC LEDs");
   expect(last_nib(0, 1, pan_n) !== 4'hX, "LED nibble 1 reported");
   expect(last_nib(0, 1, pan_n) === dut.leds[7:4] || last_nib(0, 1, pan_n) === {~dut.leds[7], dut.leds[6:4]}, "LED nibble 1 equals the SoC LEDs (bit 7 may be in flight)");
   expect(other_n == 0, "nothing on channels 1 and 2");

   // virtual key 0 = reset button
   pan_mark = pan_n;
   $display("host presses virtual key 0 at %0t, console chars so far %0d", $time, con_n);
   host_byte(8'h41);
   #3000000;                                            // debounce 1 ms, reset, restart, the change byte (1 ms apart at most)
   expect(last_nib(1, 0, pan_n) === 4'h1, "effective key 0 is reported while pressed");
   expect(sys_rst === 1'b1 || pwr_rst === 1'b1, "the SoC is in reset while key 0 is held");
   host_byte(8'h40);                                    // release
   #3000000;                                            // the change bytes are at least 1 ms apart
   expect(last_nib(1, 0, pan_n) === 4'h0, "key 0 reported released");
   expect(ferrs == 0, "no framing errors on the link");
   expect(other_n == 0, "nothing on channels 1 and 2 at the end");
   expect(count_banner(0, con_n) >= 2, "banner printed again after the reset");
   $display("console text on the link (%0d chars), panel bytes %0d:", con_n, pan_n);
   $write("panel:"); for (i = 0; i < pan_n && i < 80; i = i + 1) $write(" %02x", pan[i]); $write("\n");
   $display("checks=%0d errors=%0d", checks, errors);
   if (errors == 0) $display("PASS"); else $display("FAIL");
   $finish;
end

wb_soc #(
   .DEBOUNCE_MS(DEBOUNCE_MS),
   .DCLO_WIDTH(2),
   .BAUD_RATE(921600),
   .MUX(1),
   .PANEL(1),
   .PANEL_KEYS(6),
   .PANEL_CPU_ID(2),
   .PANEL_BOARD_ID(1),
   .PANEL_STAT_TYPE(1),
   .PANEL_STAT_NIBBLES(36),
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

   .ext_reset(~panel_keys_o[0]),          // key 0 is the reset button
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

   .panel_keys_i(6'b000000),
   .panel_stat_i({112'd0, 32'h00000A01, 32'h00000064, 32'h00000007, 32'h00000000, 16'h0039}),
   .panel_keys_o(panel_keys_o),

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
