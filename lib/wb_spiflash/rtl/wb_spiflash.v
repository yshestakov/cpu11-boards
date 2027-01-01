// SPDX-License-Identifier: MIT
//
// wb_spiflash - a READ-ONLY reader of a serial NOR flash (the PUYA P25Q32U of the Tang Nano 9K, 32 Mbit) as a Wishbone slave of 16-bit registers (docs/spiflash.md)
//
// Read-only is a property of the hardware, not a convention: the CPU never supplies an opcode byte. It picks an operation in CTL, and the controller sends one of three fixed
// opcodes: 9F (JEDEC ID), 05 (read status register 1), 03 (READ, 24-bit address). No write enable, erase, program or power-down opcode exists in this module.
//
// Registers (word access, byte offsets in octal as in the rest of the repo; the decode is wb_adr_i[5:1]):
//   00 ADRL  r/w  address bits 15:0 of op 3
//   02 ADRH  r/w  address bits 23:16 in bits 7:0 (the upper bits read as 0)
//   04 CTL   w    bits 1:0 = operation: 1 = JEDEC ID (opcode 9F), 2 = status (05), 3 = READ (03 + ADR); 0 = nothing. A write while BUSY is ignored.   r: the last operation
//   06 CNT   r/w  bits 3:0 = number of data bytes minus one (0 .. 15: 1 .. 16 bytes); ignored while BUSY
//   10 STA   r    bit 0 BUSY, bit 1 DONE (set at the end of an operation, cleared by the next start)
//   12 SQCTL w: bit 0 = 1 starts the sequential read at ADR (READ 03, CS# stays low); bit 6 = 1 stops it (CS# high). Other values do nothing, so INC of the status
//            (a write of the status + 1: 0x02 or 0x82 while it runs) is harmless: the loader of the paper tape reader PC11, which starts a read with INC @PRS, runs on this register pair (SQCTL, SQD) unchanged.
//            r: bit 0 = active, bit 7 = a byte is ready (like PRS of the paper tape reader PC11)
//   14 SQD   r    the byte (bits 7:0); the read takes it and the next byte is clocked in (SCK stops between the bytes while the last one is not taken)
//   40 .. 56 RX  the 16 received bytes as 8 words: byte 2n in the low half, byte 2n+1 in the high half (the order of the PDP-11)
//
// Mode 0 SPI: SCK idles low, CS_N idles high, MOSI changes while SCK is low, MISO is sampled in the second clock of the high phase. SCK is the clock / (2 * CLKDIV);
// CS_N is low for CLKDIV clocks before the first and after the last SCK edge and high for 2 * CLKDIV clocks between two operations.
//
module wb_spiflash #(
   parameter ADDR_W = 22,
   parameter CLKDIV = 4              // clocks per half period of SCK (at least 2): 22.5 MHz / 8 = 2.8 MHz
)(
   input                wb_clk_i,
   input                wb_rst_i,
   input  [ADDR_W-1:0]  wb_adr_i,
   input  [15:0]        wb_dat_i,
   output reg [15:0]    wb_dat_o,
   input                wb_cyc_i,
   input                wb_stb_i,
   input                wb_we_i,
   input  [1:0]         wb_sel_i,
   output               wb_ack_o,
   // the flash
   output               sf_clk_o,
   output               sf_cs_n_o,
   output               sf_mosi_o,
   input                sf_miso_i
);
localparam [2:0] S_IDLE = 3'd0, S_SETUP = 3'd1, S_LOW = 3'd2, S_HIGH = 3'd3, S_HOLD = 3'd4, S_GAP = 3'd5, S_PAUSE = 3'd6;
localparam SAMP = CLKDIV - 2;       // the count of ph at the sample (the second clock of the high phase)

reg         ack;
reg  [1:0]  op;
reg  [23:0] adr;
reg  [3:0]  cnt;
reg         busy, done;
reg         seq, sqrdy;               // sequential read active, a byte is waiting in sqd
reg  [7:0]  sqd;
reg  [7:0]  rx [0:15];
reg  [31:0] tx;
reg  [5:0]  cbits;                  // 8 or 32 bits of command
reg  [7:0]  tot, bc;                // total bits, bits done
reg  [3:0]  bidx;
reg  [2:0]  dbit;
reg  [7:0]  rxsh;
reg  [2:0]  st;
reg  [7:0]  ph;
reg         sck, cs_n, mosi;
reg         m1, m2;
integer     i;

initial
begin
   for (i = 0; i < 16; i = i + 1) rx[i] = 8'h00;
   seq = 1'b0; sqrdy = 1'b0; sqd = 8'h00; adr = 24'h0; cnt = 4'h0; ack = 1'b0; wb_dat_o = 16'h0; st = S_IDLE; sck = 1'b0; cs_n = 1'b1; mosi = 1'b0;
   busy = 1'b0; done = 1'b0; op = 2'b00; ph = 8'd0; m1 = 1'b1; m2 = 1'b1; tx = 32'h0; cbits = 6'd8; tot = 8'd0; bc = 8'd0; bidx = 4'd0; dbit = 3'd0; rxsh = 8'h00;
end

wire        sel = wb_cyc_i & wb_stb_i;
wire        wr  = sel & wb_we_i & ~ack;
wire  [4:0] ra  = wb_adr_i[5:1];
wire        start = wr & (ra == 5'd2) & (wb_dat_i[1:0] != 2'b00) & ~busy & wb_sel_i[0];
wire        sqstart = wr & (ra == 5'd5) & wb_dat_i[0] & ~wb_dat_i[6] & ~busy & wb_sel_i[0];
wire        sqstop  = wr & (ra == 5'd5) & wb_dat_i[6] & wb_sel_i[0];
wire        sqtake  = sel & ~wb_we_i & ~ack & (ra == 5'd6);   // the first clock of a read of SQD

wire [15:0] rxw = {rx[{ra[2:0], 1'b1}], rx[{ra[2:0], 1'b0}]};

always @(posedge wb_clk_i)
begin
   ack <= sel & ~ack;
   if (sel)
      case (ra)
      5'd0:    wb_dat_o <= adr[15:0];
      5'd1:    wb_dat_o <= {8'h00, adr[23:16]};
      5'd2:    wb_dat_o <= {14'h0, op};
      5'd3:    wb_dat_o <= {12'h0, cnt};
      5'd4:    wb_dat_o <= {14'h0, done, busy};
      5'd5:    wb_dat_o <= {8'h00, sqrdy, 6'h00, seq};
      5'd6:    wb_dat_o <= {8'h00, sqd};
      default: wb_dat_o <= ra[4] ? rxw : 16'h0000;
      endcase
end
assign wb_ack_o = ack;

always @(posedge wb_clk_i)
begin
   m1 <= sf_miso_i;
   m2 <= m1;
   if (wb_rst_i)
   begin
      st <= S_IDLE; sck <= 1'b0; cs_n <= 1'b1; mosi <= 1'b0; busy <= 1'b0; done <= 1'b0; op <= 2'b00; ph <= 8'd0; seq <= 1'b0; sqrdy <= 1'b0;
   end
   else
   begin
      if (wr & ~busy)
      begin
         if (ra == 5'd0 && wb_sel_i[0]) adr[7:0]   <= wb_dat_i[7:0];
         if (ra == 5'd0 && wb_sel_i[1]) adr[15:8]  <= wb_dat_i[15:8];
         if (ra == 5'd1 && wb_sel_i[0]) adr[23:16] <= wb_dat_i[7:0];
         if (ra == 5'd3 && wb_sel_i[0]) cnt        <= wb_dat_i[3:0];
      end
      if (sqtake) sqrdy <= 1'b0;
      case (st)
      S_IDLE:
         if (sqstart)
         begin                                       // the same command as op 3, then bytes for ever
            op <= 2'd3; tx <= {8'h03, adr}; cbits <= 6'd32; tot <= 8'd0; bc <= 8'd0; bidx <= 4'd0; dbit <= 3'd0;
            seq <= 1'b1; sqrdy <= 1'b0; busy <= 1'b1; done <= 1'b0; cs_n <= 1'b0; st <= S_SETUP; ph <= CLKDIV - 1;
         end
         else if (start)
         begin
            op   <= wb_dat_i[1:0];
            case (wb_dat_i[1:0])                     // the only three opcodes this module can send
            2'd1:    begin tx <= {8'h9F, 24'h0};  cbits <= 6'd8;  end
            2'd2:    begin tx <= {8'h05, 24'h0};  cbits <= 6'd8;  end
            default: begin tx <= {8'h03, adr};    cbits <= 6'd32; end
            endcase
            tot  <= ((wb_dat_i[1:0] == 2'd3) ? 8'd32 : 8'd8) + {1'b0, cnt, 3'b000} + 8'd8;
            bc   <= 8'd0; bidx <= 4'd0; dbit <= 3'd0;
            busy <= 1'b1; done <= 1'b0; cs_n <= 1'b0; st <= S_SETUP; ph <= CLKDIV - 1;
         end
      S_SETUP:
         if (ph == 8'd0) begin st <= S_LOW; ph <= CLKDIV - 1; mosi <= tx[31]; end
         else ph <= ph - 1'b1;
      S_LOW:
         if (ph == 8'd0) begin sck <= 1'b1; st <= S_HIGH; ph <= CLKDIV - 1; end
         else ph <= ph - 1'b1;
      S_HIGH:
         begin
            if (ph == SAMP)
            begin
               rxsh <= {rxsh[6:0], m2};
               if (bc >= {2'b00, cbits})
               begin
                  if (dbit == 3'd7) begin rx[bidx] <= {rxsh[6:0], m2}; bidx <= bidx + 1'b1; end
                  dbit <= dbit + 1'b1;
               end
            end
            if (ph == 8'd0)
            begin
               sck <= 1'b0;
               if (seq && bc >= {2'b00, cbits} && dbit == 3'd0)
               begin                                 // a byte is complete: hand it over, wait until it is taken
                  sqd <= rxsh; sqrdy <= 1'b1; st <= S_PAUSE; ph <= CLKDIV - 1;
               end
               else if (!seq && bc == tot - 8'd1) begin st <= S_HOLD; ph <= CLKDIV - 1; mosi <= 1'b0; end
               else
               begin
                  if (!(seq && bc >= {2'b00, cbits})) bc <= bc + 1'b1;    // in the stream the counter stops at the first data bit
                  tx <= {tx[30:0], 1'b0}; st <= S_LOW; ph <= CLKDIV - 1;
                  mosi <= (bc + 8'd1 < {2'b00, cbits}) ? tx[30] : 1'b0;
               end
            end
            else ph <= ph - 1'b1;
         end
      S_HOLD:
         if (ph == 8'd0) begin cs_n <= 1'b1; st <= S_GAP; ph <= 2 * CLKDIV - 1; end
         else ph <= ph - 1'b1;
      S_GAP:
         if (ph == 8'd0) begin st <= S_IDLE; busy <= 1'b0; done <= 1'b1; seq <= 1'b0; end
         else ph <= ph - 1'b1;
      S_PAUSE:
         if (!sqrdy) begin tx <= {tx[30:0], 1'b0}; mosi <= 1'b0; st <= S_LOW; ph <= CLKDIV - 1; end
      default: st <= S_IDLE;
      endcase
      if (sqstop && seq && st != S_HOLD && st != S_GAP)
      begin                                          // stop the stream: SCK low, CS# high after the hold time
         sck <= 1'b0; mosi <= 1'b0; sqrdy <= 1'b0; st <= S_HOLD; ph <= CLKDIV - 1;
      end
   end
end

assign sf_clk_o   = sck;
assign sf_cs_n_o  = cs_n;
assign sf_mosi_o  = mosi;
endmodule
