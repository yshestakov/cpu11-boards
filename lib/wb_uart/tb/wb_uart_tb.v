// SPDX-License-Identifier: MIT
//
// Lock-step comparison of wb_uart against the original wbc_uart (cpu11 wbc_lib).
// The transmitter is looped back to the receiver, bytes are sent through the
// bus in several frame formats. All outputs are compared every clock with !==,
// the received data are additionally checked against the sent ones.
//
`timescale 1ns / 1ps
module wb_uart_tb;

reg         clk = 0;
reg         rst = 1;
reg  [2:0]  adr = 0;
reg  [15:0] dat = 0;
reg         cyc = 0, stb = 0, we = 0;
reg         cts_n = 0;
reg         tx_ack = 0, rx_ack = 0;
reg  [15:0] bdiv = 16'd0;
reg  [1:0]  nbit = 2'b11;
reg         nstp = 0, pena = 0, podd = 0;
reg         tst = 0;

wire        rxd;
wire [15:0] dat_n, dat_r;
wire        ack_n, ack_r, txd_n, txd_r, dtr_n, dtr_r;
wire        txi_n, txi_r, rxi_n, rxi_r;

always #5 clk = ~clk;
assign rxd = tst ? 1'b1 : txd_n;

wb_uart dut (
   .wb_clk_i(clk), .wb_rst_i(rst), .wb_adr_i(adr), .wb_dat_i(dat),
   .wb_dat_o(dat_n), .wb_cyc_i(cyc), .wb_we_i(we), .wb_stb_i(stb), .wb_ack_o(ack_n),
   .tx_dat_o(txd_n), .tx_cts_i(cts_n), .rx_dat_i(rxd), .rx_dtr_o(dtr_n),
   .tx_irq_o(txi_n), .tx_ack_i(tx_ack), .rx_irq_o(rxi_n), .rx_ack_i(rx_ack),
   .cfg_bdiv(bdiv), .cfg_nbit(nbit), .cfg_nstp(nstp), .cfg_pena(pena), .cfg_podd(podd)
);

wbc_uart ref (
   .wb_clk_i(clk), .wb_rst_i(rst), .wb_adr_i(adr), .wb_dat_i(dat),
   .wb_dat_o(dat_r), .wb_cyc_i(cyc), .wb_we_i(we), .wb_stb_i(stb), .wb_ack_o(ack_r),
   .tx_dat_o(txd_r), .tx_cts_i(cts_n), .rx_dat_i(rxd), .rx_dtr_o(dtr_r),
   .tx_irq_o(txi_r), .tx_ack_i(tx_ack), .rx_irq_o(rxi_r), .rx_ack_i(rx_ack),
   .cfg_bdiv(bdiv), .cfg_nbit(nbit), .cfg_nstp(nstp), .cfg_pena(pena), .cfg_podd(podd)
);

integer errors = 0, checks = 0, rx_ok = 0, rx_bad = 0, irqs = 0, txs = 0, perr = 0;
wire [22:0] o_n = {dat_n, ack_n, txd_n, dtr_n, txi_n, rxi_n, 1'b0, 1'b0};
wire [22:0] o_r = {dat_r, ack_r, txd_r, dtr_r, txi_r, rxi_r, 1'b0, 1'b0};

always @(posedge clk)
begin
   checks = checks + 1;
   if (o_n !== o_r)
   begin
      errors = errors + 1;
      if (errors < 10) $display("MISMATCH t=%0t new=%h ref=%h", $time, o_n, o_r);
   end
   if (rxi_n === 1'b1) irqs = irqs + 1;
end
always @(negedge txd_n) txs = txs + 1;

// classic Wishbone cycles
task wb_write(input [2:0] a, input [15:0] d);
begin
   @(negedge clk); adr = a; dat = d; we = 1; cyc = 1; stb = 1;
   @(posedge ack_n); @(posedge clk); @(negedge clk); cyc = 0; stb = 0; we = 0;
   @(negedge clk);
end
endtask

reg [15:0] rd;
task wb_read(input [2:0] a);
begin
   @(negedge clk); adr = a; we = 0; cyc = 1; stb = 1;
   @(posedge ack_n); rd = dat_n; @(posedge clk); @(negedge clk); cyc = 0; stb = 0;
   @(negedge clk);
end
endtask

reg [7:0] mask;
task send_recv(input [7:0] b);
   integer n;
begin
   mask = (nbit == 2'b00) ? 8'h1f : (nbit == 2'b01) ? 8'h3f : (nbit == 2'b10) ? 8'h7f : 8'hff;
   wb_write(3'd6, {8'h00, b});            // TX hold register
   n = 0;
   rd = 0;
   while (!rd[7] && n < 400)              // poll RX CSR done flag
   begin
      repeat (40) @(negedge clk);
      wb_read(3'd0);
      n = n + 1;
   end
   wb_read(3'd0);
   if (rd[15]) perr = perr + 1;
   wb_read(3'd2);                         // RX buffer, clears the flag
   if (rd[7:0] === (b & mask)) rx_ok = rx_ok + 1; else rx_bad = rx_bad + 1;
end
endtask

task fmt(input [1:0] nb, input ns, input pe, input po);
begin
   @(negedge clk); nbit = nb; nstp = ns; pena = pe; podd = po;
   repeat (50) @(negedge clk);
end
endtask

integer i;
initial
begin
   repeat (10) @(negedge clk); rst = 0;
   wb_write(3'd0, 16'o000100);            // RX interrupt enable
   wb_write(3'd4, 16'o000100);            // TX interrupt enable
   fmt(2'b11, 0, 0, 0);  send_recv(8'h55); send_recv(8'hA3); send_recv(8'h00);
   fmt(2'b11, 1, 1, 0);  send_recv(8'h5A); send_recv(8'hFF);
   fmt(2'b11, 0, 1, 1);  send_recv(8'h81);
   fmt(2'b10, 0, 0, 0);  send_recv(8'h7F); send_recv(8'h41);
   fmt(2'b01, 0, 1, 0);  send_recv(8'h2B);
   fmt(2'b00, 1, 0, 0);  send_recv(8'h15);
   @(negedge clk); rx_ack = 1; @(negedge clk); rx_ack = 0;  // interrupt acknowledge
   @(negedge clk); tx_ack = 1; @(negedge clk); tx_ack = 0;
   fmt(2'b11, 0, 0, 0);
   tst = 1;                               // test mode: internal loopback
   wb_write(3'd4, 16'o000104);
   send_recv(8'hC3);
   wb_write(3'd4, 16'o000101);            // break
   repeat (500) @(negedge clk);
   wb_write(3'd4, 16'o000100);
   tst = 0;
   cts_n = 1; repeat (50) @(negedge clk);  // transmitter disabled
   wb_write(3'd6, 16'h0042);
   repeat (3000) @(negedge clk);
   cts_n = 0; repeat (3000) @(negedge clk);
   rst = 1; repeat (5) @(negedge clk); rst = 0; repeat (100) @(negedge clk);
   $display("checks=%0d errors=%0d rx_ok=%0d rx_bad=%0d parity_err=%0d rx_irq_clocks=%0d tx_starts=%0d",
            checks, errors, rx_ok, rx_bad, perr, irqs, txs);
   if (errors == 0 && rx_bad == 0 && rx_ok == 11 && irqs > 0 && txs > 10)
      $display("PASS");
   else
      $display("FAIL");
   $finish;
end

initial begin #500000000; $display("FAIL timeout"); $finish; end
endmodule
