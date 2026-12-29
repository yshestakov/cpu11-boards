// SPDX-License-Identifier: MIT
//
// wb_sdsrv - the SD card for the HOST, without a CPU: a byte stream (a channel of wb_uart_mux) that reads and writes the 16 registers of the SD controller
//            through the second master port of wb_sdio (m_*), and moves FIFO data in bulk. The sequences (card initialisation, CMD17, CMD18, CMD24)
//            are made by the host (tools/sdsrv.py); the module only carries register accesses, so it needs no knowledge of the card.
//
// Frames, the host is the initiator, one request at a time (the same shape as wb_dbg, docs/wb-dbg.md section 2):
//
//    request:   STX  cmd  len  payload[len]  cks
//    response:  STX  st   len  payload[len]  cks
//
//    STX = 0x02, len = 0 .. 255, cks = the two's complement of the sum of the bytes from cmd (st) to the end of the payload (the sum of cmd, len, the payload
//    and cks is 0 modulo 256). A frame with a bad checksum, or one that stops for more than 4 ms inside, is dropped without an answer (the host times out and repeats:
//    every command is safe to repeat except RD_FIFO, which advances the FIFO of the card, and the host reads the CMD register to see what happened).
//
//    cmd   name      payload            response payload
//    0x01  RD_REG    a                  4 bytes, the register a (0 .. 15), LITTLE endian (the low byte first)
//    0x02  WR_REG    a, v[4]            -        v little endian
//    0x03  RD_FIFO   a, n               4*n bytes: n reads of the register a (n = 1 .. 63), each word with its MOST significant byte first: for FIFOA / FIFOB
//                                       that is the order in which the card sent the bytes of the block, so the stream is the block itself
//    0x04  WR_FIFO   a, w[4*n]          -        n = 1 .. 63 words (len = 1 + 4n), each word with its most significant byte first, written to the register a
//    0x7F  ID        -                  "SDS1", version
//
//    st = 0 OK, 1 unknown command or bad length, 2 bad register number (> 15).
//
// The registers of the controller (sdspi/doc/src/sdio.tex): 0 CMD, 1 ARG, 2 FIFOA, 3 FIFOB, 4 PHY. There is ONE read pointer for both FIFOs (docs/sdcard.md).
// With the CPU running a program that uses the card at the same time the two interfere: use this port with the CPU idle (wb_sdio serves the second master
// between two accesses of the CPU).
//
module wb_sdsrv #(
   parameter CLK_HZ  = 50000000,         // the clock of the module: the 4 ms timeout inside a frame
   parameter VERSION = 1
)(
   input                clk_i,
   input                rst_i,
   // the byte stream of the channel of wb_uart_mux
   input  [7:0]         rx_data_i,       // host -> device
   input                rx_valid_i,
   output               rx_ready_o,
   output reg [7:0]     tx_data_o,       // device -> host
   output reg           tx_valid_o,
   input                tx_ready_i,
   // the second master port of wb_sdio
   output reg           m_cyc_o,
   output reg           m_stb_o,
   output reg           m_we_o,
   output reg [3:0]     m_adr_o,
   output reg [31:0]    m_dat_o,
   output [3:0]         m_sel_o,
   input                m_stall_i,
   input                m_ack_i,
   input  [31:0]        m_dat_i
);
localparam [7:0] C_RD_REG = 8'h01, C_WR_REG = 8'h02, C_RD_FIFO = 8'h03, C_WR_FIFO = 8'h04, C_ID = 8'h7F;
localparam [3:0] S_STX = 4'd0, S_CMD = 4'd1, S_LEN = 4'd2, S_PAY = 4'd3, S_CKS = 4'd4, S_EXEC = 4'd5,
                 S_MI = 4'd6, S_MW = 4'd7, S_TX = 4'd8, S_FW = 4'd9;
localparam [31:0] TMO = CLK_HZ / 250;    // 4 ms

assign m_sel_o = 4'hF;

reg  [3:0]  state;
reg  [7:0]  cmd, len, idx, sum;
reg  [7:0]  stt;                          // the status of the response
reg  [7:0]  buffer [0:255];               // WR_FIFO data: payload bytes 1 .. 4n at 0 .. 4n-1 (one write port, one registered read port: a block RAM)
reg  [7:0]  p0, p1, p2, p3, p4;           // the first five payload bytes: register number, value or count
reg  [7:0]  ra, rbase, bq;                // read address, base of the word being fetched, the registered read of buffer
reg  [7:0]  wa;
reg  [31:0] sh;                           // the word being assembled from the buffer
reg  [2:0]  fc;                           // fetch step
reg  [7:0]  rbuf [0:7];                   // the payload of a short response
reg  [7:0]  rlen;                         // length of the response payload
reg  [7:0]  ti;                           // position in the response: 0 STX, 1 st, 2 len, 3 .. the payload, then the checksum
reg  [7:0]  txsum;
reg  [5:0]  words;                        // words left of a RD_FIFO / WR_FIFO
reg  [1:0]  after;                        // what follows an access of the master: 0 RD_REG, 1 RD_FIFO word, 2 WR_REG / WR_FIFO word
reg         have;                         // a RD_FIFO word is in word32
reg  [31:0] word32;
reg  [31:0] tmo;

assign rx_ready_o = (state <= S_CKS);
wire        rx_take = rx_valid_i & rx_ready_o;

wire [7:0]  cks_ok = sum + rx_data_i;     // (the sum of the frame) + cks

always @(posedge clk_i) bq <= buffer[ra];

always @(posedge clk_i)
begin
   if (rst_i)
   begin
      state <= S_STX; tx_valid_o <= 1'b0; m_cyc_o <= 1'b0; m_stb_o <= 1'b0; m_we_o <= 1'b0; tmo <= 32'd0;
   end
   else
   begin
      if (tx_valid_o && tx_ready_i) tx_valid_o <= 1'b0;
      // the timeout inside a frame
      if (state == S_STX || state > S_CKS) tmo <= 32'd0;
      else if (rx_take) tmo <= 32'd0;
      else if (tmo >= TMO) begin state <= S_STX; tmo <= 32'd0; end
      else tmo <= tmo + 32'd1;

      case (state)
      S_STX: if (rx_take && rx_data_i == 8'h02) state <= S_CMD;
      S_CMD: if (rx_take) begin cmd <= rx_data_i; sum <= rx_data_i; state <= S_LEN; end
      S_LEN: if (rx_take)
             begin
                len <= rx_data_i; sum <= sum + rx_data_i; idx <= 8'd0;
                state <= (rx_data_i == 8'd0) ? S_CKS : S_PAY;
             end
      S_PAY: if (rx_take)
             begin
                sum <= sum + rx_data_i; idx <= idx + 8'd1;
                case (idx)
                8'd0: p0 <= rx_data_i;
                8'd1: p1 <= rx_data_i;
                8'd2: p2 <= rx_data_i;
                8'd3: p3 <= rx_data_i;
                8'd4: p4 <= rx_data_i;
                default: ;
                endcase
                if (idx != 8'd0) begin buffer[idx - 8'd1] <= rx_data_i; end
                if (idx + 8'd1 == len) state <= S_CKS;
             end
      S_CKS: if (rx_take)
             begin
                if (cks_ok == 8'h00) state <= S_EXEC; else state <= S_STX;   // a bad frame: no answer
             end
      S_EXEC:
         begin
            stt <= 8'd0; rlen <= 8'd0; ti <= 8'd0; have <= 1'b0; idx <= 8'd0;
            case (cmd)
            C_ID:
               begin
                  rbuf[0] <= "S"; rbuf[1] <= "D"; rbuf[2] <= "S"; rbuf[3] <= "1"; rbuf[4] <= VERSION[7:0]; rlen <= 8'd5;
                  state <= S_TX;
               end
            C_RD_REG:
               if (len != 8'd1) begin stt <= 8'd1; state <= S_TX; end
               else if (p0 > 8'd15) begin stt <= 8'd2; state <= S_TX; end
               else begin m_adr_o <= p0[3:0]; m_we_o <= 1'b0; after <= 2'd0; rlen <= 8'd4; state <= S_MI; end
            C_WR_REG:
               if (len != 8'd5) begin stt <= 8'd1; state <= S_TX; end
               else if (p0 > 8'd15) begin stt <= 8'd2; state <= S_TX; end
               else
               begin
                  m_adr_o <= p0[3:0]; m_we_o <= 1'b1; m_dat_o <= {p4, p3, p2, p1};
                  words <= 6'd0; after <= 2'd2; state <= S_MI;
               end
            C_RD_FIFO:
               if (len != 8'd2 || p1 == 8'd0 || p1 > 8'd63) begin stt <= 8'd1; state <= S_TX; end
               else if (p0 > 8'd15) begin stt <= 8'd2; state <= S_TX; end
               else begin m_adr_o <= p0[3:0]; m_we_o <= 1'b0; words <= p1[5:0]; rlen <= {p1[5:0], 2'b00}; state <= S_TX; end
            C_WR_FIFO:
               if (len < 8'd5 || (len[1:0] != 2'b01) || len > 8'd253) begin stt <= 8'd1; state <= S_TX; end
               else if (p0 > 8'd15) begin stt <= 8'd2; state <= S_TX; end
               else
               begin
                  m_adr_o <= p0[3:0]; m_we_o <= 1'b1; words <= (len - 8'd1) >> 2; rbase <= 8'd0; fc <= 3'd0;
                  after <= 2'd2; state <= S_FW;
               end
            default: begin stt <= 8'd1; state <= S_TX; end
            endcase
         end
      S_MI:                                // issue the access: stb until the controller takes it
         begin
            m_cyc_o <= 1'b1; m_stb_o <= 1'b1;
            if (m_stb_o && !m_stall_i) begin m_stb_o <= 1'b0; state <= S_MW; end
         end
      S_MW:
         if (m_ack_i)
         begin
            m_cyc_o <= 1'b0; m_stb_o <= 1'b0;
            case (after)
            2'd0: begin                      // RD_REG: the word, little endian
                     rbuf[0] <= m_dat_i[7:0]; rbuf[1] <= m_dat_i[15:8]; rbuf[2] <= m_dat_i[23:16]; rbuf[3] <= m_dat_i[31:24];
                     state <= S_TX;
                  end
            2'd1: begin word32 <= m_dat_i; have <= 1'b1; state <= S_TX; end   // RD_FIFO: one word, the response goes on
            default:                         // WR_REG / WR_FIFO: the next word, or the response
                  if (cmd == C_WR_FIFO && words > 6'd1)
                  begin
                     words <= words - 6'd1; rbase <= rbase + 8'd4; fc <= 3'd0;
                     state <= S_FW;
                  end
                  else state <= S_TX;
            endcase
         end
      S_FW:                                // fetch the four bytes of the next word from the buffer (registered read: the byte of the address of step n arrives at step n + 2)
         begin
            if (fc < 3'd4) ra <= rbase + {5'd0, fc[1:0]};
            if (fc >= 3'd2) sh <= {sh[23:0], bq};
            if (fc == 3'd5) begin m_dat_o <= {sh[23:0], bq}; state <= S_MI; end
            else fc <= fc + 3'd1;
         end
      S_TX:
         if (!tx_valid_o)
         begin
            if (ti == 8'd0) begin tx_data_o <= 8'h02; tx_valid_o <= 1'b1; ti <= 8'd1; txsum <= 8'd0; end
            else if (ti == 8'd1) begin tx_data_o <= stt; tx_valid_o <= 1'b1; txsum <= txsum + stt; ti <= 8'd2; end
            else if (ti == 8'd2) begin tx_data_o <= rlen; tx_valid_o <= 1'b1; txsum <= txsum + rlen; ti <= 8'd3; idx <= 8'd0; end
            else if (idx < rlen)
            begin
               if (cmd == C_RD_FIFO && stt == 8'd0)
               begin
                  if (idx[1:0] == 2'b00 && !have) begin after <= 2'd1; state <= S_MI; end   // the next word of the FIFO
                  else
                  begin
                     case (idx[1:0])
                     2'd0: tx_data_o <= word32[31:24];
                     2'd1: tx_data_o <= word32[23:16];
                     2'd2: tx_data_o <= word32[15:8];
                     default: tx_data_o <= word32[7:0];
                     endcase
                     txsum <= txsum + (idx[1:0] == 2'd0 ? word32[31:24] : idx[1:0] == 2'd1 ? word32[23:16] : idx[1:0] == 2'd2 ? word32[15:8] : word32[7:0]);
                     tx_valid_o <= 1'b1; idx <= idx + 8'd1;
                     if (idx[1:0] == 2'b11) have <= 1'b0;
                  end
               end
               else begin tx_data_o <= rbuf[idx[2:0]]; txsum <= txsum + rbuf[idx[2:0]]; tx_valid_o <= 1'b1; idx <= idx + 8'd1; end
            end
            else if (idx == rlen) begin tx_data_o <= 8'd0 - txsum; tx_valid_o <= 1'b1; idx <= idx + 8'd1; end
            else state <= S_STX;
         end
      default: state <= S_STX;
      endcase
   end
end
endmodule
