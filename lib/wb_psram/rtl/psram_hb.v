// SPDX-License-Identifier: MIT
//
// psram_hb - HyperBus transaction engine for one x8 HyperRAM / pSRAM die (Winbond W955D8MBYA, 32 Mbit: the die behind each chip select of the
// embedded PSRAM of the Gowin GW1NR-9). Written from the datasheet (W955D8MBYA rev A01-001: sections 7 "Read/Write Transactions", 9 "Register
// space", 11.2.4/11.2.5 power-up and reset, tables of the AC characteristics), not from any controller.
//
// One transaction at a time, on one clock (clk): a command/address phase of three clocks (CA0..CA2, 16 bits each, two bytes per clock on both
// edges of CK), then 2 * lc clocks of latency (fixed latency mode, CR0[3] = 1: the memory always asks for twice the initial latency), then the
// data words, one per clock, first byte (CK rising edge, DQ[7:0]) = bits 7:0 of the word, second byte (falling edge) = bits 15:8. A register
// write has no latency. Reads and writes of the memory space are linear bursts of 1 to 16 words that must not cross the row of 512 words.
//
// The engine drives the pins "in fabric form" (one value per clock for each edge): the board wrapper turns them into DDR outputs (ODDR) and
// samples the inputs (IDDR). Timing contract with the wrapper (the data of cycle u are those assigned at the edge where the counter is u):
//    - DQ / RWDS / CS# values appear on the pads one clock after the register; the clock CK is a clock with a quarter of a period of delay
//      (the wrapper delays ck_en by a clock and an ODDR on the 90 degree clock turns it into CK), so the rising edge of CK number j sits in the
//      middle of the first byte of the cycle j (DQ_a), its falling edge in the middle of the second byte (DQ_b);
//    - the read data are captured by the wrapper and arrive on cap_a (first byte) / cap_b (second byte), both of the same word in the same clock;
//      RD_OFF is the number of clocks between the cycle of the first data beat (CK edge j = 3 + 2 * lc + k, counter value) and the one in which
//      cap_a / cap_b hold the word k. It depends on the delays of the board and is tuned with the probe (nano9k_psram_probe).
//
// Ports of the data: the engine reads the words to write by wr_i (index of the word, combinational answer wr_d / wr_m: wr_m[0] masks the first
// byte (RWDS high = not written), wr_m[1] the second) and delivers the words read with rd_v / rd_i / rd_d.
//
// Commands:  rd = 1 read, 0 write;  regsp = 1 register space (waddr 0 = ID0, 1 = ID1, 'h800 = CR0, 'h801 = CR1; one word only; a register
// write takes wr_d(0), no masks), 0 memory space; waddr = word address (21 bits); nwm1 = number of words - 1 (0..15); lc = 3..6: the initial
// latency of the CR0 of the memory (reset default 6).
//
module psram_hb #(
   parameter RWR    = 3,                  // clocks of CS# high between two transactions (tCSHI 6 ns, tRWR 36 ns)
   parameter RD_OFF = 7                   // see above (measured on the board with psram_io_gw, PAIR = 1: 7 for the memory space, one less for the registers)
)(
   input             clk,
   input             rst,                 // active high
   // command
   input             go,                  // start a transaction (when busy is low)
   input             rd,
   input             regsp,
   input      [20:0] waddr,
   input      [3:0]  nwm1,
   input      [2:0]  lc,
   output            busy,
   output reg        done,                // one clock, when the transaction has ended and CS# goes high
   // data to write
   output     [3:0]  wr_i,
   input      [15:0] wr_d,
   input      [1:0]  wr_m,
   // data read
   output reg        rd_v,
   output reg [3:0]  rd_i,
   output reg [15:0] rd_d,
   // pins in fabric form
   output reg        cs_n,
   output reg        ck_en,
   output reg [7:0]  dq_a,
   output reg [7:0]  dq_b,
   output reg        dq_oe,
   output reg        rwds_a,
   output reg        rwds_b,
   output reg        rwds_oe,
   input      [7:0]  cap_a,
   input      [7:0]  cap_b
);

reg        run;
reg [6:0]  u;
reg [3:0]  cool;
reg        q_rd, q_reg;
reg [47:0] q_ca;
reg [3:0]  q_nw;
reg [6:0]  q_ds;                          // cycle of the first data beat (CK edge of the first word)
reg [6:0]  q_end;                         // cycle in which CS# goes high

assign busy = run | (cool != 4'd0);
assign wr_i = u - q_ds[3:0];

wire [6:0] rd_first = q_ds + RD_OFF - (q_reg ? 7'd1 : 7'd0);   // a register read answers a clock earlier than an array read (measured)
wire [6:0] wr_last  = q_ds + q_nw;

always @(posedge clk)
begin
   done <= 1'b0;
   rd_v <= 1'b0;
   if (rst)
   begin
      run <= 1'b0; cool <= 4'd0; u <= 7'd0; cs_n <= 1'b1; ck_en <= 1'b0; dq_oe <= 1'b0; rwds_oe <= 1'b0;
      dq_a <= 8'd0; dq_b <= 8'd0; rwds_a <= 1'b0; rwds_b <= 1'b0; rd_i <= 4'd0; rd_d <= 16'd0;
      q_rd <= 1'b0; q_reg <= 1'b0; q_ca <= 48'd0; q_nw <= 4'd0; q_ds <= 7'd0; q_end <= 7'd0;
   end
   else if (!run)
   begin
      if (cool != 4'd0)
         cool <= cool - 1'b1;
      else if (go)
      begin
         q_rd <= rd; q_reg <= regsp; q_nw <= regsp ? 4'd0 : nwm1;
         // CA: [47] read, [46] register space, [45] linear burst, [33:16] word address bits 20:3, [2:0] word address bits 2:0
         q_ca <= {rd, regsp, 1'b1, 11'd0, waddr[20:3], 13'd0, waddr[2:0]};
         q_ds  <= (!rd && regsp) ? 7'd3 : 7'd3 + {lc, 1'b0};
         q_end <= (!rd && regsp) ? 7'd5 :
                  rd ? 7'd3 + {lc, 1'b0} + (regsp ? 4'd0 : nwm1) + RD_OFF + 3 :
                       7'd3 + {lc, 1'b0} + nwm1 + 2;
         run <= 1'b1; u <= 7'd0;
      end
   end
   else
   begin
      u <= u + 1'b1;
      case (u)
         7'd0: begin cs_n <= 1'b0; ck_en <= 1'b1; dq_oe <= 1'b1; {dq_a, dq_b} <= q_ca[47:32]; end
         7'd1: {dq_a, dq_b} <= q_ca[31:16];
         7'd2: {dq_a, dq_b} <= q_ca[15:0];
         default: ;
      endcase
      if (u == 7'd3)
      begin
         if (q_rd) dq_oe <= 1'b0;                          // the memory drives DQ from now on
         else { dq_a, dq_b } <= (q_reg ? {wr_d[15:8], wr_d[7:0]} : 16'd0);
      end
      if (u >= 7'd3 && !q_rd && !q_reg)
      begin
         if (u >= q_ds && u <= wr_last)
         begin
            dq_a <= wr_d[7:0]; dq_b <= wr_d[15:8]; rwds_a <= wr_m[0]; rwds_b <= wr_m[1]; rwds_oe <= 1'b1;
         end
      end
      // the last clock edge
      if (!q_rd && q_reg) begin if (u == 7'd4) ck_en <= 1'b0; end
      else if (!q_rd)     begin if (u == wr_last + 7'd1) ck_en <= 1'b0; end
      else                begin if (u == wr_last + 7'd1) ck_en <= 1'b0; end
      // the words read
      if (q_rd && u >= rd_first && u <= rd_first + q_nw)
      begin
         rd_v <= 1'b1; rd_i <= u - rd_first[3:0]; rd_d <= {cap_b, cap_a};
      end
      if (u == q_end)
      begin
         cs_n <= 1'b1; dq_oe <= 1'b0; rwds_oe <= 1'b0; ck_en <= 1'b0;
         run <= 1'b0; cool <= RWR; done <= 1'b1;
      end
   end
end

endmodule
