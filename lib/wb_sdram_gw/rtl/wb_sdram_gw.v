// SPDX-License-Identifier: MIT
//
// wb_sdram_gw - Wishbone slave (16-bit data, byte address) with a write-back cache in front of the Gowin SDRAM controller IP for the embedded
// SDRAM of the GW2AR-18 (SDRAM_controller_top_SIP, "Gowin SDRAM Controller", IPUG279; the IP is not in the repository: see lib/gowin_sdrc),
// for the RAM window of the PDP-11 SoC (wb_soc, MEM_EXT = 1). The memory is 32 bits wide: two 16-bit words of the SoC share a word of the
// controller (address bit 1 selects the half).
//
// The controller takes a start address and a burst length and moves a whole burst (write: one word per clock from the clock of the command;
// read: the words come 12 clocks after the command, one per clock), so the cache line is one burst of BL words (16 bytes with BL = 4). Direct mapped,
// write-back, write-allocate, as wb_sdram (the OpenCores controller): a hit is answered in 3 clocks; a miss copies a dirty victim into a buffer,
// reads the new line (the request is answered when its word arrives) and the buffer is written to the SDRAM in the background. A request that the SoC
// drops before it is answered (the bus timeout of a CPU) is not answered later and a write that was dropped is not done.
//
// The controller clock and the SoC clock are the same clock (wb_clk_i); sdram_clk_i, the clock of the chip, is the same frequency shifted (the
// reference design of Gowin uses the CLKOUTP of the PLL, about 45 degrees; see the PLL of the top). After the reset an image (MEMF, IMG_WORDS 16-bit
// words, hex) is copied into the SDRAM line by line, then ready_o goes high; until then the SoC is held by ready_o (ext_ready).
//
// The ports and the statistics are those of wb_sdram, so the tops can use either.
//
module wb_sdram_gw #(
   parameter ADDR_W   = 22,                // bus address width (bytes), at most 23 (8 MB)
   parameter MEMF     = "",                // image copied to the SDRAM after the initialisation (16-bit hex words)
   parameter IMG_WORDS = 0,                // number of words of the image, 0: none
   parameter SLOW_THR = 80,                // an access of more than this many wb_clk_i is counted as slow
   parameter CACHE_AW = 4,                 // log2 of the number of cache lines (at least 1)
   parameter ACK_HOLD = 1,                 // clocks the acknowledge is held: 1 when the SoC runs on wb_clk_i, 2 when it runs on half of it (aligned)
   parameter BL       = 4                  // words (of 32 bit) per cache line = burst length: 2, 4 or 8 (at most 256 for the IP, but the line is kept in registers)
)(
   input                wb_clk_i,          // the clock of the controller and of the SoC
   input                sdram_clk_i,       // the clock of the chip, the same frequency, shifted
   input                rst_i,             // active high
   input                lock_i,            // the PLL is locked (the controller is held in the reset until then)
   // the SoC side
   input  [ADDR_W-1:0]  adr_i,
   input  [15:0]        dat_i,
   output [15:0]        dat_o,
   input                cyc_i,
   input                stb_i,
   input                we_i,
   input  [1:0]         sel_i,
   output               ack_o,
   output               ready_o,
   // the embedded SDRAM (names of the Gowin tool: no pin constraints needed)
   output               O_sdram_clk,
   output               O_sdram_cke,
   output               O_sdram_cs_n,
   output               O_sdram_cas_n,
   output               O_sdram_ras_n,
   output               O_sdram_wen_n,
   output [3:0]         O_sdram_dqm,
   output [10:0]        O_sdram_addr,
   output [1:0]         O_sdram_ba,
   inout  [31:0]        IO_sdram_dq,
   // statistics
   output reg [15:0]    lat_max,
   output reg [31:0]    cnt_slow,
   output reg [31:0]    cnt_hit,
   output reg [31:0]    cnt_miss,
   output reg [31:0]    cnt_evict
);

function integer clog2(input integer v);
   integer i;
begin
   clog2 = 0;
   for (i = 1; i < v; i = i * 2) clog2 = clog2 + 1;
end
endfunction

localparam CWB   = 32;
localparam [7:0] LEN = BL - 1;
localparam LANES = 4;
localparam BLB   = clog2(BL);
localparam LBB   = BLB + 2;                        // bits of the byte number in a line
localparam TAG_W = ADDR_W - LBB - CACHE_AW;
localparam LINES = 1 << CACHE_AW;
localparam DEPTH = LINES * BL;
localparam AW    = CACHE_AW + BLB;

// ---- the controller (the back end: one burst at a time) -----------------------------------------------------------------------------------
reg         u_wr_n, u_rd_n;
reg  [20:0] u_addr;
reg  [31:0] wk_dat;
wire [31:0] u_rdata;
wire        u_init, u_busy_n, u_rdv, u_ack;
wire [CWB-1:0] vb_word;                           // the word of the victim buffer being written (below)

SDRAM_controller_top_SIP sdrc (
   .O_sdram_clk(O_sdram_clk), .O_sdram_cke(O_sdram_cke), .O_sdram_cs_n(O_sdram_cs_n), .O_sdram_cas_n(O_sdram_cas_n), .O_sdram_ras_n(O_sdram_ras_n),
   .O_sdram_wen_n(O_sdram_wen_n), .O_sdram_dqm(O_sdram_dqm), .O_sdram_addr(O_sdram_addr), .O_sdram_ba(O_sdram_ba), .IO_sdram_dq(IO_sdram_dq),
   .I_sdrc_rst_n(~rst_i & lock_i), .I_sdrc_clk(wb_clk_i), .I_sdram_clk(sdram_clk_i),
   .I_sdrc_selfrefresh(1'b0), .I_sdrc_power_down(1'b0),
   .I_sdrc_wr_n(u_wr_n), .I_sdrc_rd_n(u_rd_n), .I_sdrc_addr(u_addr), .I_sdrc_data_len(LEN), .I_sdrc_dqm(4'b0000),
   .I_sdrc_data(vb_word), .O_sdrc_data(u_rdata),
   .O_sdrc_init_done(u_init), .O_sdrc_busy_n(u_busy_n), .O_sdrc_rd_valid(u_rdv), .O_sdrc_wrd_ack(u_ack)
);

// requests to the back end
reg         rq_rd;                                 // read a line (address rq_adr): cache fill
reg  [20:0] rq_adr;
reg         vb_go;                                 // write the victim buffer (address vb_base) after the fill
reg  [20:0] vb_base;
reg         vb_pend;
reg  [1:0]  bs;
reg         b_wr;
reg  [BLB:0] wk;                                   // the word of the buffer on the data bus
localparam [1:0] B_IDLE = 2'd0, B_ACK = 2'd1, B_GAP = 2'd2, B_WAIT = 2'd3;

reg [CWB-1:0] vb [0:BL-1];
assign vb_word = vb[wk[BLB-1:0]];

always @(posedge wb_clk_i or posedge rst_i)
begin
   if (rst_i)
   begin
      u_wr_n <= 1'b1; u_rd_n <= 1'b1; u_addr <= 21'd0; bs <= B_IDLE; b_wr <= 1'b0; wk <= 0;
   end
   else
   begin
      u_wr_n <= 1'b1;
      u_rd_n <= 1'b1;
      if (b_wr && wk != BL - 1) wk <= wk + 1'b1;
      case (bs)
      B_IDLE:
         if (u_init & u_busy_n)
         begin
            if (rq_rd) begin u_rd_n <= 1'b0; u_addr <= rq_adr; b_wr <= 1'b0; bs <= B_ACK; end
            else if (vb_go) begin u_wr_n <= 1'b0; u_addr <= vb_base; b_wr <= 1'b1; wk <= 0; bs <= B_ACK; end
         end
      B_ACK:                                       // the acknowledge of the command comes 3 clocks after it, busy_n falls a clock later
         if (u_ack) bs <= B_GAP;
      B_GAP:
         bs <= B_WAIT;
      B_WAIT:
         if (u_busy_n) begin bs <= B_IDLE; b_wr <= 1'b0; end
      endcase
   end
end

// ---- the sequence after the reset: the image goes into the SDRAM ----------------------------------------------------------------------------
localparam [2:0] S_RST = 3'd0, S_CPR = 3'd1, S_CPW = 3'd2, S_CPG = 3'd3, S_CPD = 3'd4, S_RUN = 3'd5;
localparam IMG_N = (IMG_WORDS > 0) ? IMG_WORDS : 1;
reg [15:0] img [0:IMG_N + 2 * BL - 1];
integer ii;
initial
begin
   for (ii = 0; ii < IMG_N + 2 * BL; ii = ii + 1) img[ii] = 16'd0;
   if (IMG_WORDS > 0 && MEMF != "")
      $readmemh(MEMF, img);
end

reg [2:0]  st;
reg [20:0] ci;                                     // image half-word
reg [15:0] cw, clo;
reg        ready_r;
assign ready_o = ready_r;
wire [20:0] ci_line = ci >> (BLB + 1);             // line being built
reg        c_vb_we;                                // the init copy writes a word into the victim buffer
reg [BLB-1:0] c_vb_i;
reg [CWB-1:0] c_vb_d;
reg        c_pend_set;

// ---- the cache ------------------------------------------------------------------------------------------------------------------------------
reg         done_r;
reg  [1:0]  ack_age;                               // clocks since the acknowledge started
wire        soc_req = cyc_i & stb_i & ready_r & ~done_r;
reg  [31:0] rd_r;
assign ack_o = done_r & cyc_i & stb_i;
assign dat_o = adr_i[1] ? rd_r[31:16] : rd_r[15:0];

reg  [AW-1:0]  rd_a;
wire [CWB-1:0] q;
reg            w_en;
reg  [AW-1:0]  w_a;
reg  [CWB-1:0] w_d;
reg  [LANES-1:0] w_be;

genvar gl;
generate
for (gl = 0; gl < LANES; gl = gl + 1)
begin : lane
   reg [7:0] mem [0:DEPTH-1];
   reg [7:0] qq;
   always @(posedge wb_clk_i)
   begin
      if (w_en & w_be[gl]) mem[w_a] <= w_d[8*gl +: 8];
      qq <= mem[rd_a];
   end
   assign q[8*gl +: 8] = qq;
end
endgenerate

reg [TAG_W-1:0] tagram [0:LINES-1];
reg             vld    [0:LINES-1];
reg             dty    [0:LINES-1];
reg [CACHE_AW-1:0] rd_i;
reg [TAG_W-1:0] rd_tag;
reg             rd_v, rd_d;
reg             t_en, t_v, t_d;
reg [CACHE_AW-1:0] t_i;
reg [TAG_W-1:0] t_tag;
integer         ti;
initial
   for (ti = 0; ti < LINES; ti = ti + 1) begin tagram[ti] = 0; vld[ti] = 1'b0; dty[ti] = 1'b0; end
always @(posedge wb_clk_i)
begin
   if (t_en) begin tagram[t_i] <= t_tag; vld[t_i] <= t_v; dty[t_i] <= t_d; end
   rd_tag <= tagram[rd_i];
   rd_v   <= vld[rd_i];
   rd_d   <= dty[rd_i];
end

reg [ADDR_W-1:0] q_adr;
reg              q_we;
reg [15:0]       q_dat;
reg [1:0]        q_sel;
wire [CACHE_AW-1:0] q_idx = q_adr[LBB +: CACHE_AW];
wire [TAG_W-1:0]    q_tag = q_adr[ADDR_W-1 -: TAG_W];
wire [BLB-1:0]      q_cwi = q_adr[2 +: BLB];
wire [CACHE_AW-1:0] l_idx = adr_i[LBB +: CACHE_AW];
wire [BLB-1:0]      l_cwi = adr_i[2 +: BLB];

localparam [3:0] C_IDLE = 4'd0, C_LOOK = 4'd1, C_WV = 4'd2, C_VCP = 4'd3, C_FLW = 4'd4, C_FLX = 4'd5, C_SET = 4'd6;
reg [3:0]        cs;
reg              abort_r;
reg              served;
reg [BLB:0]      k;
reg [TAG_W-1:0]  v_tag;
reg              v_dirty;

// the word address (21 bits: bank, row, column) of the line with the byte address given by tag and index
wire [31:0] v_base = ({{(32-TAG_W){1'b0}}, v_tag} << (CACHE_AW + LBB)) | ({{(32-CACHE_AW){1'b0}}, q_idx} << LBB);
wire [31:0] n_base = ({{(32-TAG_W){1'b0}}, q_tag} << (CACHE_AW + LBB)) | ({{(32-CACHE_AW){1'b0}}, q_idx} << LBB);

always @*
begin
   rd_a = {q_idx, q_cwi};
   rd_i = q_idx;
   case (cs)
      C_IDLE: begin rd_a = {l_idx, l_cwi}; rd_i = l_idx; end
      C_VCP:  rd_a = {q_idx, k[BLB-1:0]};
      default: ;
   endcase
end

wire hit = rd_v && (rd_tag == q_tag);
wire [LANES-1:0] soc_be = q_adr[1] ? {q_sel, 2'b00} : {2'b00, q_sel};
wire [CWB-1:0]   soc_wd = {q_dat, q_dat};
wire             live = cyc_i & stb_i & ~abort_r;
reg  [CWB-1:0]   merged;
integer          mi;
always @*
begin
   merged = u_rdata;
   for (mi = 0; mi < LANES; mi = mi + 1)
      if (soc_be[mi]) merged[8*mi +: 8] = soc_wd[8*mi +: 8];
end

always @(posedge wb_clk_i or posedge rst_i)
begin
   if (rst_i)
   begin
      st <= S_RST; ci <= 21'd0; cw <= 16'd0; clo <= 16'd0; ready_r <= 1'b0;
      cs <= C_IDLE; abort_r <= 1'b0; served <= 1'b0; k <= 0; v_tag <= 0; v_dirty <= 1'b0;
      vb_pend <= 1'b0; vb_go <= 1'b0; vb_base <= 21'd0; rq_rd <= 1'b0; rq_adr <= 21'd0;
      done_r <= 1'b0; ack_age <= 2'd0; rd_r <= 32'd0;
      w_en <= 1'b0; w_a <= 0; w_d <= 0; w_be <= 0; t_en <= 1'b0; t_i <= 0; t_tag <= 0; t_v <= 1'b0; t_d <= 1'b0;
      q_adr <= 0; q_we <= 1'b0; q_dat <= 16'd0; q_sel <= 2'd0;
      cnt_hit <= 32'd0; cnt_miss <= 32'd0; cnt_evict <= 32'd0;
   end
   else
   begin
      w_en <= 1'b0;
      t_en <= 1'b0;

      // the write of the victim buffer has finished
      if (bs == B_WAIT && u_busy_n && b_wr) begin vb_pend <= 1'b0; vb_go <= 1'b0; end
      // the read has been taken by the controller
      if (bs == B_IDLE && u_init && u_busy_n && rq_rd) rq_rd <= 1'b0;

      // ---- the image into the SDRAM, a line at a time through the victim buffer --------------------------------------------------------
      case (st)
      S_RST:
         if (u_init) begin ci <= 21'd0; st <= (IMG_WORDS > 0) ? S_CPR : S_RUN; end
      S_CPR: begin cw <= img[ci]; st <= S_CPW; end
      S_CPW:
      begin
         if (ci[0]) vb[ci[BLB:1]] <= {cw, clo};
         else clo <= cw;
         ci <= ci + 1'b1;
         if (ci[BLB:0] == 2 * BL - 1) st <= S_CPG;
         else st <= S_CPR;
      end
      S_CPG:                                      // the line is in the buffer: write it
      begin
         vb_base <= (ci_line - 21'd1) << BLB;
         vb_pend <= 1'b1; vb_go <= 1'b1; st <= S_CPD;
      end
      S_CPD:
         if (!vb_pend) st <= (ci >= IMG_WORDS) ? S_RUN : S_CPR;
      S_RUN:
         ready_r <= 1'b1;
      default: st <= S_RST;
      endcase

      if (ready_r)
      begin
         // the acknowledge lasts ACK_HOLD clocks (a SoC on wb_clk_i takes it in the first, a SoC on half of the clock in one of the two), it must not
         // outlive the request: a master may put the next request on the bus in the clock after the acknowledge without releasing cyc and stb
         if (done_r)
         begin
            ack_age <= ack_age + 1'b1;
            if (ack_age == ACK_HOLD - 1) done_r <= 1'b0;
         end
         else
            ack_age <= 2'd0;
         if (!(cyc_i & stb_i))
         begin
            done_r <= 1'b0;
            if (cs != C_IDLE) abort_r <= 1'b1;
         end

         case (cs)
         C_IDLE:
            if (soc_req)
            begin
               q_adr <= adr_i; q_we <= we_i; q_dat <= dat_i; q_sel <= sel_i;
               abort_r <= 1'b0; served <= 1'b0;
               cs <= C_LOOK;
            end

         C_LOOK:
            if (hit)
            begin
               cnt_hit <= cnt_hit + 1'b1;
               if (live)
               begin
                  if (q_we)
                  begin
                     w_en <= 1'b1; w_a <= {q_idx, q_cwi}; w_d <= soc_wd; w_be <= soc_be;
                     t_en <= 1'b1; t_i <= q_idx; t_tag <= q_tag; t_v <= 1'b1; t_d <= 1'b1;
                  end
                  else
                     rd_r <= q;
                  done_r <= 1'b1;
               end
               cs <= C_IDLE;
            end
            else
            begin
               cnt_miss <= cnt_miss + 1'b1;
               v_tag <= rd_tag; v_dirty <= rd_v & rd_d;
               k <= 0;
               cs <= C_WV;
            end

         C_WV:                                       // the buffer must be in the SDRAM before it is reused and before the read
            if (!vb_pend)
            begin
               k <= 0;
               cs <= v_dirty ? C_VCP : C_FLW;
            end

         C_VCP:
         begin
            if (k != 0) vb[k[BLB-1:0] - 1'b1] <= q;
            if (k == BL)
            begin
               vb[BL-1] <= q;
               vb_pend <= 1'b1; vb_go <= 1'b0; vb_base <= v_base[22:2];
               cnt_evict <= cnt_evict + 1'b1;
               k <= 0; cs <= C_FLW;
            end
            else k <= k + 1'b1;
         end

         C_FLW:                                      // read the new line as one burst
         begin
            rq_adr <= n_base[22:2]; rq_rd <= 1'b1; k <= 0;
            cs <= C_FLX;
         end
         C_FLX:
            if (u_rdv)
            begin
               w_en <= 1'b1; w_a <= {q_idx, k[BLB-1:0]}; w_be <= {LANES{1'b1}};
               if (k[BLB-1:0] == q_cwi && live && !served)
               begin
                  served <= 1'b1;
                  done_r <= 1'b1;
                  if (q_we) w_d <= merged;
                  else begin w_d <= u_rdata; rd_r <= u_rdata; end
               end
               else
                  w_d <= u_rdata;
               k <= k + 1'b1;
               if (k == BL - 1)
               begin
                  t_en <= 1'b1; t_i <= q_idx; t_tag <= q_tag; t_v <= 1'b1;
                  t_d <= q_we & (served | (k[BLB-1:0] == q_cwi && live));
                  cs <= C_SET;
               end
            end

         C_SET:
         begin
            if (vb_pend) vb_go <= 1'b1;
            cs <= C_IDLE;
         end
         default: cs <= C_IDLE;
         endcase
      end
   end
end

// ---- the latency of the accesses of the SoC ---------------------------------------------------------------------------------------------
reg [15:0] lat_c;
always @(posedge wb_clk_i or posedge rst_i)
begin
   if (rst_i)
   begin
      lat_c <= 16'd0; lat_max <= 16'd0; cnt_slow <= 32'd0;
   end
   else if (ready_r)
   begin
      if (cyc_i & stb_i & ~done_r)
         lat_c <= lat_c + 1'b1;
      else
      begin
         if (done_r && lat_c != 16'd0)
         begin
            if (lat_c > lat_max) lat_max <= lat_c;
            if (lat_c > SLOW_THR) cnt_slow <= cnt_slow + 1'b1;
         end
         lat_c <= 16'd0;
      end
   end
end

endmodule
