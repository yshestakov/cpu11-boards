// SPDX-License-Identifier: MIT
`timescale 1ns/1ps
//
// Behavioural model of one x8 HyperRAM die of 32 Mbit (Winbond W955D8MBYA), written from the datasheet (rev A01-001) for the testbench of psram_hb /
// wb_psram; it is not the code of the engine, so the testbench checks the engine against the datasheet, not against itself.
//
//   - Transaction: CS# low with CK low, three clocks of command / address (CA[47:0], first byte on the rising edge: table 1 of the datasheet);
//     CA[47] read, CA[46] register space, CA[45] burst type (linear is assumed), CA[33:16] and CA[2:0] the word address.
//   - Latency (7.2, 7.3, 9.4.2, 9.4.3): the memory drives RWDS during the CA (high = two latency counts; always high in the fixed latency mode,
//     CR0[3] = 1, the default) and the data start after 3 + latency clocks, counted in rising CK edges from the first one (CA0). The latency is
//     CR0[7:4]: 0001 six (default), 0000 five, 1111 four, 1110 three clocks. A register write has no latency.
//   - Read: the memory outputs a byte on every edge of CK (tCKD after it), RWDS is high during the first byte of a word and low during the second
//     (edge aligned with the data); the address is the word address, first byte = byte 2w, second byte = byte 2w+1 of the array.
//     A register read returns the same register word for every word of the burst, high byte first.
//   - Write (memory space): the master drives DQ centred on the CK edges and RWDS as a mask (high = byte not written); register write: the word
//     follows the CA immediately, RWDS not driven.
//   - Checks that count into nerr and print a message: CS# low longer than tCSM (4 us), CS# high shorter than tCSHI (6 ns) or tRWR (36 ns) before the
//     next transaction, a transaction before tVCS (150 us) after the reset, CK not low at the fall of CS#, a transaction cut inside the CA.
//   - The reads of the registers answer one clock earlier than the reads of the array in the model (as seen on the board).
//   - ID0 = 'h005F (Winbond, 32 Mbit), ID1 = 'h000F (HyperRAM); CR0 reset value 'h8F1F.
//
module hyperram_x8 #(
   parameter AW    = 22,                          // bytes: 4 MB
   parameter TCKD  = 3.0,                         // ns, CK to DQ / RWDS valid (datasheet 1 .. 5.5)
   parameter TVCS  = 150000.0,                    // ns
   parameter TCSM  = 4000.0,
   parameter TRWR  = 36.0,
   parameter TCSHI = 6.0
)(
   input             ck,
   input             ck_n,
   input             cs_n,
   input             reset_n,
   inout             rwds,
   inout      [7:0]  dq
);

reg [7:0] mem [0:(1<<AW)-1];
reg [15:0] cr0;
integer   nerr;
initial   nerr = 0;

reg [7:0] dq_o;   reg dq_oe;
reg       rw_o;   reg rw_oe;
assign dq   = dq_oe ? dq_o : 8'bz;
assign rwds = rw_oe ? rw_o : 1'bz;
initial begin dq_oe = 0; rw_oe = 0; dq_o = 0; rw_o = 0; cr0 = 16'h8F1F; end

reg        active;
integer    ne;                                    // CK edges since the fall of CS#
reg [47:0] ca;
reg        c_rd, c_as;
reg [20:0] c_wa;
integer    ne_d;                                  // edge number of the first data byte
integer    lat;
real       t_cs_fall, t_cs_rise, t_rst_rise;
reg        seen_cs;
initial begin active = 0; ne = 0; seen_cs = 0; t_cs_rise = -1e9; t_rst_rise = -1e9; t_cs_fall = 0; end

function integer lat_clocks(input [15:0] c);
   integer l;
begin
   case (c[7:4])
      4'b0000: l = 5;
      4'b0001: l = 6;
      4'b1110: l = 3;
      4'b1111: l = 4;
      default: l = 6;
   endcase
   lat_clocks = c[3] ? 2 * l : l;
end
endfunction

function [15:0] regword(input [20:0] a);
begin
   case (a)
      21'h000000: regword = 16'h005F;
      21'h000001: regword = 16'h000F;
      21'h000800: regword = cr0;
      default:    regword = 16'hFFFF;
   endcase
end
endfunction

always @(negedge reset_n)
begin
   cr0 = 16'h8F1F;
end
always @(posedge reset_n) t_rst_rise = $realtime;

always @(negedge cs_n)
begin
   if (reset_n)
   begin
      if (ck !== 1'b0) begin nerr = nerr + 1; $display("%0t hyperram: ERROR CK is not low at the fall of CS#", $time); end
      if ($realtime - t_cs_rise < TRWR) begin nerr = nerr + 1; $display("%0t hyperram: ERROR CS# high for only %0f ns (tRWR %0f)", $time, $realtime - t_cs_rise, TRWR); end
      if ($realtime - t_rst_rise < TVCS) begin nerr = nerr + 1; $display("%0t hyperram: ERROR access %0f ns after RESET# (tVCS %0f)", $time, $realtime - t_rst_rise, TVCS); end
      active = 1; ne = 0; t_cs_fall = $realtime;
      rw_o <= #1 cr0[3]; rw_oe <= #1 1'b1;          // the refresh indication of the CA period: always two counts in the fixed latency mode
   end
end

always @(posedge cs_n)
begin
   if (active)
   begin
      if ($realtime - t_cs_fall > TCSM) begin nerr = nerr + 1; $display("%0t hyperram: ERROR CS# low for %0f ns (tCSM %0f)", $time, $realtime - t_cs_fall, TCSM); end
      if (ne < 6) begin nerr = nerr + 1; $display("%0t hyperram: ERROR transaction cut inside the CA (%0d edges)", $time, ne); end
      if (ck !== 1'b0) begin nerr = nerr + 1; $display("%0t hyperram: ERROR CK is not low at the rise of CS#", $time); end
   end
   active = 0;
   t_cs_rise = $realtime;
   dq_oe <= #6 1'b0; rw_oe <= #6 1'b0;
   if ($realtime - t_cs_fall < TCSHI && 0) ;
end

integer bi, wi;
reg [20:0] wa_cur;
reg [7:0]  b;
always @(ck)
begin
   if (active && !cs_n && reset_n)
   begin
      if (ne < 6)
      begin
         case (ne)
            0: ca[47:40] = dq;
            1: ca[39:32] = dq;
            2: ca[31:24] = dq;
            3: ca[23:16] = dq;
            4: ca[15:8]  = dq;
            5: ca[7:0]   = dq;
         endcase
         if (ne == 5)
         begin
            c_rd = ca[47]; c_as = ca[46];
            c_wa = {ca[33:16], ca[2:0]};
            lat = lat_clocks(cr0);
            if (!c_rd && c_as) ne_d = 6;                       // register write: no latency
            else if (c_rd && c_as) ne_d = 2 * (3 + lat) - 2;    // register read (one clock earlier than the array, as measured)
            else ne_d = 2 * (3 + lat);
            if (!c_rd) begin rw_oe <= #TCKD 1'b0; end          // the master drives RWDS (mask) for the write data; none for a register write
            else begin rw_o <= #TCKD 1'b0; end
         end
      end
      else if (ne >= ne_d)
      begin
         bi = ne - ne_d;                                         // byte number: even on the rising edge
         wi = bi / 2;
         if (c_as)
         begin
            if (c_rd)
            begin
               b = (bi % 2 == 0) ? regword(c_wa) >> 8 : regword(c_wa);
               dq_o <= #TCKD b; dq_oe <= #TCKD 1'b1; rw_o <= #TCKD (bi % 2 == 0); rw_oe <= #TCKD 1'b1;
            end
            else if (ne == 6 && c_wa == 21'h000800) cr0[15:8] = dq;
            else if (ne == 7 && c_wa == 21'h000800) cr0[7:0]  = dq;
         end
         else
         begin
            wa_cur = c_wa + wi;
            if (c_rd)
            begin
               b = mem[{wa_cur, bi[0]}];
               dq_o <= #TCKD b; dq_oe <= #TCKD 1'b1; rw_o <= #TCKD (bi % 2 == 0); rw_oe <= #TCKD 1'b1;
            end
            else if (rwds === 1'b0) mem[{wa_cur, bi[0]}] = dq;
         end
      end
      ne = ne + 1;
   end
end

endmodule
