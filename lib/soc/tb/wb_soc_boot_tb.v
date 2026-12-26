// SPDX-License-Identifier: MIT
//
// Test bench of the PDP-11 bootstrap loader on wb_soc (MUX = 1, READER = 1).
//
// RAM image: the loader at 037744 and the start vector (tools/boot_loader.py). The loader reads
// its tape from the reader PC11 at 177550, which is channel 1 of the multiplexed link: for every
// byte it needs the SoC sends one request token (a byte on channel 1) and this host model answers
// with the next byte of boot_test.tape.hex. The loader copies the program into place and jumps
// to it, the program prints LOADED and '@' on the console (channel 0).
//
// The test runs twice: after the first load the PDP-11 is reset over the link (ESC FE) and has to load
// the same tape again, which only works if the tape's restore stub left the loader unharmed.
//
// Checks: console text, one request token per tape byte, no drops, no framing errors.
//
`timescale 1ns / 100ps

`ifndef WB_SOC_START
`define WB_SOC_START 0               // the start word / BSEL of the CPU (t11: 5 = start at 0)
`endif

`ifdef WB_SOC_READER_FIFO
`define READER_FIFO_P 5              // the reader has a read-ahead FIFO of 32 bytes: it asks for batches of tokens, the byte 02 is the rewind token, every token gets an answer
`else
`define READER_FIFO_P 0
`endif

`ifdef WB_SOC_BOOTROM
`define BOOTROM_P 1                  // the CPU starts from 0173000, the boot ROM (wb_bootrom) has the absolute loader; the tape is a .lda (lib/wb_bootrom/sw)
`else
`define BOOTROM_P 0
`endif

`ifndef WB_TB_END_US
`define WB_TB_END_US 9000
`endif
`ifndef TAPE_N
`define TAPE_N 69
`endif

module wb_soc_boot_tb();

localparam SYSCLK    = 100000000;
localparam LINK_BAUD = 921600;
localparam BIT_CLKS  = SYSCLK/LINK_BAUD;
localparam ESC       = 8'h10;
localparam TAPE_N    = `TAPE_N;

reg         clk;
wire        sys_us, sys_ms, sys_rst, pwr_rst;
wire        uart_txd, uart_rts, tty_end, tty_stb;
wire  [7:0] tty_dat;
wire  [7:0] seg_hex0, seg_hex1, seg_hex2, seg_hex3, leds;
wire        uart_rxd;
wire [23:0] rx_drops, tx_drops;

initial
begin
   #100;
   dut.reset.count_db = 4;
   dut.reset.key_down = 0;
end

initial begin clk = 0; forever #5 clk = ~clk; end

reg         host_rst = 1;
initial begin repeat (5) @(posedge clk); host_rst = 0; end

//
// Host: serial transmitter
//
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

//
// Host: serial receiver and frame decoder, console text of channel 0, tokens of channel 1
//
wire [7:0]  r_data;
wire        r_valid, r_ferr;
wb_ser_rx #(.BIT_CLKS(BIT_CLKS)) host_rx
   (.clk(clk), .rst(host_rst), .rxd_i(uart_txd), .data_o(r_data), .valid_o(r_valid), .ferr_o(r_ferr));

reg [7:0]  con [0:255];
integer    con_n = 0, tokens = 0, tokens_sent = 0, other_n = 0, ferrs = 0, resyncs = 0, h_ch = 0, i;
reg        h_esc = 0, stop = 0;

integer rewinds = 0, tape_pos = 0;

task got_byte(input [7:0] b);
begin
   if (h_ch == 0) begin con[con_n] = b; con_n = con_n + 1; if (b == 8'h40) stop = 1; end
   else if (h_ch == 1)
   begin
`ifdef WB_SOC_READER_FIFO
      if (b == 8'h02) begin rewinds = rewinds + 1; tape_pos = 0; end        // the rewind token: no answer
      else tokens = tokens + 1;
`else
      tokens = tokens + 1;
`endif
   end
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
         if (r_data == ESC) got_byte(r_data);
         else if (r_data == 8'hFF) begin h_ch = 0; resyncs = resyncs + 1; end
         else if (r_data[7] && r_data[6:0] < 3) h_ch = r_data[6:0];
      end
      else if (r_data == ESC) h_esc = 1;
      else got_byte(r_data);
   end
end

//
// Host: the tape. One byte of the tape for every request token, on channel 1.
//
reg [7:0] tape [0:TAPE_N-1];
integer   host_ch = 0;
initial $readmemh("boot_test.tape.hex", tape);

`ifdef WB_SOC_READER_FIFO
// with the read-ahead the host answers every token in order, with a zero after the end of the tape (cpu11_mux.py --lda-blank)
always @(posedge clk)
   if (tokens > tokens_sent && !host_rst)
   begin
      tokens_sent = tokens_sent + 1;
      if (host_ch != 1) begin host_byte(ESC); host_byte(8'h81); host_ch = 1; end
      i = tape_pos;
      tape_pos = tape_pos + 1;
      if (i < TAPE_N && tape[i] == ESC) host_byte(ESC);
      host_byte((i < TAPE_N) ? tape[i] : 8'h00);
   end
`else
always @(posedge clk)
   if (tokens > tokens_sent && tokens_sent < TAPE_N && !host_rst)
   begin
      i = tokens_sent;
      tokens_sent = tokens_sent + 1;
      if (host_ch != 1) begin host_byte(ESC); host_byte(8'h81); host_ch = 1; end
      if (tape[i] == ESC) host_byte(ESC);
      host_byte(tape[i]);
   end
`endif

//
// Checks
//
integer errors = 0, checks = 0;
task expect(input cond, input [255:0] what);
begin
   checks = checks + 1;
   if (!cond) begin errors = errors + 1; $display("FAIL t=%0t: %0s", $time, what); end
end
endtask

integer ok;

task check_pass(input integer pass);
begin
   $write("pass %0d, console text on the link: ", pass);
   for (i = 0; i < con_n; i = i + 1) $write("%c", (con[i] > 8'o37 || con[i] == 8'o15 || con[i] == 8'o12) ? con[i] : 8'o52);
   $write("\n");
   // LOADED CR LF @
   ok = (con_n == 9) && con[0] == "L" && con[1] == "O" && con[2] == "A" && con[3] == "D" && con[4] == "E" && con[5] == "D"
        && con[6] == 8'o15 && con[7] == 8'o12 && con[8] == "@";
   expect(ok, "the loaded program printed LOADED CR LF @ on the console");
`ifdef WB_SOC_READER_FIFO
   expect(tokens >= TAPE_N, "the reader asked for at least the tape (read-ahead: more)");
   expect(rewinds >= pass, "the reader sent a rewind token after the configuration and after every reset");
`else
   expect(tokens == TAPE_N, "one request token for every tape byte (the loader asked for exactly the tape)");
   expect(tokens_sent == TAPE_N, "all tape bytes were sent");
`endif
end
endtask

initial
begin
   wait (stop);
   repeat (2000) @(posedge clk);
   check_pass(1);
   //
   // The loader must be usable again: the restore stub of the tape put it back. Reset the PDP-11
   // over the link (ESC FE), rewind the tape, and expect the same again.
   //
`ifndef WB_SOC_READER_FIFO
   stop = 0; con_n = 0; tokens = 0; tokens_sent = 0;
`else
   stop = 0; con_n = 0;                  // the tokens and the answers go on counting: some are in flight
`endif
   host_byte(ESC); host_byte(8'hFE);
   wait (stop);
   repeat (2000) @(posedge clk);
   check_pass(2);
   expect(ferrs == 0, "no framing errors");
   expect(other_n == 0, "nothing on channel 2");
   expect(rx_drops == 0 && tx_drops == 0, "no bytes dropped in the multiplexer");
   $display("checks=%0d errors=%0d tokens=%0d tape=%0d console_chars=%0d", checks, errors, tokens, TAPE_N, con_n);
   if (errors == 0) $display("PASS"); else $display("FAIL");
   $finish;
end

initial
begin
   #((`WB_TB_END_US) * 1000);
   $display("FAIL: watchdog (tokens=%0d sent=%0d console_chars=%0d)", tokens, tokens_sent, con_n);
   $finish;
end

wb_soc #(
`ifdef WB_SOC_T11
   .CPU_REGS(2),
   .ACK_UNMAPPED(1),
`endif
`ifdef WB_SOC_MEM32
   .MEM_AW(14),
`endif
`ifdef WB_SOC_GPIO14
   .GPIO_ADDR(22'o17777714),
   .GPIO_AMASK(22'o17777774),
`endif
`ifdef WB_SOC_GPIO_SEL1
   .GPIO_SEL(1),
`endif
`ifdef WB_SOC_VM1
   .CPU_REGS(1),
   .END_ADDR0(22'o17777674),
   .END_ADDR1(22'o17777676),
`endif
   .DEBOUNCE_MS(5),
   .DCLO_WIDTH(2),
   .BAUD_RATE(921600),
   .MUX(1),
   .READER(1),
   .READER_FIFO_AW(`READER_FIFO_P),
   .READER_QUIET_US(100),                // the host of this test bench answers a token in 11 us: 100 us of silence mean that the old answers are over
   .BOOT_ROM(`BOOTROM_P),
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
   .ext_bootrom(`BOOTROM_P),
   .ext_halt(1'b0),
   .ena_timer(1'b1),
   .ena_slow(1'b0),

   .uart_rxd(uart_rxd),
   .uart_txd(uart_txd),
   .uart_cts(1'b0),
   .uart_rts(uart_rts),
   .ch1_rx_ready_i(1'b1), .ch1_tx_data_i(8'h00), .ch1_tx_valid_i(1'b0),
   .ch2_rx_ready_i(1'b1), .ch2_tx_data_i(8'h00), .ch2_tx_valid_i(1'b0),
   .mux_rx_drops_o(rx_drops),
   .mux_tx_drops_o(tx_drops),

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
