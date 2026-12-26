// SPDX-License-Identifier: MIT
//
// wb_pc11r - PC11 high-speed paper tape reader, byte stream side
//
// Registers (wb_adr_i[1]):  0 PRS (177550)   1 PRB (177552)
//   PRS: [11] busy   [7] done   [6] interrupt enable (stored, no interrupt is raised yet)
//        [0] reader enable, write only: writing 1 starts a read (ignored while busy), clears done
//        [15] error is always 0 (the reader is always ready)
//   PRB: [7:0] the byte read, reading it clears done
//
// Pull protocol on the stream side (lossless, no flow control needed on the link):
//   the host never sends a byte nobody asked for. When software starts a read and no byte is
//   waiting, the device sends ONE request token (req_*, the byte REQ_BYTE) and the host answers
//   with one byte (rx_*). A byte that is already waiting is used without a token. If the host has
//   no more tape it just does not answer and the reader stays busy, like a reader without tape.
//
// The PDP-11 bootstrap loader (tools/boot_loader.py) uses `INC @PRS`, `TSTB @PRS`, `MOVB PRB`.
//
// Read-ahead (FIFO_AW > 0): the one-token-per-byte round trip over a USB-UART takes about 1 ms, so a tape of 10 KB needs 9 s. With a FIFO
// of 2**FIFO_AW bytes the device asks for BATCH tokens at once whenever that many places are free (outstanding tokens + the bytes in the
// FIFO never exceed the FIFO, so no byte is ever lost, nothing needs flow control), the CPU takes its bytes from the FIFO. The host
// answers every token with one byte, in order. A reset (wb_rst_i) throws the FIFO away and forgets the tokens that are outstanding, then
// sends the token REWIND_BYTE before anything else: the host rewinds the tape to its start. The host answers the tokens that came before
// the REWIND first (in order), so the answers that are still on their way come before anything that belongs to the new tape: after the
// REWIND token the reader waits until QUIET_CLKS clocks have passed without a byte from the host (and drops what comes meanwhile),
// and only then asks for the tape. There is no counting of tokens and answers, so tokens that were never answered (no host connected) do
// not matter. The first REWIND token goes out after the configuration as well. A byte that arrives when no token is outstanding is dropped.
//
module wb_pc11r #(
   parameter REQ_BYTE    = 8'h01,      // request token
   parameter FIFO_AW     = 0,          // 0: one byte at a time; else a FIFO of 2**FIFO_AW bytes (read-ahead)
   parameter BATCH       = 16,         // FIFO_AW > 0: tokens requested at a time (at most half the FIFO; the channel FIFO of wb_uart_mux has 64 bytes)
   parameter REWIND_BYTE = 8'h02,      // FIFO_AW > 0: the token that rewinds the tape
   parameter QUIET_CLKS  = 1000        // FIFO_AW > 0: clocks without a byte from the host after the REWIND token before the tape is asked for (wb_soc: 50 ms)
)(
   input                wb_clk_i,   // system clock
   input                wb_rst_i,   // peripheral reset
                                    //
   input  [2:0]         wb_adr_i,   //
   input  [15:0]        wb_dat_i,   //
   output reg [15:0]    wb_dat_o,   //
   input                wb_cyc_i,   //
   input                wb_we_i,    //
   input                wb_stb_i,   //
   output reg           wb_ack_o,   //
                                    //
   output [7:0]         req_data_o, // request token to the host
   output               req_valid_o,//
   input                req_ready_i,//
                                    //
   input  [7:0]         rx_data_i,  // tape byte from the host
   input                rx_valid_i, //
   output               rx_ready_o  //
);
reg        busy, done, ie, need_req;
reg [7:0]  prb;

wire       is_prb = wb_adr_i[1];
wire       wstb   = wb_cyc_i & wb_stb_i &  wb_we_i &  wb_ack_o;
wire       rstb   = wb_cyc_i & wb_stb_i & ~wb_we_i & ~wb_ack_o;
wire       start  = wstb & ~is_prb & wb_dat_i[0] & ~busy;
wire       take   = busy & rx_valid_i;

wire [15:0] prs = {4'b0000, busy, 3'b000, done, ie, 6'b000000};

always @(posedge wb_clk_i)
   wb_ack_o <= wb_cyc_i & wb_stb_i & ~wb_ack_o;

always @(posedge wb_clk_i or posedge wb_rst_i)
begin
   if (wb_rst_i)
      wb_dat_o <= 16'h0000;
   else
      if (rstb)
         wb_dat_o <= is_prb ? {8'h00, prb} : prs;
end

generate
if (FIFO_AW != 0)
begin : g_fifo
   localparam DEPTH = 1 << FIFO_AW;
   reg [7:0]         mem [0:DEPTH-1];
   reg [FIFO_AW:0]   wp, rp;           // write and read pointer, one bit wider than the index
   reg [FIFO_AW:0]   out_cnt;          // tokens sent and not answered yet
   reg [FIFO_AW:0]   to_send;          // the tokens of the current batch that are not sent yet
   reg               rew_pend;         // the REWIND token is to be sent
   reg [31:0]        quiet;            // clocks of silence from the host still to wait after the REWIND token
   reg [FIFO_AW:0]   o, w, r, ts;

   initial
   begin
      wp = 0; rp = 0; out_cnt = 0; to_send = 0; rew_pend = 1'b1; quiet = 0;
      busy = 1'b0; done = 1'b0; ie = 1'b0; need_req = 1'b0; prb = 8'h00;
   end

   // Is there room for a batch? Decided from the registers, not from what changes in this clock (that chain was too long for 100 MHz).
   // It can only under-estimate: while no batch is being sent the outstanding tokens and the bytes in the FIFO do not grow, and the CPU takes bytes out.
   wire [FIFO_AW:0]   cnt_r  = wp - rp;
   wire [FIFO_AW+1:0] used_r = out_cnt + cnt_r;
   wire               room   = (used_r + BATCH) <= DEPTH;

   assign rx_ready_o  = 1'b1;                                     // never needed: outstanding tokens + the FIFO fit
   assign req_valid_o = ~wb_rst_i & (rew_pend | (to_send != 0));
   assign req_data_o  = rew_pend ? REWIND_BYTE : REQ_BYTE;

   always @(posedge wb_clk_i)
   begin
      o = out_cnt; w = wp; r = rp; ts = to_send;
      if (wb_rst_i)
      begin
         o = 0; w = 0; r = 0; ts = 0;                              // everything is forgotten, the host is told to rewind
         rew_pend <= 1'b1; quiet <= 0;
         busy <= 1'b0; done <= 1'b0; ie <= 1'b0; prb <= 8'h00;
      end
      else
      begin
         if (wstb & ~is_prb)
            ie <= wb_dat_i[6];
         if (rstb & is_prb)
            done <= 1'b0;
         if (req_valid_o & req_ready_i)                           // a token left
         begin
            if (rew_pend) begin rew_pend <= 1'b0; quiet <= QUIET_CLKS; end
            else begin ts = ts - 1'b1; o = o + 1'b1; end
         end
         else if (quiet != 0)
            quiet <= rx_valid_i ? QUIET_CLKS : quiet - 1'b1;      // a byte of an old answer restarts the silence
      end
      if (rx_valid_i && !wb_rst_i && quiet == 0 && !rew_pend)     // the host's answer (not while the old answers are being flushed)
      begin
         if (o != 0) begin mem[w[FIFO_AW-1:0]] <= rx_data_i; w = w + 1'b1; o = o - 1'b1; end
      end
      if (!wb_rst_i)
      begin
         if (start)                                               // the CPU starts a read
         begin
            done <= 1'b0;
            if (wp != r) begin prb <= mem[r[FIFO_AW-1:0]]; r = r + 1'b1; done <= 1'b1; end   // wp, not w: a byte that comes in this clock is not in mem yet
            else busy <= 1'b1;
         end
         else if (busy & (wp != r))                               // it waited, now there is a byte
         begin
            prb <= mem[r[FIFO_AW-1:0]]; r = r + 1'b1; busy <= 1'b0; done <= 1'b1;
         end
         if (to_send == 0 && !rew_pend && quiet == 0 && room)     // registered values only; no token leaves while to_send is 0
            ts = BATCH;
      end
      out_cnt <= o; wp <= w; rp <= r; to_send <= ts;
   end
end
else
begin : g_legacy
   assign rx_ready_o  = busy;
   assign req_valid_o = busy & need_req & ~rx_valid_i;
   assign req_data_o  = REQ_BYTE;

   always @(posedge wb_clk_i or posedge wb_rst_i)
   begin
      if (wb_rst_i)
      begin
         busy     <= 1'b0;
         done     <= 1'b0;
         ie       <= 1'b0;
         need_req <= 1'b0;
         prb      <= 8'h00;
      end
      else
      begin
         if (wstb & ~is_prb)
            ie <= wb_dat_i[6];

         if (start)
         begin
            busy     <= 1'b1;
            done     <= 1'b0;
            need_req <= 1'b1;
         end
         else
            if (take)
            begin
               prb      <= rx_data_i;
               busy     <= 1'b0;
               done     <= 1'b1;
               need_req <= 1'b0;
            end
            else
            begin
               if (req_valid_o & req_ready_i)
                  need_req <= 1'b0;
               if (rstb & is_prb)
                  done <= 1'b0;
            end
      end
   end
end
endgenerate

endmodule
