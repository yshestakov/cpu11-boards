// SPDX-License-Identifier: MIT
//
// wb_sdio - the SD card (1-bit or 4-bit SD mode) on the 16-bit Wishbone bus of wb_soc: the ZipCPU SDIO host controller (yshestakov:ip:sdio, sdio_top)
//           behind a bridge from 16-bit words to its 32-bit registers
//
// The controller has 16 registers of 32 bits (CMD, ARG, FIFOA, FIFOB, PHY, ...: see sdspi/doc/src/sdio.tex and sw/emmcdrv.c). Each of them
// takes two words of the PDP-11, 4 bytes in all: the address bits [5:2] select the register, bit 1 the half, bit 0 is not used (a byte access
// goes to its half by the byte select)
//
//    base + 4*n + 0   low half  (bits 15:0)
//    base + 4*n + 2   high half (bits 31:16)
//
// WRITE: the low half is only latched (with its byte select). The write of the HIGH half does the 32-bit write with the latched low half,
//        so software writes the low half first, then the high half, always both (a register that has no use for the upper 16 bits still takes
//        the second write). The latch is invalid after that write (its byte enables are cleared), so a lone write of a high half changes
//        only the upper 16 bits.
// READ:  the read of the LOW half does the 32-bit read and returns bits 15:0; the read of the HIGH half returns bits 31:16 of that read
//        and has no side effect on the controller. The FIFO registers advance on every 32-bit read: read the low half, then the high half,
//        once per word, in this order.
//
// The access is acknowledged after the 32-bit access has finished (a few clocks). o_int of the controller goes out as irq_o (CSR = 0: the pulse
// as it is; CSR = 1: through the interrupt enable of the CSR below).
//
// BSWAP = 1: the registers 10 and 11 are the FIFOA and FIFOB of the controller with the four bytes of the 32-bit word in reverse order (the controller has nothing at
//    10 .. 15; with BSWAP = 0 they read 0 as before). The card sends the first byte of a block first and the controller keeps it in bits 31:24; a PDP-11 wants it in bits 7:0 of the
//    first word, so a program that reads FIFOA has to swap the bytes of both halves (SWAB) and store the high half first. Through FIFOAS (register 10, base + 050) the low half read is
//    the first word of the block, the high half the second word, bytes in memory order: MOV @#FIFOAS, (R3)+ / MOV @#FIFOAS+2, (R3)+ (a read of the low half does the 32-bit read, as
//    before). A write is reversed the same way (data and byte selects), so the words of the CPU go to the card in memory order. FIFOBS is register 11 (base + 054). The other registers
//    are not touched; there is no state: the byte order is chosen by the address of every access.
//
// CSR = 1: register 15 (base + 074, the low word) is not the controller's (it has nothing at 10 .. 15) but a control and status word of the bridge,
// served inside the bridge in one cycle: it never reaches the controller and does not touch the latches of the 32-bit sequence above (so an interrupt
// handler may read it between the low and the high half of a FIFO read of the main program). The high word (base + 076) reads 0, a write is ignored.
//
//    bit 7  INT  an interrupt of the controller (o_int: command done, block done, error, card not busy) happened since it was cleared; set also with
//                IE = 0 (a polling program may use it). Read: the state. Write 1 clears it (a pulse of the controller in the same clock wins).
//    bit 6  IE   interrupt enable, read / write, 0 after the reset and after the INIT (RESET instruction) of the CPU
//    bit 5  ERR  read only: the level of bit 15 of the controller's CMD word (a command or transfer error is latched; the controller refuses new commands until
//                it is cleared by a write of 1 to bit 15 of the CMD word, which every command word may carry; bit 15 also shows the eMMC boot error, which does not
//                block commands and does not occur here) A write to this bit is ignored. One 16-bit read
//                of the CSR then tells "done" from "error" without the 32-bit read of CMD. INT is also set by the pulse that an error gives
//    others read 0, are not stored; a write needs the byte select of the low byte
//
// irq_o is one clock pulse on the rising edge of (INT and IE): the pulse that sets INT while IE = 1, or the write that sets IE while INT = 1
// (wb_soc latches it until the CPU takes the vector). Write the CSR with MOV / MOVB, not BIS / BIC: the 1 that a read-modify-write writes back
// into bit 7 would clear an INT that came between the read and the write.
// SECOND MASTER (m_*, wb_sdsrv): a 32-bit pipelined Wishbone port straight onto the 16 registers of the controller, for a host that
// drives the card without a CPU (docs/sdsrv.md). It is served only while the bridge is idle (between two accesses of the CPU) and keeps the
// controller as long as m_cyc_i is high; the bridge starts no access of the CPU while m_cyc_i is high (the CPU is stalled, not lost).
// A user that has no such master ties m_cyc_i, m_stb_i, m_we_i low and the other inputs to 0.
// The SD clock is at most wb_clk_i / 4 (no DDR, no SERDES): the clock divider of the PHY register is relative to a 100 MHz clock, see wb_clk_i
// in the header of sdio_top.v; at 50 MHz the divider values are half as fast.
//
// SD CLOCK (sdckgen.v, OPT_DDR = OPT_SERDES = 0): divider 0 .. 2 give wb_clk_i / 2, divider n >= 3 gives wb_clk_i / (4 (n - 2)) (a strobe every n - 2 clocks, four
// strobes a period; wb_sdio_cap_tb counts the clocks between the edges of sd_clk_o). So 50 MHz at 100 MHz and the divider 2, which is over the 25 MHz of the default
// speed mode (reads work, writes of a card fail), and 25 MHz at the divider 3. With CLK_HZ set, a write to the low byte of the PHY register (register 4) below DIV_MIN is raised to DIV_MIN, for both masters and the copy engine.
//
// Without a vendor IO primitive: the pins are inout ports with the generic IOBUF of the core yshestakov:ip:sdio (rtl/iobuf_generic.v).
//
module wb_sdio #(
   parameter ADDR_W = 22,
   parameter LGFIFO = 10,                // log2 of the FIFO bytes of the controller (10: 1 KB, a block of 512 bytes fits twice)
   parameter NUMIO  = 1,                 // the data lines of the card: 1 (SD mode, 1 bit), 4 (the bus width 4 can be set: ACMD6 and the PHY register, bits 11:10 = 01)
   parameter BSWAP  = 0,                 // 1: the registers 10 / 11 are FIFOA / FIFOB with the byte order of the PDP-11 (see above), 0: none
   parameter CSR    = 0,                 // 1: the control and status word INT / IE at register 15 (see above), 0: none, irq_o is the pulse of the controller
   parameter CLK_HZ = 0,                 // wb_clk_i in Hz, only for SD_MAX_HZ (0: unknown, the divider is not limited)
   parameter SD_MAX_HZ = 25000000,       // with CLK_HZ: the highest SD clock; the divider written to the PHY register is raised to the smallest one that keeps the SD clock below it
                                         // (25 MHz is the limit of the default speed mode of an SD card, CMD6 high speed is not used here)
   parameter ASYNC  = 0,                 // 1: the controller (sdio_top, the SD pins) runs in sdclk_i, an unrelated clock; wb_sdio_cdc crosses the accesses (see there); CLK_HZ is then
                                         // the frequency of sdclk_i (the divider limit is about the SD clock). 0: sdclk_i is not used
   parameter SAMPLE_SHIFT = 0,           // not 0: the field 20:16 of every write of the PHY register (register 4) is forced to this value, the sample point of what the card sends back.
                                         // The software writes 0 there, which is too early for the CRC status of a write at 25 MHz on the DE0 (34 of 64 blocks, those whose CRC ends with 0,
                                         // fail with shift 0, 1, 2 and pass with 3 = 24, the default of the controller); without SERDES only bits 4:3 count (clocks of the controller clock)
   parameter COPY   = 0                  // 1: FIT PROBE of the copy engine of docs/dma-plan.md, option B (registers 12 / 13, master port cp_*); needs BSWAP = 1 and CSR = 1; NOT a verified design
)(
   input                wb_clk_i,
   input                wb_rst_i,
   input                sdclk_i,         // ASYNC = 1: the clock of the controller; ASYNC = 0: not used (tie it to wb_clk_i)
   input  [ADDR_W-1:0]  wb_adr_i,        // byte address, bits [5:2] register, bit 1 half
   input  [15:0]        wb_dat_i,
   output reg [15:0]    wb_dat_o,
   input                wb_cyc_i,
   input                wb_stb_i,
   input                wb_we_i,
   input  [1:0]         wb_sel_i,
   output reg           wb_ack_o,

   output               sd_clk_o,        // the pins of the card
   inout                sd_cmd_io,
   inout  [NUMIO-1:0]   sd_dat_io,       // DAT0 (and DAT1 .. DAT3 with NUMIO = 4)
   output               irq_o,
   output               lvl_o,           // the level (INT | CPINT) & IE of the CSR (debug: the request that irq_o makes a pulse of); 0 with CSR = 0
   input                init_i,          // CSR = 1: clears IE and INT (INIT of the CPU); not used with CSR = 0 (tie it low)

   output [ADDR_W-1:0]  cp_adr_o,        // COPY = 1: the master port of the copy engine (writes only); unused (0) with COPY = 0
   output [15:0]        cp_dat_o,
   output               cp_cyc_o,
   output               cp_stb_o,
   output               cp_we_o,
   output [1:0]         cp_sel_o,
   input                cp_ack_i,
   input                cp_gnt_i,        // the arbiter has given the bus to the copy engine (the timeout counts only then)

   input                m_cyc_i,         // second master: the registers of the controller (32 bit), pipelined; see above
   input                m_stb_i,
   input                m_we_i,
   input  [3:0]         m_adr_i,         // register number 0 .. 15
   input  [31:0]        m_dat_i,
   input  [3:0]         m_sel_i,
   output               m_stall_o,       // 1: not yet the master of the controller (or the controller stalls)
   output               m_ack_o,
   output [31:0]        m_dat_o
);
// DIV_MIN: 0 - no limit (CLK_HZ unknown, or wb_clk_i / 2 is not above SD_MAX_HZ); else the smallest divider n >= 3 with wb_clk_i / (4 (n - 2)) <= SD_MAX_HZ
localparam integer DIV_Q   = (CLK_HZ + 4 * SD_MAX_HZ - 1) / (4 * SD_MAX_HZ);       // ceil(CLK_HZ / (4 SD_MAX_HZ)) = n - 2
localparam [7:0]   DIV_MIN = (CLK_HZ == 0 || SD_MAX_HZ == 0 || CLK_HZ / 2 <= SD_MAX_HZ) ? 8'd0 : (DIV_Q < 1) ? 8'd3 : (DIV_Q > 253) ? 8'd255 : (DIV_Q + 2);
localparam [2:0] S_IDLE = 3'd0, S_ISSUE = 3'd1, S_WAIT = 3'd2, S_DONE = 3'd3;

reg  [2:0]  state;
reg  [15:0] lo_dat;                       // the latched low half of a write
reg  [1:0]  lo_sel;
reg  [31:0] rd32;                         // the last 32-bit read
reg  [3:0]  reg_n;
reg         is_wr;
reg  [15:0] hi_dat;
reg  [1:0]  hi_sel;
reg         swp;                          // the access in progress is to FIFOAS / FIFOBS: the bytes of the 32-bit word are reversed

wire        hi    = wb_adr_i[1];
wire        e_own;                                    // the copy engine owns the port of the controller
reg         own;                                      // the second master has the controller
wire        req   = wb_cyc_i & wb_stb_i & ~wb_ack_o & (state == S_IDLE) & ~e_own & ~m_cyc_i & ~own;
wire        local_acc = hi ? ~wb_we_i : wb_we_i;      // read of the high half, write of the low half: no controller access
wire        csr_sel   = (CSR != 0) && (wb_adr_i[5:2] == 4'd15);
wire        cp_ev;                                    // the copy engine (COPY = 1), see below: a copy ended or failed (one clock)
wire [15:0] cp_rd;
wire        cp_busy;
wire        cp_sel    = (COPY != 0) && (wb_adr_i[5:3] == 3'b110 || wb_adr_i[5:2] == 4'd14);   // registers 12, 13 and 14
wire        swp_sel   = (BSWAP != 0) && (wb_adr_i[5:3] == 3'b101);   // registers 10 and 11 (FIFOAS, FIFOBS)
wire        o_int;                                    // the pulse of the controller (in wb_clk_i)
wire        o_err;                                    // ERR of the controller (bit 15 of its CMD word), a level
wire        t_int, t_err;                             // the same in the clock of the controller
reg         csr_ie, csr_int, csr_q, csr_cp, csr_wq;        // csr_cp: CPINT (COPY = 1)
wire        csr_wr    = req & csr_sel & wb_we_i & ~hi & wb_sel_i[0];

wire        sd_stall, sd_ack;
wire [31:0] sd_rdata;
wire        e_stb;
wire        sd_stb_b = (state == S_ISSUE) | e_stb;
wire        sd_we  = is_wr & ~e_own;
wire  [3:0] sd_reg;

always @(posedge wb_clk_i)
begin
   wb_ack_o <= 1'b0;
   if (wb_rst_i)
   begin
      state  <= S_IDLE;
      swp    <= 1'b0;
      lo_sel <= 2'b00;
      lo_dat <= 16'h0000;
      rd32   <= 32'h0;
   end
   else
   case (state)
   S_IDLE:
      if (req)
      begin
         if (cp_sel)                             // the registers of the copy engine: answered here
         begin
            wb_dat_o <= cp_rd;
            wb_ack_o <= 1'b1;
         end
         else if (csr_sel)                       // the CSR: answered here, nothing of the 32-bit sequence is touched
         begin
            if (!wb_we_i) wb_dat_o <= hi ? 16'h0000 : {8'h00, csr_int, csr_ie, o_err, csr_cp, 4'h0};
            wb_ack_o <= 1'b1;
         end
         else if (local_acc)
         begin
            if (wb_we_i) begin lo_dat <= wb_dat_i; lo_sel <= wb_sel_i; end
            else         wb_dat_o <= rd32[31:16];
            wb_ack_o <= 1'b1;
         end
         else
         begin
            reg_n  <= swp_sel ? {2'b00, wb_adr_i[3:2]} : wb_adr_i[5:2];   // 10 -> 2, 11 -> 3
            swp    <= swp_sel;
            is_wr  <= wb_we_i;
            hi_dat <= wb_dat_i;
            hi_sel <= wb_sel_i;
            state  <= S_ISSUE;
         end
      end
   S_ISSUE:                                  // sd_stb is high; the controller accepts when it does not stall
      if (!sd_stall) state <= S_WAIT;
   S_WAIT:
      if (sd_ack)
      begin
         if (!is_wr)
         begin
            rd32     <= swp ? {sd_rdata[7:0], sd_rdata[15:8], sd_rdata[23:16], sd_rdata[31:24]} : sd_rdata;
            wb_dat_o <= swp ? {sd_rdata[23:16], sd_rdata[31:24]} : sd_rdata[15:0];
         end
         else lo_sel <= 2'b00;
         wb_ack_o <= 1'b1;
         state    <= S_IDLE;
      end
   default: state <= S_IDLE;
   endcase
end

always @(posedge wb_clk_i)
begin
   if (wb_rst_i || init_i)
   begin
      csr_ie  <= 1'b0;
      csr_int <= 1'b0;
      csr_cp  <= 1'b0;
   end
   else
   begin
      if (csr_wr)
      begin
         csr_ie <= wb_dat_i[6];
         if (wb_dat_i[7]) csr_int <= 1'b0;
         if (wb_dat_i[4]) csr_cp  <= 1'b0;
      end
      if (o_int) csr_int <= 1'b1;
      if (cp_ev) csr_cp  <= 1'b1;
   end
   csr_q <= (csr_int | csr_cp) & csr_ie;
   csr_wq <= csr_wr;
end
assign lvl_o = (CSR != 0) ? ((csr_int | csr_cp) & csr_ie) : 1'b0;
// a write of the CSR that leaves the level high pulses again: an event that came between the read of the ISR and its clearing write (the bit of the
// other kind, or the same kind in the clock of the write) would otherwise never make an edge, and the handler waits for it for ever
assign irq_o = (CSR != 0) ? ((csr_int | csr_cp) & csr_ie & (~csr_q | csr_wq)) : o_int;

// the second master takes the controller when the bridge is idle and gives it back when its cyc falls
always @(posedge wb_clk_i)
   if (wb_rst_i) own <= 1'b0;
   else if (!own) own <= m_cyc_i & (state == S_IDLE) & ~e_own & ~wb_ack_o;
   else if (!m_cyc_i) own <= 1'b0;
assign m_stall_o = ~own | sd_stall;
assign m_ack_o   = own & sd_ack;
assign m_dat_o   = sd_rdata;

// the controller keeps its pipeline only while cyc is high
wire        sd_cyc  = own ? m_cyc_i : ((state == S_ISSUE) | (state == S_WAIT) | e_own);
wire        sd_stb  = own ? (m_stb_i & m_cyc_i) : sd_stb_b;
wire [31:0] sd_wdata = swp ? {lo_dat[7:0], lo_dat[15:8], hi_dat[7:0], hi_dat[15:8]} : {hi_dat, lo_dat};
wire  [3:0] sd_wsel  = swp ? {lo_sel[0], lo_sel[1], hi_sel[0], hi_sel[1]} : {hi_sel, lo_sel};

// ---- the copy engine (COPY = 1, needs CSR = 1): FIFOA / FIFOB -> memory (docs/wb-sdcopy.md; the first version is read only)
//    register 12: base + 060 CPADRL (memory byte address 15:1), + 062 CPADRH (21:16);  register 13: + 064 CPCNT (double words, 0 = 256);
//    register 14: + 070 CPCTL (write: bit 0 GO, bit 1 FIFOB), + 072 CPSTA (read: 15 BUSY, 14 DONE, 13 ERR; write 1 to bit 14 / 13 clears)
//    The engine takes the port of the controller between two accesses of the bridge and writes the two 16-bit words of each 32-bit FIFO word (the byte order of
//    FIFOAS) through its own master port cp_*. The end of a copy (done or error) sets CPINT, bit 4 of the CSR. The controller has ONE read pointer for both FIFOs:
//    a CMD write or a read of FIFOA / FIFOB by the CPU while BUSY is a program error (ERR).
generate
if (COPY != 0)
begin : g_cp
   localparam [2:0] E_IDLE = 3'd0, E_REQ = 3'd1, E_RD = 3'd2, E_WT = 3'd3, E_M0 = 3'd4, E_M1 = 3'd5;
   reg  [2:0]  est;
   reg  [ADDR_W-1:1] cadr;
   reg  [7:0]  ccnt, tmo;
   reg         cb, cdone, cerr, cev;
   reg  [31:0] cw;
   wire        io_page = &cadr[ADDR_W-1:13];                       // 17760000 .. 17777777: never written by the engine
   wire        mst     = (est == E_M0) | (est == E_M1);
   wire        cp_wr   = req & cp_sel & wb_we_i;
   wire        r_adr   = cp_wr & (wb_adr_i[5:2] == 4'd12);
   wire        r_cnt   = cp_wr & (wb_adr_i[5:2] == 4'd13);
   wire        r_ctl   = cp_wr & (wb_adr_i[5:2] == 4'd14);
   wire        go      = r_ctl & ~hi & wb_sel_i[0] & wb_dat_i[0];
   // a CPU access that moves or resets the read pointer of the controller while the engine uses it: CMD write (high half of register 0), read of FIFOA / FIFOB (low half)
   wire        viol    = req & ~csr_sel & ~cp_sel & (est != E_IDLE) &
                         ((wb_we_i & hi & (wb_adr_i[5:2] == 4'd0)) | (~wb_we_i & ~hi & (wb_adr_i[5:3] == 3'b001 || swp_sel)));
   wire        bad     = (go | r_adr | r_cnt) & (est != E_IDLE);   // GO, address or count written while BUSY
   wire        fin     = (est == E_M1) & cp_ack_i & (ccnt == 8'd1);
   always @(posedge wb_clk_i)
   begin
      cev <= 1'b0;
      if (wb_rst_i || init_i)                                  // the INIT of the CPU (RESET) stops a copy: a bus master must not run on
      begin
         est   <= E_IDLE;
         cdone <= 1'b0;
         cerr  <= 1'b0;
         tmo   <= 8'd0;
      end
      else
      begin
         if (viol | bad) begin cerr <= 1'b1; cev <= 1'b1; end
         if (r_ctl & hi & wb_sel_i[1])                           // write 1 to bit 14 clears DONE, to bit 13 clears ERR
         begin
            if (wb_dat_i[14]) cdone <= 1'b0;
            if (wb_dat_i[13]) cerr  <= 1'b0;
         end
         if (r_adr & (est == E_IDLE))
         begin
            if (!hi) cadr[15:1] <= wb_dat_i[15:1]; else cadr[ADDR_W-1:16] <= wb_dat_i[ADDR_W-17:0];
         end
         if (r_cnt & ~hi & (est == E_IDLE)) ccnt <= wb_dat_i[7:0];
         if (go & (est == E_IDLE)) begin cb <= wb_dat_i[1]; cdone <= 1'b0; est <= E_REQ; end
         tmo <= 8'd0;
         case (est)
         E_REQ: if (state == S_IDLE && !(wb_cyc_i && wb_stb_i) && !m_cyc_i && !own) est <= E_RD;   // not while the host (wb_sdsrv) has the controller
         E_RD:  if (!sd_stall) est <= E_WT;
         E_WT:  if (sd_ack) begin cw <= {sd_rdata[7:0], sd_rdata[15:8], sd_rdata[23:16], sd_rdata[31:24]}; est <= E_M0; end
         E_M0, E_M1:
            if (io_page) begin est <= E_IDLE; cerr <= 1'b1; cev <= 1'b1; end             // the address reached the I/O page: nothing is written
            else if (cp_ack_i)
            begin
               cadr <= cadr + 1'b1;
               if (est == E_M0) est <= E_M1;
               else
               begin
                  ccnt <= ccnt - 1'b1;
                  if (ccnt == 8'd1) begin est <= E_IDLE; cdone <= 1'b1; cev <= 1'b1; end
                  else est <= E_REQ;
               end
            end
            else if (cp_gnt_i)                                 // the timeout counts only while the bus is granted to the engine
            begin
               tmo <= tmo + 1'b1;
               if (tmo == 8'd255) begin est <= E_IDLE; cerr <= 1'b1; cev <= 1'b1; end
            end
         default: ;
         endcase
      end
   end
   assign e_own    = (est == E_RD) | (est == E_WT);
   assign e_stb    = (est == E_RD);
   assign sd_reg   = e_own ? {3'b001, cb} : reg_n;
   assign cp_adr_o = {cadr, 1'b0};
   assign cp_dat_o = (est == E_M1) ? cw[31:16] : cw[15:0];          // cw is the word of FIFOAS (as rd32): the low half first
   assign cp_cyc_o = mst & ~io_page;
   assign cp_stb_o = cp_cyc_o;
   assign cp_we_o  = 1'b1;
   assign cp_sel_o = 2'b11;
   assign cp_ev    = cev;
   assign cp_busy  = (est != E_IDLE);
   assign cp_rd    = (wb_adr_i[5:2] == 4'd12) ? (hi ? {10'h0, cadr[ADDR_W-1:16]} : {cadr[15:1], 1'b0}) :
                     (wb_adr_i[5:2] == 4'd14) ? (hi ? {(est != E_IDLE), cdone, cerr, 13'h0} : {14'h0, cb, 1'b0}) : 16'h0000;
end
else
begin : g_nocp
   assign e_own = 1'b0;
   assign e_stb = 1'b0;
   assign sd_reg = reg_n;
   assign cp_adr_o = {ADDR_W{1'b0}};
   assign cp_dat_o = 16'h0;
   assign cp_cyc_o = 1'b0;
   assign cp_stb_o = 1'b0;
   assign cp_we_o  = 1'b0;
   assign cp_sel_o = 2'b00;
   assign cp_ev    = 1'b0;
   assign cp_busy  = 1'b0;
   assign cp_rd    = 16'h0;
end
endgenerate

wire        sdclk_unused;
wire [31:0] dbg_unused;
wire        dma_cyc_unused, dma_stb_unused, dma_we_unused, sdm_valid_unused, sdm_last_unused, sds_ready_unused;
wire [44:0] dma_addr_unused;
wire [63:0] dma_data_unused;
wire  [7:0] dma_sel_unused;
wire [31:0] sdm_data_unused;
wire        hwreset_unused, v1p8_unused;

wire  [3:0] sd_a = own ? m_adr_i : sd_reg;
wire [31:0] sd_d0 = own ? m_dat_i : sd_wdata;
wire [31:0] sd_dm = (DIV_MIN != 0 && sd_a == 4'd4 && sd_d0[7:0] < DIV_MIN) ? {sd_d0[31:8], DIV_MIN} : sd_d0;   // the PHY register: not a faster SD clock than SD_MAX_HZ
wire [31:0] sd_d  = (SAMPLE_SHIFT != 0 && sd_a == 4'd4) ? {sd_dm[31:21], SAMPLE_SHIFT[4:0], sd_dm[15:0]} : sd_dm;   // ... and the sample shift of the parameter

wire        t_cyc, t_stb, t_we, t_stall, t_ack, t_rst, t_clk;
wire  [3:0] t_adr, t_sel;
wire [31:0] t_dat, t_rdat;
wire  [3:0] sd_s0  = own ? m_sel_i : ((is_wr & ~e_own) ? sd_wsel : 4'hf);
generate
if (ASYNC != 0)
begin : g_async
   wb_sdio_cdc cdc
   (
      .clk_a(wb_clk_i), .rst_a(wb_rst_i),
      .a_cyc(sd_cyc), .a_stb(sd_stb), .a_we(own ? m_we_i : sd_we), .a_adr(sd_a), .a_dat(sd_d), .a_sel(sd_s0),
      .a_stall(sd_stall), .a_ack(sd_ack), .a_rdat(sd_rdata), .a_int(o_int), .a_err(o_err),
      .clk_b(sdclk_i), .b_rst(t_rst),
      .b_cyc(t_cyc), .b_stb(t_stb), .b_we(t_we), .b_adr(t_adr), .b_dat(t_dat), .b_sel(t_sel),
      .b_stall(t_stall), .b_ack(t_ack), .b_rdat(t_rdat), .b_int(t_int), .b_err(t_err)
   );
   assign t_clk = sdclk_i;
end
else
begin : g_sync
   assign t_clk   = wb_clk_i;
   assign t_rst   = wb_rst_i;
   assign t_cyc   = sd_cyc;
   assign t_stb   = sd_stb;
   assign t_we    = own ? m_we_i : sd_we;
   assign t_adr   = sd_a;
   assign t_dat   = sd_d;
   assign t_sel   = sd_s0;
   assign sd_stall = t_stall;
   assign sd_ack   = t_ack;
   assign sd_rdata = t_rdat;
   assign o_int    = t_int;
   assign o_err    = t_err;
end
endgenerate

sdio_top #(
   .LGFIFO(LGFIFO), .NUMIO(NUMIO), .OPT_DMA(1'b0), .OPT_EMMC(1'b0), .OPT_SERDES(1'b0), .OPT_DDR(1'b0),
   .OPT_1P8V(1'b0), .OPT_CARD_DETECT(1'b0), .OPT_BOOTEN(1'b0)
) sdio
(
   .i_clk(t_clk), .i_reset(t_rst), .i_hsclk(t_clk),
   .i_wb_cyc(t_cyc), .i_wb_stb(t_stb), .i_wb_we(t_we),
   .i_wb_addr(t_adr), .i_wb_data(t_dat), .i_wb_sel(t_sel),
   .o_wb_stall(t_stall), .o_wb_ack(t_ack), .o_wb_data(t_rdat),
   .o_dma_cyc(dma_cyc_unused), .o_dma_stb(dma_stb_unused), .o_dma_we(dma_we_unused),
   .o_dma_addr(dma_addr_unused), .o_dma_data(dma_data_unused), .o_dma_sel(dma_sel_unused),
   .i_dma_stall(1'b0), .i_dma_ack(1'b0), .i_dma_data(64'h0), .i_dma_err(1'b0),
   .s_valid(1'b0), .s_ready(sds_ready_unused), .s_data(32'h0),
   .m_valid(sdm_valid_unused), .m_ready(1'b1), .m_data(sdm_data_unused), .m_last(sdm_last_unused),
   .o_ck(sd_clk_o), .i_ds(1'b0),
   .io_cmd(sd_cmd_io), .io_dat(sd_dat_io),
   .i_card_detect(1'b1), .o_hwreset_n(hwreset_unused), .o_1p8v(v1p8_unused), .i_1p8v(1'b0),
   .o_int(t_int), .o_err(t_err), .o_debug(dbg_unused)
);
endmodule
