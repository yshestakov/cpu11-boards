// SPDX-License-Identifier: MIT
//
// Test bench of wb_uart_mux. The host side is modelled here: a serial transmitter and
// receiver with the escape framing encoder/decoder, the channels are driven and
// monitored through their stream ports. Expected data are collected per channel.
//
`timescale 1ns / 1ps
module wb_uart_mux_tb;

localparam REFCLK = 800000;
localparam BAUD   = 100000;           // 8 clocks per bit, 80 per byte
localparam BIT    = 8;
localparam ESC    = 8'h10;
localparam N      = 3;
localparam FAW    = 3;                // 8 byte FIFOs
localparam LOGSZ  = 4096;

reg clk = 0, rst = 1;
always #5 clk = ~clk;

reg              rxd = 1;
wire             txd;
wire [8*N-1:0]   rx_data;
wire [N-1:0]     rx_valid;
reg  [N-1:0]     rx_ready = 3'b111;
reg  [8*N-1:0]   tx_data = 0;
reg  [N-1:0]     tx_valid = 0;
wire [N-1:0]     tx_ready;
wire [8*N-1:0]   rx_drops, tx_drops;
wire             ferr;
wire             rst_req, pwr_req;

wb_uart_mux #(.REFCLK(REFCLK), .BAUD(BAUD), .ESC(ESC), .N_CH(N), .FIFO_AW(FAW), .PULSE_CLKS(16)) dut (
   .clk(clk), .rst(rst), .rxd_i(rxd), .txd_o(txd),
   .rx_data_o(rx_data), .rx_valid_o(rx_valid), .rx_ready_i(rx_ready),
   .tx_data_i(tx_data), .tx_valid_i(tx_valid), .tx_ready_o(tx_ready),
   .rx_drops_o(rx_drops), .tx_drops_o(tx_drops), .ferr_o(ferr),
   .rst_req_o(rst_req), .pwr_req_o(pwr_req));

integer errors = 0, checks = 0;
integer rst_hi = 0, rst_pulses = 0, pwr_hi = 0, pwr_pulses = 0;
reg rst_q = 0, pwr_q = 0;
always @(posedge clk)
begin
   if (rst_req) rst_hi = rst_hi + 1;
   if (rst_req && !rst_q) rst_pulses = rst_pulses + 1;
   if (pwr_req) pwr_hi = pwr_hi + 1;
   if (pwr_req && !pwr_q) pwr_pulses = pwr_pulses + 1;
   rst_q <= rst_req; pwr_q <= pwr_req;
end

// wire dumps of the stress test for the Python cross check (tools/test_cpu11_mux.py)
integer dump = 0, f_to, f_from, f_ex_rx, f_ex_tx;
task expect(input cond, input [255:0] what);
begin
   checks = checks + 1;
   if (!cond) begin errors = errors + 1; $display("FAIL t=%0t: %0s", $time, what); end
end
endtask

function [7:0] rdrop(input integer c); rdrop = rx_drops[8*c +: 8]; endfunction
function [7:0] tdrop(input integer c); tdrop = tx_drops[8*c +: 8]; endfunction

//______________________________________________________________________________
//
// Host: serial transmit with the frame encoder
//
integer i;
task hser_raw(input [7:0] b, input stop);
begin
   if (dump) $fwrite(f_to, "%02x\n", b);
   rxd = 0; repeat (BIT) @(posedge clk);
   for (i = 0; i < 8; i = i + 1) begin rxd = b[i]; repeat (BIT) @(posedge clk); end
   rxd = stop; repeat (BIT) @(posedge clk);
end
endtask
task hser(input [7:0] b); begin hser_raw(b, 1'b1); end endtask

integer hs_ch = 0;
reg [7:0] erx [0:N*LOGSZ-1];          // expected host -> channel
integer   erx_n [0:N-1];

task hsend(input integer ch, input [7:0] b, input rec);
begin
   if (ch != hs_ch) begin hser(ESC); hser(8'h80 | ch); hs_ch = ch; end
   if (b == ESC) hser(ESC);
   hser(b);
   if (rec) begin erx[ch*LOGSZ + erx_n[ch]] = b; erx_n[ch] = erx_n[ch] + 1; end
end
endtask

//______________________________________________________________________________
//
// Host: serial receive with the frame decoder
//
reg [7:0] hb;
integer di;
reg [7:0] hlog [0:N*LOGSZ-1];         // received from the channels, per channel
integer   hlog_n [0:N-1];
integer   h_ch = 0, h_resync = 0;
reg       h_esc = 0;

always
begin
   @(negedge txd);
   repeat (BIT + BIT/2) @(posedge clk);
   for (di = 0; di < 8; di = di + 1) begin hb[di] = txd; repeat (BIT) @(posedge clk); end
   if (dump) $fwrite(f_from, "%02x\n", hb);
   if (h_esc)
   begin
      h_esc = 0;
      if (hb == ESC) begin hlog[h_ch*LOGSZ + hlog_n[h_ch]] = hb; hlog_n[h_ch] = hlog_n[h_ch] + 1; end
      else if (hb == 8'hFF) begin h_ch = 0; h_resync = h_resync + 1; end
      else if (hb[7] && hb[6:0] < N) h_ch = hb[6:0];
   end
   else
      if (hb == ESC) h_esc = 1;
      else begin hlog[h_ch*LOGSZ + hlog_n[h_ch]] = hb; hlog_n[h_ch] = hlog_n[h_ch] + 1; end
end

//______________________________________________________________________________
//
// Channel side
//
reg [7:0] rlog [0:N*LOGSZ-1];         // received by the channels
integer   rlog_n [0:N-1];
integer   c, mc;
always @(posedge clk)
   for (mc = 0; mc < N; mc = mc + 1)
      if (rx_valid[mc] && rx_ready[mc])
      begin
         rlog[mc*LOGSZ + rlog_n[mc]] = rx_data[8*mc +: 8];
         rlog_n[mc] = rlog_n[mc] + 1;
      end

reg [7:0] etx [0:N*LOGSZ-1];          // expected channel -> host
integer   etx_n [0:N-1];
task chsend(input integer ch, input [7:0] b, input rec);
begin
   @(negedge clk); tx_data[8*ch +: 8] = b; tx_valid[ch] = 1;
   @(negedge clk); tx_valid[ch] = 0;
   if (rec) begin etx[ch*LOGSZ + etx_n[ch]] = b; etx_n[ch] = etx_n[ch] + 1; end
end
endtask

task idle(input integer n); begin repeat (n) @(posedge clk); end endtask

task compare(input integer ch, input [255:0] what);
   integer j, bad;
begin
   bad = 0;
   if (rlog_n[ch] != erx_n[ch]) bad = bad + 1;
   for (j = 0; j < erx_n[ch] && j < rlog_n[ch]; j = j + 1)
      if (rlog[ch*LOGSZ + j] !== erx[ch*LOGSZ + j]) bad = bad + 1;
   if (bad != 0)
   begin
      $display("  host->ch%0d exp(%0d):", ch, erx_n[ch]);
      for (j = 0; j < erx_n[ch]; j = j + 1) $write(" %h", erx[ch*LOGSZ + j]); $write("\n");
      $display("  got(%0d):", rlog_n[ch]);
      for (j = 0; j < rlog_n[ch]; j = j + 1) $write(" %h", rlog[ch*LOGSZ + j]); $write("\n");
   end
   expect(bad == 0, "host -> channel data equal to the expected");
   bad = 0;
   if (hlog_n[ch] != etx_n[ch]) bad = bad + 1;
   for (j = 0; j < etx_n[ch] && j < hlog_n[ch]; j = j + 1)
      if (hlog[ch*LOGSZ + j] !== etx[ch*LOGSZ + j]) bad = bad + 1;
   if (bad != 0)
   begin
      $display("  ch%0d->host exp(%0d):", ch, etx_n[ch]);
      for (j = 0; j < etx_n[ch]; j = j + 1) $write(" %h", etx[ch*LOGSZ + j]); $write("\n");
      $display("  got(%0d):", hlog_n[ch]);
      for (j = 0; j < hlog_n[ch]; j = j + 1) $write(" %h", hlog[ch*LOGSZ + j]); $write("\n");
   end
   expect(bad == 0, "channel -> host data equal to the expected");
end
endtask

task do_reset;
begin
   idle(20); rst = 1; idle(5); rst = 0; hs_ch = 0; h_esc = 0; h_ch = 0;
   idle(400);
end
endtask

integer seed = 32'h5EED, n, k, ch0, ferr_seen = 0, sent, dl, pre;
reg [7:0] rb;
always @(posedge clk) if (ferr) ferr_seen = ferr_seen + 1;

initial
begin
   for (c = 0; c < N; c = c + 1) begin erx_n[c] = 0; rlog_n[c] = 0; etx_n[c] = 0; hlog_n[c] = 0; end
   idle(5); rst = 0;
   idle(400);
   //
   // After reset the host sees ESC 0xFF only
   //
   expect(h_resync == 1 && hlog_n[0] == 0 && hlog_n[1] == 0 && hlog_n[2] == 0, "reset marker ESC FF and nothing else");
   //
   // Host -> channels: select, literal ESC, resync, ignored commands
   //
   hsend(0, "A", 1); hsend(1, "B", 1); hsend(1, "C", 1); hsend(1, ESC, 1);
   hsend(2, "D", 1); hsend(0, "E", 1);
   hser(ESC); hser(8'hFF); hs_ch = 0;                    // resync to channel 0
   hsend(0, "F", 1);
   hser(ESC); hser(8'h85);                               // channel does not exist: ignored
   hsend(0, "G", 1);
   hser(ESC); hser(8'h42);                               // not a command: ignored
   hsend(0, "H", 1);
   hser(ESC); hser(8'h82); hs_ch = 2; hsend(2, 8'hFF, 1); hsend(2, 8'h80, 1);   // data FF and 80 are plain data
   idle(200);
   compare(0, "ch0"); compare(1, "ch1"); compare(2, "ch2");
   expect(erx_n[0] == 5 && erx_n[1] == 3 && erx_n[2] == 3, "expected counts as designed");
   //
   // Channels -> host
   //
   chsend(0, "a", 1); chsend(2, "b", 1); chsend(0, ESC, 1); chsend(1, "c", 1); chsend(2, "d", 1);
   chsend(1, 8'hFF, 1); chsend(0, 8'h80, 1);
   idle(1500);
   compare(0, "ch0"); compare(1, "ch1"); compare(2, "ch2");
   expect(tdrop(0) == 0 && tdrop(1) == 0 && tdrop(2) == 0 && rdrop(0) == 0 && rdrop(1) == 0 && rdrop(2) == 0, "no drops so far");
   //
   // Overflow towards a channel that does not take data: 8 fit, 4 dropped
   //
   rx_ready[1] = 0;
   for (k = 0; k < 12; k = k + 1) hsend(1, 8'h30 + k, k < 8);
   idle(200);
   expect(rdrop(1) == 4, "host->channel overflow counted");
   rx_ready[1] = 1; idle(50);
   compare(1, "ch1 after overflow");
   //
   // Overflow towards the host: 24 bytes in 24 clocks into a channel
   //
   pre = hlog_n[2];
   for (k = 0; k < 24; k = k + 1)
   begin
      @(negedge clk); tx_data[16 +: 8] = 8'h60 + k; tx_valid[2] = 1;
   end
   @(negedge clk); tx_valid[2] = 0;
   idle(3000);
   sent = hlog_n[2] - pre;
   expect(sent + tdrop(2) == 24 && tdrop(2) > 0, "channel->host overflow counted, delivered + dropped = sent");
   for (k = 0; k < sent; k = k + 1)
      expect(hlog[2*LOGSZ + pre + k] === (8'h60 + k), "delivered bytes are the first ones, in order");
   // the prefix is now part of the history: adjust the expected log
   for (k = 0; k < sent; k = k + 1) begin etx[2*LOGSZ + etx_n[2]] = 8'h60 + k; etx_n[2] = etx_n[2] + 1; end
   compare(2, "ch2 after overflow");
   //
   // Commands: reset requests, tx resync. They do not disturb the data streams.
   //
   do_reset;
   rst_hi = 0; rst_pulses = 0; pwr_hi = 0; pwr_pulses = 0;
   hsend(1, "P", 1);
   hser(ESC); hser(8'hFE); idle(50);                      // warm reset request in channel 1 data
   expect(rst_pulses == 1 && rst_hi == 16 && pwr_pulses == 0, "ESC FE: one warm reset pulse of PULSE_CLKS clocks");
   hsend(1, "Q", 1);                                      // still channel 1
   hser(ESC); hser(8'hFD); idle(50);
   expect(pwr_pulses == 1 && pwr_hi == 16 && rst_pulses == 1, "ESC FD: one power reset pulse of PULSE_CLKS clocks");
   hser(ESC); hser(8'hFE); hser(ESC); hser(8'hFE); idle(50);
   expect(rst_pulses == 3, "two back-to-back requests give two pulses");
   hsend(1, "R", 1); idle(200);
   compare(1, "ch1 data around the commands");
   chsend(2, "s", 1); idle(300);                          // the host now expects channel 2
   pre = h_resync;
   hser(ESC); hser(8'hFC); idle(300);
   expect(h_resync == pre + 1, "ESC FC: the multiplexer answers with ESC FF");
   chsend(2, "u", 1); idle(300);                          // channel 2 again: needs a select, the host is on 0
   chsend(1, "t", 1); idle(400);                          // must be sent with a channel select
   compare(2, "ch2 data around the resync"); compare(1, "ch1 data after the resync");
   //
   // Framing error: byte dropped, the next one is fine
   //
   do_reset;
   ferr_seen = 0;
   hser_raw("X", 1'b0); rxd = 1; idle(40);
   expect(ferr_seen == 1 && rlog_n[0] == erx_n[0], "framing error flagged and the byte dropped");
   rxd = 1; idle(200);                                   // the line goes idle
   hsend(0, "Y", 1); idle(200);
   compare(0, "ch0 after the framing error");
   expect(rlog_n[0] == erx_n[0], "link recovers after a framing error, only Y arrives");
   //
   // Stress: random traffic both ways at once, no drops allowed, data must be identical
   //
   do_reset;
   // forget the history of the earlier tests
   for (c = 0; c < N; c = c + 1) begin erx_n[c] = 0; rlog_n[c] = 0; etx_n[c] = 0; hlog_n[c] = 0; end
   f_to = $fopen("wire_to_fpga.hex", "w"); f_from = $fopen("wire_from_fpga.hex", "w");
   dump = 1;
   fork
      begin : host
         integer n, ch0;
         reg [7:0] rb;
         for (n = 0; n < 240; n = n + 1)
         begin
            ch0 = {$random(seed)} % N;
            case ({$random(seed)} % 8)
               0: rb = ESC;
               1: rb = 8'hFF;
               2: rb = 8'h80 | ({$random(seed)} % N);
               default: rb = $random(seed);
            endcase
            hsend(ch0, rb, 1);
            if ({$random(seed)} % 16 == 0) begin hser(ESC); hser(8'hFF); hs_ch = 0; end
         end
      end
      begin : src0
         integer n;
         reg [7:0] rb;
         for (n = 0; n < 60; n = n + 1) begin idle(500 + {$random(seed)} % 300);
            rb = ({$random(seed)} % 6 == 0) ? ESC : $random(seed); chsend(0, rb, 1); end
      end
      begin : src1
         integer n;
         reg [7:0] rb;
         for (n = 0; n < 60; n = n + 1) begin idle(500 + {$random(seed)} % 300);
            rb = ({$random(seed)} % 6 == 0) ? ESC : $random(seed); chsend(1, rb, 1); end
      end
      begin : src2
         integer n;
         reg [7:0] rb;
         for (n = 0; n < 60; n = n + 1) begin idle(500 + {$random(seed)} % 300);
            rb = ({$random(seed)} % 6 == 0) ? ESC : $random(seed); chsend(2, rb, 1); end
      end
   join
   idle(3000);
   dump = 0; $fclose(f_to); $fclose(f_from);
   f_ex_rx = $fopen("expect_to_channels.txt", "w"); f_ex_tx = $fopen("expect_from_channels.txt", "w");
   for (c = 0; c < N; c = c + 1)
   begin
      for (k = 0; k < erx_n[c]; k = k + 1) $fwrite(f_ex_rx, "%0d %02x\n", c, erx[c*LOGSZ + k]);
      for (k = 0; k < etx_n[c]; k = k + 1) $fwrite(f_ex_tx, "%0d %02x\n", c, etx[c*LOGSZ + k]);
   end
   $fclose(f_ex_rx); $fclose(f_ex_tx);
   compare(0, "stress ch0"); compare(1, "stress ch1"); compare(2, "stress ch2");
   expect(tdrop(0) + tdrop(1) + tdrop(2) + rdrop(0) + rdrop(1) + rdrop(2) == 0, "stress: no drops");
   expect(erx_n[0] + erx_n[1] + erx_n[2] == 240 && etx_n[0] + etx_n[1] + etx_n[2] == 180, "stress: all bytes accounted");
   $display("checks=%0d errors=%0d host_to_ch=%0d ch_to_host=%0d", checks, errors,
            erx_n[0] + erx_n[1] + erx_n[2], etx_n[0] + etx_n[1] + etx_n[2]);
   if (errors == 0) $display("PASS"); else $display("FAIL");
   $finish;
end
initial begin #400000000; $display("FAIL timeout"); $finish; end
endmodule
