// SPDX-License-Identifier: MIT
//
// wb_sdio_cdc - the crossing between the system clock (clk_a) and the clock of the SD controller (clk_b) for wb_sdio ASYNC = 1
//
// The system side is a pipelined Wishbone slave that takes ONE access at a time (a_stall is high from the cycle in which an access is taken until its
// acknowledge); that is the right behaviour for the pipelined masters of wb_sdio (the bridge, the copy engine, wb_sdsrv): they only see a stall.
// The access crosses as a request toggle with the address, data and select held stable in clk_a registers (the toggle is synchronised by two flip-flops
// in clk_b, the data are read after it); the answer is the same the other way (the read data are held in clk_b registers, the acknowledge toggle is
// synchronised in clk_a). The clk_b side makes its own cyc / stb for the controller: cyc is high from the accepted request to the ack.
//
// Also crossed: the pulse of the controller (o_int) as a toggle, and its error level (o_err); the pulse gets one more stage than the level, so a
// CSR read that follows the pulse sees ERR (the ISR reads the CSR once and tests ERR). The reset of clk_b is rst_a, asserted at once and released
// synchronously (rst_a has to last at least 4 clocks of the slower clock, wb_rst of the SoC lasts milliseconds).
//
// A path that crosses is a path that is not timed: the registers marked ASYNC_REG are the synchronisers and the data registers are held; the
// constraint file of the board (set_clock_groups -asynchronous, or set_max_delay -datapath_only on the paths between the two clocks) is part of the design.
//
module wb_sdio_cdc (
   input             clk_a,
   input             rst_a,
   input             a_cyc,
   input             a_stb,
   input             a_we,
   input      [3:0]  a_adr,
   input      [31:0] a_dat,
   input      [3:0]  a_sel,
   output            a_stall,
   output reg        a_ack,
   output     [31:0] a_rdat,
   output            a_int,          // one clk_a pulse for each pulse of b_int
   output            a_err,

   input             clk_b,
   output            b_rst,
   output reg        b_cyc,
   output reg        b_stb,
   output            b_we,
   output     [3:0]  b_adr,
   output     [31:0] b_dat,
   output     [3:0]  b_sel,
   input             b_stall,
   input             b_ack,
   input      [31:0] b_rdat,
   input             b_int,
   input             b_err
);
// ---- clk_a: the request
reg         busy, req_tog, a_we_q;
reg  [3:0]  a_adr_q, a_sel_q;
reg  [31:0] a_dat_q;
(* ASYNC_REG = "TRUE" *) reg ak1, ak2;      // the acknowledge toggle of clk_b
reg         ack_seen;
reg  [31:0] rdat_b;                         // clk_b: read data, held until the next access
reg         ack_tog;                        // clk_b

assign a_stall = busy;
assign a_rdat  = rdat_b;

always @(posedge clk_a)
begin
   a_ack <= 1'b0;
   ak1   <= ack_tog;
   ak2   <= ak1;
   if (rst_a)
   begin
      busy     <= 1'b0;
      req_tog  <= 1'b0;
      ack_seen <= 1'b0;
   end
   else
   begin
      if (!busy && a_cyc && a_stb)
      begin
         a_we_q  <= a_we;
         a_adr_q <= a_adr;
         a_dat_q <= a_dat;
         a_sel_q <= a_sel;
         req_tog <= ~req_tog;
         busy    <= 1'b1;
      end
      if (busy && ak2 != ack_seen)
      begin
         ack_seen <= ak2;
         busy     <= 1'b0;
         a_ack    <= 1'b1;
      end
   end
end

// ---- clk_b: reset, the request, the answer
(* ASYNC_REG = "TRUE" *) reg [2:0] rs;
always @(posedge clk_b or posedge rst_a)
   if (rst_a) rs <= 3'b111;
   else       rs <= {rs[1:0], 1'b0};
assign b_rst = rs[2];

(* ASYNC_REG = "TRUE" *) reg rq1, rq2;
reg rq_seen;
assign b_we  = a_we_q;
assign b_adr = a_adr_q;
assign b_dat = a_dat_q;
assign b_sel = a_sel_q;

always @(posedge clk_b)
begin
   rq1 <= req_tog;
   rq2 <= rq1;
   if (b_rst)
   begin
      b_cyc   <= 1'b0;
      b_stb   <= 1'b0;
      rq_seen <= 1'b0;
      ack_tog <= 1'b0;
      rdat_b  <= 32'h0;
   end
   else
   begin
      if (b_stb && !b_stall) b_stb <= 1'b0;
      if (!b_cyc)
      begin
         if (rq2 != rq_seen) begin rq_seen <= rq2; b_cyc <= 1'b1; b_stb <= 1'b1; end
      end
      else if (b_ack)
      begin
         rdat_b  <= b_rdat;
         ack_tog <= ~ack_tog;
         b_cyc   <= 1'b0;
         b_stb   <= 1'b0;
      end
   end
end

// ---- the pulse and the error level of the controller
reg int_tog;
always @(posedge clk_b)
   if (b_rst) int_tog <= 1'b0;
   else if (b_int) int_tog <= ~int_tog;

(* ASYNC_REG = "TRUE" *) reg t1, t2, e1, e2;
reg t3, t4;
always @(posedge clk_a)
begin
   t1 <= int_tog; t2 <= t1; t3 <= t2; t4 <= t3;
   e1 <= b_err;   e2 <= e1;
end
assign a_int = t3 ^ t4;
assign a_err = e2;
endmodule
