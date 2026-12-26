// SPDX-License-Identifier: MIT
//
// Test bench of wb_panel. The same sequence runs on two instances with different sizes and ID parameters:
//   8 LEDs / 5 keys, CPU 2, PLL 95 MHz, block RAM 16 KB in the memory record (partial last nibble)
//   15 LEDs / 10 keys, no CPU/PLL information (three key nibbles)
//   8 LEDs / 5 keys, CPU 3, 60 MHz as 60.75 MHz in the clock record (op 7), the nibble of op 5 is rounded; DDR3 256 MB with a 2 MB window
//   8 LEDs / 5 keys, CPU 5, 27.00 MHz: only the clock record (op 5 is not sent below 50 MHz)
// A model of the host decodes every byte the panel sends (the same decoding the host software does).
//
//  1. after the reset every nibble is reported once
//  2. a change gives exactly one byte (the right one), nothing else is sent
//  3. changes faster than GAP are merged, the bytes are at least GAP apart, the final value arrives
//  4. physical keys, virtual presses of the host, both together; nibbles that do not exist
//  5. a LED byte from the host and reserved control bytes change nothing
//  6. INFO (sizes, CPU, PLL, the clock record), report-everything on request (also with a stalling receiver), refresh
//
`timescale 1ns / 100ps

module wb_panel_unit #(
   parameter N_OUT = 8,
   parameter N_IN  = 5,
   parameter CPU   = 0,
   parameter PLL   = 0,
   parameter PLLK  = 0,                    // clock in 10 kHz units (0: PLL * 100)
   parameter BOARD = 0,
   parameter MT    = 0,                    // memory record: type (0 - none), log2 of the memory in KB, log2 of the window in KB
   parameter MK    = 0,
   parameter WK    = 0,
   parameter ST    = 0,                    // statistics record: type (0 - none) and size in nibbles
   parameter SN    = 0,
   parameter SG    = 0                     // clocks between two bytes of the statistics record
)(
   input        clk,
   output reg   done,
   output reg [31:0] errors
);
localparam GAP     = 40;
localparam REFRESH = 12000;
localparam NNO     = (N_OUT + 3) / 4;
localparam NNI     = (N_IN + 3) / 4;
localparam [3:0] NIN4  = N_IN;
localparam [3:0] CPU4  = CPU;
localparam [3:0] PLLA  = (PLL >= 50) ? ((PLL - 50) / 5) : 0;
localparam [3:0] BRD4  = BOARD;
localparam integer CLK10 = (PLLK != 0) ? PLLK : PLL * 100;

reg              rst = 1;
reg  [N_OUT-1:0] out_i;
reg  [N_IN-1:0]  in_i = 0;
wire [N_IN-1:0]  in_o;
reg  [7:0]       rx_data = 0;
reg              rx_valid = 0;
wire             rx_ready;
wire [7:0]       tx_data;
wire             tx_valid;
reg  [255:0]     stat_val = 256'd0;
reg              stall = 0;
reg  [3:0]       div = 0;
wire             tx_ready = stall ? div[1] : 1'b1;

wb_panel #(.N_OUT(N_OUT), .N_IN(N_IN), .CPU_ID(CPU), .PLL_MHZ(PLL), .PLL_10KHZ(PLLK), .BOARD_ID(BOARD), .MEM_TYPE(MT), .MEM_KB_LOG2(MK), .WIN_KB_LOG2(WK), .STAT_TYPE(ST), .STAT_NIBBLES(SN), .STAT_GAP(SG), .GAP_CLKS(GAP), .REFRESH_CLKS(REFRESH)) dut
(
   .clk(clk), .rst(rst), .out_i(out_i), .in_i(in_i), .in_o(in_o), .stat_i(stat_val),
   .rx_data_i(rx_data), .rx_valid_i(rx_valid), .rx_ready_o(rx_ready),
   .tx_data_o(tx_data), .tx_valid_o(tx_valid), .tx_ready_i(tx_ready)
);

always @(posedge clk) div <= div + 1'b1;

//
// The host model: log of the bytes and what the host believes
//
reg  [7:0]  log   [0:1023];
integer     log_t [0:1023];
integer     wr = 0, rd = 0, now = 0;
reg  [15:0] m_out = 0, m_in = 0;           // the host's picture
integer     slot_n [0:7];                  // data bytes received per slot
reg         info_seen [0:7];
reg  [3:0]  info_val  [0:7];
integer     j;
initial begin for (j = 0; j < 8; j = j + 1) begin slot_n[j] = 0; info_seen[j] = 0; info_val[j] = 0; end end
integer     rec_n = 0, rec_val = 0, rec_final = -1, rec_count = 0;     // the clock record as a host decodes it
reg         rec_open = 0;
integer     mrec_n = 0, mrec_val = 0, mrec_final = -1, mrec_count = 0; // the memory record: t*10000 + mm*100 + ww
reg         mrec_open = 0;
reg         srec_open = 0;                                             // the statistics record: 0xFE, the type, SN nibbles (op 3), 0xFF
integer     srec_n = 0, srec_count = 0, srec_type = -1;
reg [255:0] srec_val = 0, srec_final = 0;

always @(posedge clk)
begin
   now = now + 1;
   if (tx_valid && tx_ready)
   begin
      log[wr % 1024] = tx_data; log_t[wr % 1024] = now; wr = wr + 1;
      if (!tx_data[7])
      begin
         slot_n[tx_data[6:4]] = slot_n[tx_data[6:4]] + 1;
         if (tx_data[6]) m_in[4*tx_data[5:4] +: 4]  = tx_data[3:0];
         else            m_out[4*tx_data[5:4] +: 4] = tx_data[3:0];
      end
      else
      begin
         info_seen[tx_data[6:4]] = 1; info_val[tx_data[6:4]] = tx_data[3:0];
         if (tx_data[6:4] == 3'd3 && srec_open)                         // a nibble of the record, the first one is the type
         begin
            if (srec_n == 0) srec_type = tx_data[3:0]; else srec_val = {srec_val[251:0], tx_data[3:0]};
            srec_n = srec_n + 1;
         end
         if (tx_data[6:4] == 3'd7)
            case (tx_data[3:0])
               4'hA: begin rec_open = 1; rec_n = 0; rec_val = 0; mrec_open = 0; end
               4'hB: begin if (rec_open && rec_n == 5) begin rec_final = rec_val; rec_count = rec_count + 1; end rec_open = 0; end
               4'hE: begin srec_open = 1; srec_n = 0; srec_val = 0; srec_type = -1; end
               4'hF: begin if (srec_open && srec_n == SN + 1) begin srec_final = srec_val; srec_count = srec_count + 1; end srec_open = 0; end
               4'hC: begin mrec_open = 1; mrec_n = 0; mrec_val = 0; rec_open = 0; end
               4'hD: begin if (mrec_open && mrec_n == 5) begin mrec_final = mrec_val; mrec_count = mrec_count + 1; end mrec_open = 0; end
               default: if (tx_data[3:0] <= 4'd9) begin
                           if (rec_open) begin rec_val = rec_val * 10 + tx_data[3:0]; rec_n = rec_n + 1; end
                           if (mrec_open) begin mrec_val = mrec_val * 10 + tx_data[3:0]; mrec_n = mrec_n + 1; end
                        end
            endcase
      end
   end
end

task host(input [7:0] b);
begin
   @(posedge clk); rx_data <= b; rx_valid <= 1;
   @(posedge clk); rx_valid <= 0;
end
endtask

task fail(input [255:0] what);
begin
   errors = errors + 1;
   $display("FAIL %0d/%0d: %0s", N_OUT, N_IN, what);
end
endtask

// number of bytes since the last check, then mark them as consumed
task expect_n(input integer n, input [255:0] what);
begin
   if (wr - rd != n) begin errors = errors + 1; $display("FAIL %0d/%0d: %0s: %0d bytes, want %0d", N_OUT, N_IN, what, wr - rd, n); end
   rd = wr;
end
endtask

task expect_last(input [7:0] want, input [255:0] what);
begin
   if (wr == 0 || log[(wr - 1) % 1024] !== want) begin errors = errors + 1; $display("FAIL %0d/%0d: %0s: got %02x want %02x", N_OUT, N_IN, what, (wr == 0) ? 8'hxx : log[(wr - 1) % 1024], want); end
end
endtask

task expect_slots_once(input [255:0] what);
begin
   for (j = 0; j < 8; j = j + 1)
      if (slot_n[j] != ((j < 4) ? ((j < NNO) ? 1 : 0) : ((j - 4 < NNI) ? 1 : 0)))
      begin errors = errors + 1; $display("FAIL %0d/%0d: %0s: slot %0d sent %0d times", N_OUT, N_IN, what, j, slot_n[j]); end
   for (j = 0; j < 8; j = j + 1) slot_n[j] = 0;
end
endtask

task check_in(input [N_IN-1:0] want, input [255:0] what);
begin
   if (in_o !== want) begin errors = errors + 1; $display("FAIL %0d/%0d: %0s: in_o=%b want %b", N_OUT, N_IN, what, in_o, want); end
end
endtask

function [3:0] keymask(input integer n);        // valid bits of key nibble n
begin keymask = (N_IN - 4*n >= 4) ? 4'hF : ((N_IN - 4*n > 0) ? ((4'd1 << (N_IN - 4*n)) - 1) : 4'h0); end
endfunction

integer t0, i, n;
reg [N_OUT-1:0] A, B;
reg [3:0] v;
reg [7:0] last_info;

initial
begin
   done = 0; errors = 0;
   A = 15'h5A5A & ((1 << N_OUT) - 1);
   out_i = A;
   repeat (5) @(posedge clk); rst = 0;

   // 1. state after the reset
   repeat (600) @(posedge clk);
   expect_n(NNO + NNI, "after reset");
   expect_slots_once("after reset");
   if (m_out !== A) fail("host's LEDs after reset");
   if (m_in !== 0) fail("host's keys after reset");
   repeat (3 * GAP) @(posedge clk);
   expect_n(0, "quiet after reset");

   // 2. one change, one byte
   B = A ^ (N_OUT > 10 ? 15'h0400 : 15'h0040);          // LED 10 (LED 6 on the small board)
   out_i = B;
   repeat (3 * GAP) @(posedge clk);
   expect_n(1, "one change");
   expect_last({1'b0, 1'b0, (N_OUT > 10 ? 2'd2 : 2'd1), (N_OUT > 10 ? B[11:8] : B[7:4])}, "the changed LED nibble");
   if (m_out !== B) fail("host's LEDs after a change");

   // 3. changes faster than the gap
   out_i = {B[N_OUT-1:4], 4'h1};
   repeat (10) @(posedge clk); out_i = {B[N_OUT-1:4], 4'h2};
   repeat (10) @(posedge clk); out_i = {B[N_OUT-1:4], 4'h3};
   repeat (4 * GAP) @(posedge clk);
   expect_n(2, "changes faster than the gap are merged");
   expect_last({4'b0000, 4'h3}, "burst ends with the final value");
   if (log_t[(wr - 1) % 1024] - log_t[(wr - 2) % 1024] < GAP) fail("change bytes less than GAP apart");

   // 4. physical keys, virtual presses
   in_i = 1;
   repeat (3 * GAP) @(posedge clk);
   expect_n(1, "physical press"); expect_last(8'h41, "physical press value");
   in_i = 0;
   repeat (3 * GAP) @(posedge clk);
   expect_n(1, "physical release"); expect_last(8'h40, "physical release value");
   host(8'h4A);                                        // key nibble 0 = 1010
   repeat (3 * GAP) @(posedge clk);
   check_in(5'h0A, "virtual press");
   expect_n(1, "virtual press reported"); expect_last(8'h4A, "virtual press value");
   in_i = 1;
   repeat (3 * GAP) @(posedge clk);
   check_in(5'h0B, "virtual and physical press");
   expect_n(1, "both"); expect_last(8'h4B, "both value");
   host(8'h40);                                        // virtual release, the physical key is still down
   repeat (3 * GAP) @(posedge clk);
   check_in(5'h01, "virtual release, physical still down");
   expect_n(1, "virtual release"); expect_last(8'h41, "virtual release value");
   in_i = 0;
   repeat (3 * GAP) @(posedge clk);
   expect_n(1, "all released"); expect_last(8'h40, "all released value");
   v = 4'hF & keymask(1);
   host(8'h5F);                                        // nibble 1: all four bits requested, only the keys that exist count
   repeat (3 * GAP) @(posedge clk);
   expect_n(1, "nibble 1"); expect_last({4'b0101, v}, "nibble 1 value");
   v = 4'h3 & keymask(2);
   host(8'h63);                                        // nibble 2 exists on the big board only
   repeat (3 * GAP) @(posedge clk);
   expect_n((NNI > 2) ? 1 : 0, "nibble 2");
   if (NNI > 2) expect_last({4'b0110, v}, "nibble 2 value");
   host(8'h73);                                        // nibble 3 exists on neither
   repeat (3 * GAP) @(posedge clk);
   expect_n(0, "nonexistent nibble");
   host(8'h50); host(8'h60);
   repeat (3 * GAP) @(posedge clk);
   check_in(0, "keys released");
   expect_n(1 + ((NNI > 2) ? 1 : 0), "release of the nibbles");

   // 5. bytes that change nothing
   host(8'h0F); host(8'h35);                           // LED class from the host
   host(8'h83); host(8'h90); host(8'hB3); host(8'hC1); host(8'hD2); host(8'hE0); host(8'hF0); host(8'h8F);
   repeat (3 * GAP) @(posedge clk);
   expect_n(0, "ignored bytes");
   check_in(0, "ignored bytes left the keys alone");

   // 6. INFO, report on request, refresh
   host(8'h81);
   repeat (100) @(posedge clk);
   expect_n(2 + ((CPU != 0) ? 1 : 0) + ((PLL >= 50) ? 1 : 0) + ((BOARD != 0) ? 1 : 0) + ((CLK10 != 0) ? 7 : 0) + ((MT != 0) ? 7 : 0), "INFO bytes");
   if (!info_seen[1] || info_val[1] !== N_OUT) fail("LED count");
   if (!info_seen[2] || info_val[2] !== N_IN)  fail("KEY count");
   if (CPU != 0 && (!info_seen[4] || info_val[4] !== CPU)) fail("CPU id");
   if (CPU == 0 && info_seen[4]) fail("CPU id sent although unknown");
   if (PLL >= 50 && (!info_seen[5] || info_val[5] !== PLLA)) fail("PLL id");
   if (PLL < 50 && info_seen[5]) fail("PLL id sent although unknown");
   if (BOARD != 0 && (!info_seen[6] || info_val[6] !== BOARD)) fail("board id");
   if (BOARD == 0 && info_seen[6]) fail("board id sent although unknown");
   if (CLK10 != 0 && (rec_count != 1 || rec_final != CLK10)) begin errors = errors + 1; $display("FAIL %0d/%0d: clock record: %0d records, value %0d, want %0d", N_OUT, N_IN, rec_count, rec_final, CLK10); end
   if (CLK10 == 0 && rec_count != 0) fail("clock record sent although the clock is unknown");
   if (MT != 0 && (mrec_count != 1 || mrec_final != MT * 10000 + MK * 100 + WK)) begin errors = errors + 1; $display("FAIL %0d/%0d: memory record: %0d records, value %0d, want %0d", N_OUT, N_IN, mrec_count, mrec_final, MT * 10000 + MK * 100 + WK); end
   if (MT == 0 && mrec_count != 0) fail("memory record sent although the memory is unknown");
   last_info = (MT != 0) ? {1'b1, 3'd7, 4'hD} : (CLK10 != 0) ? {1'b1, 3'd7, 4'hB} : (BOARD != 0) ? {1'b1, 3'd6, BRD4} : (PLL >= 50) ? {1'b1, 3'd5, PLLA} : ((CPU != 0) ? {1'b1, 3'd4, CPU4} : {1'b1, 3'd2, NIN4});
   expect_last(last_info, "INFO ends with the last item");

   for (j = 0; j < 8; j = j + 1) slot_n[j] = 0;
   stall = 1;
   host(8'h80);
   repeat (800) @(posedge clk);
   expect_n(NNO + NNI, "report on request (stalling receiver)");
   expect_slots_once("report on request");
   stall = 0;
   repeat (2 * GAP) @(posedge clk);
   expect_n(0, "quiet after the request");

   for (j = 0; j < 8; j = j + 1) slot_n[j] = 0;
   t0 = now;
   while (wr == rd && now - t0 < REFRESH + 500) @(posedge clk);
   repeat (400) @(posedge clk);
   expect_n(NNO + NNI, "refresh");
   expect_slots_once("refresh");
   if (now - t0 > REFRESH + 500) fail("refresh did not come");

   // 7. the statistics record: taken at the request, one record per request, ignored when there is none
   stat_val = 256'h0123456789ABCDEF_FEDCBA9876543210_A5A5A5A5C3C3C3C3_0F1E2D3C4B5A6978;
   host(8'h82);
   repeat (2) @(posedge clk);
   stat_val = 256'd0;                                                   // changes after the capture must not show
   repeat (600 + (SN + 3) * SG) @(posedge clk);
   if (ST != 0)
   begin
      expect_n(SN + 3, "statistics record bytes");
      expect_last({1'b1, 3'd7, 4'hF}, "the record ends with 0xFF");
      if (srec_count != 1) fail("one statistics record");
      if (srec_type != ST) fail("statistics type");
      if (srec_final !== (256'h0123456789ABCDEF_FEDCBA9876543210_A5A5A5A5C3C3C3C3_0F1E2D3C4B5A6978 & ((256'd1 << (4 * SN)) - 1))) begin errors = errors + 1; $display("FAIL %0d/%0d: statistics value %h", N_OUT, N_IN, srec_final); end
      stall = 1;                                                        // a second request, a stalling receiver, two requests at once
      stat_val = 256'h5;
      host(8'h82); host(8'h82);
      repeat (2000 + 2 * (SN + 3) * SG) @(posedge clk);
      stall = 0;
      repeat (2000 + 2 * (SN + 3) * SG) @(posedge clk);
      if (srec_count < 2 || srec_final !== (256'h5 & ((256'd1 << (4 * SN)) - 1))) begin errors = errors + 1; $display("FAIL %0d/%0d: second statistics record: %0d records, value %h", N_OUT, N_IN, srec_count, srec_final); end
      rd = wr;
   end
   else
   begin
      expect_n(0, "no statistics record when there is none");
      if (srec_count != 0) fail("statistics record sent although STAT_TYPE is 0");
   end
   done = 1;
end
endmodule

module wb_panel_tb();
reg clk = 0;
initial forever #5 clk = ~clk;
wire d0, d1, d2, d3;
wire [31:0] e0, e1, e2, e3;
wb_panel_unit #(.N_OUT(8),  .N_IN(5),  .CPU(2), .PLL(95), .BOARD(1), .MT(1), .MK(4), .WK(4), .ST(1), .SN(36)) u0 (.clk(clk), .done(d0), .errors(e0));
wb_panel_unit #(.N_OUT(15), .N_IN(10), .CPU(0), .PLL(0), .BOARD(0))  u1 (.clk(clk), .done(d1), .errors(e1));
wb_panel_unit #(.N_OUT(8),  .N_IN(5),  .CPU(3), .PLL(60), .PLLK(6075), .BOARD(3), .MT(3), .MK(18), .WK(11), .ST(1), .SN(4)) u2 (.clk(clk), .done(d2), .errors(e2));
wb_panel_unit #(.N_OUT(8),  .N_IN(5),  .CPU(5), .PLL(0), .PLLK(2700), .BOARD(3), .ST(2), .SN(64), .SG(40)) u3 (.clk(clk), .done(d3), .errors(e3));
initial
begin
   #50000000;
   $display("FAIL: watchdog (done %b %b %b %b)", d0, d1, d2, d3);
   $finish;
end
initial
begin
   wait (d0 && d1 && d2 && d3);
   $display("errors: 8/5 -> %0d, 15/10 -> %0d, 60.75 MHz -> %0d, 27.00 MHz -> %0d", e0, e1, e2, e3);
   if (e0 == 0 && e1 == 0 && e2 == 0 && e3 == 0) $display("PASS"); else $display("FAIL");
   $finish;
end
endmodule
