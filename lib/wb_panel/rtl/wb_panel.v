// SPDX-License-Identifier: MIT
//
// wb_panel - virtual GPIO panel on a byte stream (one channel of wb_uart_mux)
//
// Makes the indicators and buttons of a board reachable over the serial link, for remote work:
//   out_i  N_OUT observed outputs (LEDs, 1 = lit) are reported to the host
//   in_i   N_IN physical inputs (buttons/keys, 1 = pressed) are reported to the host
//   in_o   N_IN effective inputs = in_i | the virtual presses of the host (give this to the logic)
// The block knows nothing about a board: the numbers of signals are parameters (0 < N <= 15), polarity is
// 1 = active, the top level adapts the pins. The host learns the sizes from the block (see INFO), so the host
// software needs no per-board constants. A display (7-segment) is not part of this block.
//
// Every byte is self-contained, so a lost byte damages one nibble only (until the next refresh):
//
//   bit 7 = 0   data byte   0 C NN VVVV
//                 C = 0 LED (output), 1 KEY (input);  NN = nibble number (signals 4*NN .. 4*NN+3);  VVVV = values
//                 FPGA -> host: the LED nibbles and the effective KEY nibbles, sent when a nibble changes
//                 host -> FPGA: the virtual KEY presses (OR-ed with the physical keys, held until changed);
//                               a LED byte or a nibble that does not exist is ignored
//   bit 7 = 1   control byte  1 OOO AAAA   (OOO opcode, AAAA argument)
//                 host -> FPGA   0  arg 0  report everything (all nibbles)
//                                   arg 1  report INFO (the bytes below, then nothing else)
//                 FPGA -> host   1  number of LEDs       (0..15)
//                                2  number of KEYs       (0..15)
//                                3  reserved (display)
//                                4  CPU ID: 1 vm1, 2 vm2, 3 vm3, 4 lsi, 5 t11, 6 f11, 7 am4 (not sent if 0)
//                                5  PLL: (frequency in MHz - 50) / 5, 50..125 MHz (not sent below 50 MHz)
//                                6  board ID: 1 qa7, 2 de0, 3 nano20k, 4 nano9k (not sent if 0)
//                                7  clock record (after the board ID, not sent if the clock is 0): 0xFA, then five bytes 0xF0|d, the BCD
//                                   digits of the system clock in units of 10 kHz, most significant first (ddd.dd MHz, 0.00 .. 999.99), then 0xFB.
//                                   arg 0..9 is a digit, 0xA (0xFA) starts and 0xB (0xFB) ends a record; a host drops a record with the wrong
//                                   number of digits and keeps the old value. Op 5 stays for hosts that do not know the record.
//                                7  memory record (after the clock record, not sent if MEM_TYPE is 0): 0xFC, then five bytes 0xF0|d, then 0xFD.
//                                   The digits: t, mm, ww: t the memory type (1 block RAM, 2 SDRAM, 3 DDR3, 4 PSRAM), mm = log2 of the size of the memory in KB
//                                   (00..99: 16 KB is 04, 256 MB is 18), ww the same for the window of it that the SoC maps for the CPU.
//                                   arg 0xC starts and 0xD ends the record, a start of either record discards one that is open.
//                                7  memory clock record (after the memory record, not sent if MEM_10KHZ is 0): 0xFA, the kind digit 1, five digits of the
//                                   clock that counts the latency of the memory (the SDRAM controller, the DDR3 interface) in units of 10 kHz, 0xFB. It is the
//                                   clock record with one digit more: a host that does not know it drops it (wrong number of digits).
//                                7  cache record (after the memory clock record, not sent if CACHE_BL is 0): 0xFA, the kind digit 2, five digits ll bb w,
//                                   0xFB: ll = log2 of the number of lines (00..99), bb = BL, the words of the memory per line (burst length, 01..99), w = log2
//                                   of the bytes of such a word (SDRAM 32 bit: 2; DDR3 16 bit: 1); the line is bb << w bytes, the cache 2**ll lines.
//                 host -> FPGA   0  arg 2  report the statistics record (only if STAT_TYPE != 0, else ignored)
//                 FPGA -> host   3  a hex nibble of the statistics record (only between its start and end marker)
//                                7  arg 0xE starts and 0xF ends the statistics record: 0xFE, the type, STAT_NIBBLES nibbles (op 3, arg = the nibble,
//                                   the most significant first, they are stat_i[4*STAT_NIBBLES-1 : 0] taken at the moment of the request), 0xFF.
//                                   Type 1 (wb_ddr3 cache): 36 nibbles = {hits[31:0], misses[31:0], evictions[31:0], slow[31:0], lat_max[15:0]}.
//                 reserved opcodes and arguments are ignored
//   All nibbles are also reported after the reset and every REFRESH_CLKS clocks (0 = never).
//
// The data bytes of changes are rate limited: GAP_CLKS between two of them (a LED written by a program in
// a loop does not flood the link); a report on request, after the reset and by refresh is not.
//
module wb_panel #(
   parameter N_OUT        = 8,          // LEDs, 1..15
   parameter N_IN         = 5,          // keys, 1..15
   parameter CPU_ID       = 0,          // see above, 0 - unknown
   parameter PLL_MHZ      = 0,          // system clock, MHz, 0 - unknown (op 5)
   parameter PLL_10KHZ    = 0,          // system clock in units of 10 kHz (op 7), 0 - from PLL_MHZ * 100
   parameter BOARD_ID     = 0,          // see above, 0 - unknown
   parameter MEM_TYPE     = 0,          // memory record (op 7, 0xC .. 0xD): 1 block RAM, 2 SDRAM, 3 DDR3, 4 PSRAM, 0 - not sent
   parameter MEM_KB_LOG2  = 0,          //   log2 of the size of the memory in KB, 0..99
   parameter MEM_10KHZ    = 0,          // memory clock record: the clock of the memory latency counters in units of 10 kHz, 0 - not sent
   parameter CACHE_AW     = 0,          // cache record: log2 of the number of lines
   parameter CACHE_BL     = 0,          //   words of the memory per line (burst length), 0 - the record is not sent
   parameter CACHE_WB2    = 0,          //   log2 of the bytes of a word of the memory
   parameter WIN_KB_LOG2  = 0,          //   log2 of the size of the window of the CPU in KB, 0..99
   parameter STAT_TYPE    = 0,          // statistics record: its type, 1..15 (1 - wb_ddr3 cache counters), 0 - none
   parameter STAT_NIBBLES = 0,          //   its size in nibbles, 1..64
   parameter STAT_GAP     = 0,          //   clocks between two bytes of the record (a channel FIFO of wb_uart_mux has 64 bytes and drops the rest: pace it at the link)
   parameter GAP_CLKS     = 100000,     // minimum time between two change bytes
   parameter REFRESH_CLKS = 0           // periodic report of everything, 0 - off
)(
   input                clk,
   input                rst,

   input  [N_OUT-1:0]   out_i,
   input  [N_IN-1:0]    in_i,
   output [N_IN-1:0]    in_o,
   input  [255:0]       stat_i,         // the statistics (the lowest 4 * STAT_NIBBLES bits are used), captured on request, may change at any time

   input  [7:0]         rx_data_i,      // from the host
   input                rx_valid_i,
   output               rx_ready_o,

   output [7:0]         tx_data_o,      // to the host
   output               tx_valid_o,
   input                tx_ready_i
);
initial
begin
   if (N_OUT < 1 || N_OUT > 15 || N_IN < 1 || N_IN > 15)
      $display("wb_panel: N_OUT and N_IN must be 1..15 (%0d, %0d)", N_OUT, N_IN);
end

localparam [3:0] NOUT4 = N_OUT;
localparam [3:0] NIN4  = N_IN;
localparam [3:0] CPU4  = CPU_ID;
localparam [3:0] BOARD4 = BOARD_ID;
localparam [3:0] PLL_ARG = (PLL_MHZ >= 50) ? ((PLL_MHZ - 50) / 5) : 4'd0;
localparam integer CLK10 = (PLL_10KHZ != 0) ? PLL_10KHZ : PLL_MHZ * 100;
localparam integer CLK10C = (CLK10 > 99999) ? 99999 : CLK10;          // 5 digits
localparam [3:0] CD4 = (CLK10C / 10000) % 10;
localparam [3:0] CD3 = (CLK10C / 1000) % 10;
localparam [3:0] CD2 = (CLK10C / 100) % 10;
localparam [3:0] CD1 = (CLK10C / 10) % 10;
localparam [3:0] CD0 = CLK10C % 10;
localparam integer MC10C = (MEM_10KHZ > 99999) ? 99999 : MEM_10KHZ;
localparam [3:0] MC4 = (MC10C / 10000) % 10;
localparam [3:0] MC3 = (MC10C / 1000) % 10;
localparam [3:0] MC2 = (MC10C / 100) % 10;
localparam [3:0] MC1 = (MC10C / 10) % 10;
localparam [3:0] MC0 = MC10C % 10;
localparam [3:0] KA2 = (CACHE_AW / 10) % 10;
localparam [3:0] KA1 = CACHE_AW % 10;
localparam [3:0] KB2 = (CACHE_BL / 10) % 10;
localparam [3:0] KB1 = CACHE_BL % 10;
localparam [3:0] KW  = CACHE_WB2;
localparam [3:0] MT4 = MEM_TYPE;
localparam [3:0] MD2 = (MEM_KB_LOG2 / 10) % 10;
localparam [3:0] MD1 = MEM_KB_LOG2 % 10;
localparam [3:0] WD2 = (WIN_KB_LOG2 / 10) % 10;
localparam [3:0] WD1 = WIN_KB_LOG2 % 10;

wire [15:0] out_w = out_i;
wire [15:0] in_w  = in_o;

//______________________________________________________________________________
//
// Receiver
//
reg  [15:0]  virt;                       // virtual presses
reg          req_all;                    // report all nibbles
reg          req_info;                   // report INFO
reg          req_stat;                   // report the statistics record

assign rx_ready_o = 1'b1;
assign in_o       = in_i | virt[N_IN-1:0];

wire         rx_ctl  = rx_data_i[7];
wire [2:0]   rx_op   = rx_data_i[6:4];
wire [3:0]   rx_arg  = rx_data_i[3:0];
wire         rx_cls  = rx_data_i[6];
wire [1:0]   rx_nib  = rx_data_i[5:4];

always @(posedge clk or posedge rst)
begin
   if (rst)
   begin
      virt     <= 16'd0;
      req_all  <= 1'b0;                  // the reset marks all slots to send (force_s)
      req_info <= 1'b0;
      req_stat <= 1'b0;
   end
   else
   begin
      if (all_taken)
         req_all <= 1'b0;
      if (info_taken)
         req_info <= 1'b0;
      if (stat_taken)
         req_stat <= 1'b0;
      if (rx_valid_i)
      begin
         if (rx_ctl)
         begin
            if (rx_op == 3'd0 && rx_arg == 4'd0) req_all  <= 1'b1;
            if (rx_op == 3'd0 && rx_arg == 4'd1) req_info <= 1'b1;
            if (rx_op == 3'd0 && rx_arg == 4'd2 && STAT_TYPE != 0 && STAT_NIBBLES != 0) req_stat <= 1'b1;
         end
         else
            if (rx_cls && (4 * rx_nib) < N_IN)
               virt[4*rx_nib +: 4] <= rx_arg;
      end
   end
end

//______________________________________________________________________________
//
// Transmitter: one byte at a time. INFO bytes first, then the nibbles: a round robin scan over the 8 slots
// {class, nibble}, a slot is sent when it was asked for (force) or when it changed (rate limited).
//
reg  [4:0]   info_pend;                  // LEDs, KEYs, CPU, PLL, board still to be sent
reg          clk_pend;                   // the clock record (op 7) is still to be sent, after info_pend
reg  [2:0]   clk_k;                      // its byte: 0 start, 1..5 digits, 6 end
reg          mem_pend;                   // the memory record is still to be sent, after the clock record
reg  [2:0]   mem_k;
reg          mclk_pend;                  // the memory clock record is still to be sent, after the memory record
reg          cach_pend;                  // the cache record is still to be sent, after the memory clock record
reg  [2:0]   cach_k;                     // its byte, as mclk_k
reg  [2:0]   mclk_k;                     // its byte: 0 start, 1 kind, 2..6 digits, 7 end                      // its byte: 0 start, 1..5 digits, 6 end
reg          stat_pend;                  // the statistics record is being sent, after the INFO
reg  [6:0]   stat_k;                     // its byte: 0 start, 1 type, 2..STAT_NIBBLES+1 nibbles, STAT_NIBBLES+2 end
reg  [255:0] stat_snap;                  // the statistics taken at the request
reg  [31:0]  stat_gap;                   // clocks until the next byte of the record may be sent
reg  [7:0]   force_s;                    // slots to send in any case
reg  [3:0]   sent [0:7];                 // what the host knows
reg  [2:0]   ptr;                        // scanned slot
reg  [31:0]  gap_cnt, ref_cnt;
reg          busy;
reg  [7:0]   tx_byte;

wire         s_cls = ptr[2];
wire [1:0]   s_nib = ptr[1:0];
wire [3:0]   s_cur = s_cls ? in_w[4*s_nib +: 4] : out_w[4*s_nib +: 4];
wire         s_ex  = (4 * s_nib) < (s_cls ? N_IN : N_OUT);
wire         s_chg = (s_cur != sent[ptr]);
wire         gap_ok = (gap_cnt == 32'd0);
wire         s_go  = s_ex & (force_s[ptr] | (s_chg & gap_ok));
wire         ref_hit = (REFRESH_CLKS != 0) & (ref_cnt == 32'd0);

wire         stat_go = stat_pend & (stat_gap == 32'd0);
wire         info_go = ~busy & ((info_pend != 5'd0) | clk_pend | mem_pend | mclk_pend | cach_pend | stat_go);
wire         scan_go = ~busy & (info_pend == 5'd0) & ~clk_pend & ~mem_pend & ~mclk_pend & ~cach_pend & ~stat_pend & s_go & ~req_all & ~ref_hit;   // not in the cycle that sets force_s

wire         all_taken  = req_all;
wire         info_taken = req_info;
wire         stat_taken = req_stat & ~stat_pend;           // a request that comes while a record is sent waits for its end

localparam [3:0] STAT4 = STAT_TYPE;
wire [6:0]   stat_n = stat_k - 7'd2;                       // the nibble being sent
wire [3:0]   stat_nib = stat_snap[4 * (STAT_NIBBLES - 1 - stat_n) +: 4];

integer i;
always @(posedge clk or posedge rst)
begin
   if (rst)
   begin
      info_pend <= 5'd0;
      clk_pend  <= 1'b0;
      clk_k     <= 3'd0;
      mem_pend  <= 1'b0;
      mem_k     <= 3'd0;
      mclk_pend <= 1'b0;
      mclk_k    <= 3'd0;
      cach_pend <= 1'b0;
      cach_k    <= 3'd0;
      stat_pend <= 1'b0;
      stat_k    <= 7'd0;
      stat_snap <= 256'd0;
      stat_gap  <= 32'd0;
      force_s   <= 8'hFF;
      for (i = 0; i < 8; i = i + 1) sent[i] <= 4'd0;
      ptr       <= 3'd0;
      gap_cnt   <= 32'd0;
      ref_cnt   <= REFRESH_CLKS;
      busy      <= 1'b0;
      tx_byte   <= 8'd0;
   end
   else
   begin
      if (gap_cnt != 32'd0)
         gap_cnt <= gap_cnt - 1'b1;
      if (REFRESH_CLKS != 0)
         ref_cnt <= ref_hit ? REFRESH_CLKS : ref_cnt - 1'b1;

      if (all_taken | ref_hit)
         force_s <= 8'hFF;
      if (info_taken)
      begin
         info_pend <= {BOARD_ID != 0, PLL_MHZ >= 50, CPU_ID != 0, N_IN > 0, N_OUT > 0};
         clk_pend  <= (CLK10C != 0);
         clk_k     <= 3'd0;
         mem_pend  <= (MEM_TYPE != 0);
         mem_k     <= 3'd0;
         mclk_pend <= (MEM_TYPE != 0) & (MC10C != 0);
         mclk_k    <= 3'd0;
         cach_pend <= (MEM_TYPE != 0) & (CACHE_BL != 0);
         cach_k    <= 3'd0;
      end

      if (stat_gap != 32'd0)
         stat_gap <= stat_gap - 1'b1;
      if (stat_taken)
      begin
         stat_pend <= 1'b1;
         stat_k    <= 7'd0;
         stat_snap <= stat_i;
      end

      if (busy)
      begin
         if (tx_ready_i)
            busy <= 1'b0;
      end
      else
         if (info_go)
         begin
            busy <= 1'b1;
            if (info_pend[0])
            begin
               tx_byte <= {1'b1, 3'd1, NOUT4};
               info_pend[0] <= 1'b0;
            end
            else if (info_pend[1])
            begin
               tx_byte <= {1'b1, 3'd2, NIN4};
               info_pend[1] <= 1'b0;
            end
            else if (info_pend[2])
            begin
               tx_byte <= {1'b1, 3'd4, CPU4};
               info_pend[2] <= 1'b0;
            end
            else if (info_pend[3])
            begin
               tx_byte <= {1'b1, 3'd5, PLL_ARG};
               info_pend[3] <= 1'b0;
            end
            else if (info_pend[4])
            begin
               tx_byte <= {1'b1, 3'd6, BOARD4};
               info_pend[4] <= 1'b0;
            end
            else if (clk_pend)
            begin                                          // the clock record
               case (clk_k)
                  3'd0:    tx_byte <= {1'b1, 3'd7, 4'hA};
                  3'd1:    tx_byte <= {1'b1, 3'd7, CD4};
                  3'd2:    tx_byte <= {1'b1, 3'd7, CD3};
                  3'd3:    tx_byte <= {1'b1, 3'd7, CD2};
                  3'd4:    tx_byte <= {1'b1, 3'd7, CD1};
                  3'd5:    tx_byte <= {1'b1, 3'd7, CD0};
                  default: tx_byte <= {1'b1, 3'd7, 4'hB};
               endcase
               clk_k <= clk_k + 1'b1;
               if (clk_k == 3'd6)
                  clk_pend <= 1'b0;
            end
            else if (mem_pend)
            begin                                          // the memory record
               case (mem_k)
                  3'd0:    tx_byte <= {1'b1, 3'd7, 4'hC};
                  3'd1:    tx_byte <= {1'b1, 3'd7, MT4};
                  3'd2:    tx_byte <= {1'b1, 3'd7, MD2};
                  3'd3:    tx_byte <= {1'b1, 3'd7, MD1};
                  3'd4:    tx_byte <= {1'b1, 3'd7, WD2};
                  3'd5:    tx_byte <= {1'b1, 3'd7, WD1};
                  default: tx_byte <= {1'b1, 3'd7, 4'hD};
               endcase
               mem_k <= mem_k + 1'b1;
               if (mem_k == 3'd6)
                  mem_pend <= 1'b0;
            end
            else if (mclk_pend)
            begin                                          // the memory clock record
               case (mclk_k)
                  3'd0:    tx_byte <= {1'b1, 3'd7, 4'hA};
                  3'd1:    tx_byte <= {1'b1, 3'd7, 4'd1};
                  3'd2:    tx_byte <= {1'b1, 3'd7, MC4};
                  3'd3:    tx_byte <= {1'b1, 3'd7, MC3};
                  3'd4:    tx_byte <= {1'b1, 3'd7, MC2};
                  3'd5:    tx_byte <= {1'b1, 3'd7, MC1};
                  3'd6:    tx_byte <= {1'b1, 3'd7, MC0};
                  default: tx_byte <= {1'b1, 3'd7, 4'hB};
               endcase
               mclk_k <= mclk_k + 1'b1;
               if (mclk_k == 3'd7)
                  mclk_pend <= 1'b0;
            end
            else if (cach_pend)
            begin                                          // the cache record
               case (cach_k)
                  3'd0:    tx_byte <= {1'b1, 3'd7, 4'hA};
                  3'd1:    tx_byte <= {1'b1, 3'd7, 4'd2};
                  3'd2:    tx_byte <= {1'b1, 3'd7, KA2};
                  3'd3:    tx_byte <= {1'b1, 3'd7, KA1};
                  3'd4:    tx_byte <= {1'b1, 3'd7, KB2};
                  3'd5:    tx_byte <= {1'b1, 3'd7, KB1};
                  3'd6:    tx_byte <= {1'b1, 3'd7, KW};
                  default: tx_byte <= {1'b1, 3'd7, 4'hB};
               endcase
               cach_k <= cach_k + 1'b1;
               if (cach_k == 3'd7)
                  cach_pend <= 1'b0;
            end
            else
            begin                                          // the statistics record
               if (stat_k == 7'd0)
                  tx_byte <= {1'b1, 3'd7, 4'hE};
               else if (stat_k == 7'd1)
                  tx_byte <= {1'b1, 3'd3, STAT4};
               else if (stat_k == STAT_NIBBLES + 2)
                  tx_byte <= {1'b1, 3'd7, 4'hF};
               else
                  tx_byte <= {1'b1, 3'd3, stat_nib};
               stat_k   <= stat_k + 1'b1;
               stat_gap <= STAT_GAP;
               if (stat_k == STAT_NIBBLES + 2)
                  stat_pend <= 1'b0;
            end
         end
         else
            if (scan_go)
            begin
               busy         <= 1'b1;
               tx_byte      <= {1'b0, s_cls, s_nib, s_cur};
               sent[ptr]    <= s_cur;
               if (~force_s[ptr])
                  gap_cnt   <= GAP_CLKS;
               force_s[ptr] <= 1'b0;
               ptr          <= ptr + 1'b1;
            end
            else
               if (info_pend == 5'd0)
                  ptr <= ptr + 1'b1;
   end
end

assign tx_valid_o = busy;
assign tx_data_o  = tx_byte;

endmodule
