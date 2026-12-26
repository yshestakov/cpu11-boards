// SPDX-License-Identifier: MIT
//
// Scripted run of wb_panel that writes the bytes on both directions to files, for tools/test_panel_proto.py
// (the Python decoder and encoder are checked against the real RTL):
//   panel_from_fpga.hex   every byte the panel sent, one hex number per line
//   panel_to_fpga.hex     every byte the host sent
//   panel_expect.txt      the state at the end: leds, keys (effective), n_leds, n_keys, cpu, pll
//
`timescale 1ns / 100ps

module wb_panel_dump_tb();
localparam N_OUT = 8, N_IN = 5;
reg clk = 0;
initial forever #5 clk = ~clk;

reg              rst = 1;
reg  [N_OUT-1:0] out_i = 8'hA5;
reg  [N_IN-1:0]  in_i = 0;
wire [N_IN-1:0]  in_o;
reg  [7:0]       rx_data = 0;
reg              rx_valid = 0;
wire [7:0]       tx_data;
wire             tx_valid;

wb_panel #(.N_OUT(N_OUT), .N_IN(N_IN), .CPU_ID(5), .PLL_MHZ(105), .BOARD_ID(1), .GAP_CLKS(30), .REFRESH_CLKS(0)) dut
(
   .clk(clk), .rst(rst), .out_i(out_i), .in_i(in_i), .in_o(in_o), .stat_i(256'd0),
   .rx_data_i(rx_data), .rx_valid_i(rx_valid), .rx_ready_o(),
   .tx_data_o(tx_data), .tx_valid_o(tx_valid), .tx_ready_i(1'b1)
);

integer f_from, f_to, f_exp;

always @(posedge clk) if (tx_valid) $fdisplay(f_from, "%02x", tx_data);

task host(input [7:0] b);
begin
   @(posedge clk); rx_data <= b; rx_valid <= 1;
   @(posedge clk); rx_valid <= 0;
   $fdisplay(f_to, "%02x", b);
end
endtask

initial
begin
   f_from = $fopen("panel_from_fpga.hex", "w");
   f_to   = $fopen("panel_to_fpga.hex", "w");
   f_exp  = $fopen("panel_expect.txt", "w");
   repeat (5) @(posedge clk); rst = 0;
   repeat (200) @(posedge clk);          // the report after the reset
   host(8'h81);                          // INFO
   host(8'h80);                          // everything
   repeat (200) @(posedge clk);
   out_i = 8'h3C;
   in_i  = 5'b00010;                     // physical key 1
   repeat (200) @(posedge clk);
   host(8'h4A);                          // virtual keys 1 and 3 (nibble 0 = 1010)
   host(8'h51);                          // virtual key 4 (nibble 1 = 0001)
   repeat (200) @(posedge clk);
   $fdisplay(f_exp, "leds %0d", out_i);
   $fdisplay(f_exp, "keys %0d", in_o);
   $fdisplay(f_exp, "n_leds %0d", N_OUT);
   $fdisplay(f_exp, "n_keys %0d", N_IN);
   $fdisplay(f_exp, "cpu 5");
   $fdisplay(f_exp, "pll 105");
   $fdisplay(f_exp, "board 1");
   $fclose(f_from); $fclose(f_to); $fclose(f_exp);
   $finish;
end
endmodule
