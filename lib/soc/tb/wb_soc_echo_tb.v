// SPDX-License-Identifier: MIT
//
// Test bench of wb_soc with MUX = 1: the console of the PDP-11 over the multiplexed serial
// link. The host side is modelled here (serial receiver/transmitter of wb_uart_mux and the
// escape decoder).
//
//  (this test bench: echo stall hunt, see the sequence below)
//  1. the console text arriving on channel 0 of the link is compared with what the
//     program wrote to the console register (the tty_* debug outputs)
//  2. '0' is typed on channel 0 (receive path, interrupts), the program starts its calculation
//  3. ESC 0xFE (warm reset request) is sent, the program restarts and prints its banner again
//
`timescale 1ns / 100ps

`ifndef WB_TB_END_US
`define WB_TB_END_US 4000
`endif
`ifndef ECHO_SEED
`define ECHO_SEED 1                  // seed of the random timing (with ECHO_RANDOM)
`endif
`ifndef ECHO_ROUNDS
`define ECHO_ROUNDS 600
`endif
`ifndef WB_SOC_START
`define WB_SOC_START 5
`endif

module wb_soc_echo_tb();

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

// The serial transmitter takes a byte only if it is not busy at the clock edge of the start pulse and ignores the
// pulse otherwise: wait until it has really begun, and count both, so a dropped byte cannot pass as a stall of the DUT.
integer n_start = 0, n_began = 0;
always @(posedge clk) if (h_start) n_start = n_start + 1;
always @(posedge h_busy) n_began = n_began + 1;

task host_byte(input [7:0] b);
begin
   @(posedge clk); while (h_busy) @(posedge clk);
   h_data <= b; h_start <= 1;                 // non-blocking: the transmitter samples the pulse at the next edge, no race
   @(posedge clk); h_start <= 0;
   @(posedge clk);
   while (!h_busy) @(posedge clk);            // the transmitter has begun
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
   #((`WB_TB_END_US) * 1000 * 1000);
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
// Test sequence: wait for the T-11 test program banner, then type bursts of 16 characters and wait for the echo
// (the console echoes every received character). A stall of the echo is reported with the state of the
// interrupt path.
//
integer rnd, c, want, tmo;
reg     seen_at = 0;
always @(posedge clk) if (r_valid && !h_esc && r_data == "@") seen_at = 1;

integer seed = `ECHO_SEED;
task send_chr(input [7:0] b);
begin
`ifdef ECHO_RANDOM
   repeat ($random(seed) & 8'hFF) @(posedge clk);           // 0..2.5 us between the bytes, sweeps the phase against the CPU
`endif
   if (b == ESC) host_byte(ESC);
   host_byte(b);
end
endtask

task dump_state;
begin
   $display("STATE t=%0t: uart tx_ie=%b tx_flg=%b rx_ie=%b rx_flg=%b rx_ovf=%b tx_irq=%b rx_irq=%b",
      $time, dut.g_mux.uart.tx_csr_ie, dut.g_mux.uart.tx_csr_flg, dut.g_mux.uart.rx_csr_ie, dut.g_mux.uart.rx_csr_flg, dut.g_mux.uart.rx_csr_ovf,
      dut.g_mux.uart.tx_irq_o, dut.g_mux.uart.rx_irq_o);
   $display("STATE cpu adapter: cp=%b vec=%b tm_irq=%b irq_i=%b halt=%b", dut.cpu.cp, dut.cpu.vec, dut.cpu.tm_irq, dut.cpu.irq_i, dut.cpu.halt_i);
   $display("STATE cpu wb: adr=%o stb=%b cyc=%b we=%b ack=%b", dut.cpu.adr, dut.cpu.wb_stb, dut.cpu.wb_cyc, dut.cpu.wb_we, dut.cpu.wbm_ack_i);
end
endtask

integer k, n_stall = 0, n_consec = 0, n_ovf = 0, ovf_t = 0;
always @(posedge clk) if (dut.g_mux.uart.rx_load && dut.g_mux.uart.rx_csr_flg) begin n_ovf = n_ovf + 1; ovf_t = $time; end

// the rings of the T-11 test program (t11/tst/test.mac): $txbeg 0714, $txend 0716, TX ring 0720, $rxbeg 1120, $rxend 1122, RX ring 1124
task dump_rings;
begin
   $display("RINGS txbeg=%o txend=%o rxbeg=%o rxend=%o", dut.mem.ram[230], dut.mem.ram[231], dut.mem.ram[296], dut.mem.ram[297]);
   $write("RX ring (1124..): "); for (k = 0; k < 8; k = k + 1) $write("%02x %02x ", dut.mem.ram[298+k][7:0], dut.mem.ram[298+k][15:8]); $write("\n");
   $write("echoed so far:   "); for (k = con_n - 24; k < con_n; k = k + 1) $write("%02x ", con[k]); $write("\n");
end
endtask

initial
begin
   while (!seen_at) @(posedge clk);
   repeat (20000) @(posedge clk);
   $display("banner on the link at %0t", $time);
   for (rnd = 0; rnd < `ECHO_ROUNDS && n_consec < 3; rnd = rnd + 1)
   begin
`ifdef ECHO_RANDOM
      repeat ($random(seed) & 12'hFFF) @(posedge clk);       // the chunk starts at a random phase
`endif
      want = con_n + 16;
      for (c = 0; c < 16; c = c + 1) send_chr(8'h30 + c);
      tmo = 0;
      while (con_n < want && tmo < 300000) begin @(posedge clk); tmo = tmo + 1; end
      if (con_n < want)
      begin
         n_stall = n_stall + 1; n_consec = n_consec + 1;
         $display("STALL %0d in round %0d: echoed %0d of 16 at %0t (UART overruns so far %0d, last at %0t)", n_stall, rnd, 16 - (want - con_n), $time, n_ovf, ovf_t);
         $display("   the host transmitter began %0d of %0d send requests", n_began, n_start);
         dump_state;
         dump_rings;
      end
      else
      begin
         if (n_consec) $display("   recovered: the next round echoed all 16");
         n_consec = 0;
         if (rnd % 100 == 0) $display("round %0d ok at %0t (stalls %0d)", rnd, $time, n_stall);
      end
   end
   if (n_consec >= 3) $display("PERMANENT STALL after round %0d", rnd);
   if (n_start != n_began) $display("FAIL: the host model dropped %0d bytes (%0d requests, %0d begun): the result is not valid", n_start - n_began, n_start, n_began);
   $display("DONE: %0d rounds, %0d stalls, %0d UART overruns, %0d bytes sent", rnd, n_stall, n_ovf, n_began);
   if (n_stall == 0 && n_start == n_began) $display("NO STALL in %0d rounds", rnd);
   $finish;
end

wb_soc #(
   .DEBOUNCE_MS(DEBOUNCE_MS),
   .DCLO_WIDTH(2),
   .BAUD_RATE(921600),
`ifdef WB_SOC_T11
   .CPU_REGS(2),
   .ACK_UNMAPPED(1),
`endif
`ifdef WB_SOC_TICK200
   .TIMER_TICK(200),
`endif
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
   .ext_una(`WB_SOC_START),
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
