// SPDX-License-Identifier: MIT
//
// wb_psram - Wishbone slave (16-bit data, byte address) with a write-back cache in front of one x8 HyperRAM die (psram_hb): the RAM window of the PDP-11
// SoC (wb_soc, MEM_EXT = 1) on boards with a HyperRAM / pSRAM (the embedded PSRAM of the Tang Nano 9K: boards/nano9k). A die of 32 Mbit holds 4 MB, the
// 22-bit physical address space of the PDP-11.
//
// The memory is read and written in bursts of 8 words (16 bytes, the cache line; a HyperRAM access costs 3 clocks of address, 2 * lc clocks of latency
// and the words, so a word at a time would be too slow). Direct mapped, write-back, write-allocate, as wb_sdram / wb_sdram_gw: a hit is answered in 3 clocks;
// a miss copies a dirty victim into a buffer, reads the new line (the request is answered when its word arrives) and the buffer is written to the memory
// in the background. A request that the SoC drops before it is answered (the bus timeout of a CPU) is not answered later and a write that was dropped is
// not done. The ports and the statistics are those of wb_sdram_gw, so the tops can use either.
//
// After the reset: RESET# of the memory low for 1024 clocks, 170 us of tVCS (datasheet 11.2.4), the register CR0 is written (latency 3 clocks, fixed latency:
// 'h8FEF; the reset default is latency 6 at up to 166 MHz), the ID0 is read (id_o: 'h005F for a Winbond 32 Mbit die), then an image (MEMF, IMG_WORDS 16-bit
// words, hex) is copied into the memory line by line and ready_o goes high; until then the SoC is held by ready_o (ext_ready).
//
// The pins are in the fabric form of psram_hb; the pin wrapper psram_io_gw (Gowin boards with the embedded PSRAM) makes the DDR signals. One clock for everything (wb_clk_i)
// with a latency of 3 clocks (up to 83 MHz, datasheet 9.4: CR0[7:4] = 1110).
//
module wb_psram #(
   parameter ADDR_W    = 22,               // bus address width (bytes), at most 22 (4 MB, one die)
   parameter MEMF      = "",               // image copied to the memory after the initialisation (16-bit hex words)
   parameter IMG_WORDS = 0,                // number of words of the image, 0: none
   parameter SLOW_THR  = 80,               // an access of more than this many wb_clk_i is counted as slow
   parameter CACHE_AW  = 7,                // log2 of the number of cache lines (at least 1): 7 -> 128 lines of 16 bytes = 2 KB
   parameter ACK_HOLD  = 1,                // clocks the acknowledge is held: 1 when the SoC runs on wb_clk_i, 2 when it runs on half of it (aligned)
   parameter CLK_MHZ   = 32,               // clock in MHz (rounded up), for the power-up delays
   parameter RD_OFF    = 7                 // see psram_hb
)(
   input                wb_clk_i,
   input                rst_i,             // active high
   input                lock_i,            // the PLL is locked (held in the reset until then)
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
   // the pins of the memory in the fabric form (see psram_hb, psram_io_gw)
   output reg           phy_reset_n,
   output               cs_n,
   output               ck_en,
   output [7:0]         dq_a,
   output [7:0]         dq_b,
   output               dq_oe,
   output               rwds_a,
   output               rwds_b,
   output               rwds_oe,
   input  [7:0]         cap_a,
   input  [7:0]         cap_b,
   output reg [15:0]    id_o,              // the ID0 register of the memory, read at the start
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

localparam BL    = 8;                               // words per line
localparam BLB   = 3;
localparam LBB   = BLB + 1;                         // bits of the byte number in a line
localparam TAG_W = ADDR_W - LBB - CACHE_AW;
localparam LINES = 1 << CACHE_AW;
localparam DEPTH = LINES * BL;
localparam AW    = CACHE_AW + BLB;
localparam [2:0] LC = 3'd3;
localparam [15:0] CR0 = 16'h8FEF;                   // normal operation, 50 ohm, latency 3, fixed latency, wrapped burst 32 bytes
localparam RST_CYC = 1024;
localparam VCS_CYC = CLK_MHZ * 170;

// ---- the engine and its users ---------------------------------------------------------------------------------------------------------
reg          eng_go;
reg          c_rd, c_reg;
reg  [20:0]  c_addr;
wire         eng_busy, eng_done, eng_rdv;
wire [3:0]   wr_i, eng_ri;
wire [15:0]  eng_rd;
reg  [1:0]   b_op;
localparam [1:0] OP_RD = 2'd0, OP_WR = 2'd1, OP_CFG = 2'd2, OP_ID = 2'd3;
wire [15:0]  vb_word;
wire [15:0]  wr_d = (b_op == OP_CFG) ? CR0 : vb_word;

psram_hb #(.RWR(3), .RD_OFF(RD_OFF)) eng (
   .clk(wb_clk_i), .rst(rst_i | ~lock_i | ~phy_reset_n), .go(eng_go), .rd(c_rd), .regsp(c_reg), .waddr(c_addr), .nwm1(c_reg ? 4'd0 : 4'd7), .lc(LC),
   .busy(eng_busy), .done(eng_done), .wr_i(wr_i), .wr_d(wr_d), .wr_m(2'b00), .rd_v(eng_rdv), .rd_i(eng_ri), .rd_d(eng_rd),
   .cs_n(cs_n), .ck_en(ck_en), .dq_a(dq_a), .dq_b(dq_b), .dq_oe(dq_oe), .rwds_a(rwds_a), .rwds_b(rwds_b), .rwds_oe(rwds_oe),
   .cap_a(cap_a), .cap_b(cap_b));

// requests to the back end
reg          cfg_rq, id_rq;                         // the register accesses of the start
reg          rq_rd;                                 // read a line (address rq_adr): cache fill
reg  [20:0]  rq_adr;
reg          vb_go;                                 // write the victim buffer (address vb_base) after the fill
reg  [20:0]  vb_base;
reg          vb_pend;
reg  [1:0]   bs;
localparam [1:0] B_IDLE = 2'd0, B_GO = 2'd1, B_WAIT = 2'd2;
wire         b_idle = (bs == B_IDLE) & ~eng_busy & ~eng_go;

reg [15:0] vb [0:BL-1];
assign vb_word = vb[wr_i[BLB-1:0]];

always @(posedge wb_clk_i or posedge rst_i)
begin
   if (rst_i)
   begin
      eng_go <= 1'b0; c_rd <= 1'b0; c_reg <= 1'b0; c_addr <= 21'd0; b_op <= OP_RD; bs <= B_IDLE;
   end
   else
   begin
      eng_go <= 1'b0;
      case (bs)
      B_IDLE:
         if (lock_i && phy_reset_n && b_idle && init_go)
         begin
            if (cfg_rq)      begin b_op <= OP_CFG; c_rd <= 1'b0; c_reg <= 1'b1; c_addr <= 21'h000800; bs <= B_GO; end
            else if (id_rq)  begin b_op <= OP_ID;  c_rd <= 1'b1; c_reg <= 1'b1; c_addr <= 21'h000000; bs <= B_GO; end
            else if (rq_rd)  begin b_op <= OP_RD;  c_rd <= 1'b1; c_reg <= 1'b0; c_addr <= rq_adr;     bs <= B_GO; end
            else if (vb_go)  begin b_op <= OP_WR;  c_rd <= 1'b0; c_reg <= 1'b0; c_addr <= vb_base;    bs <= B_GO; end
         end
      B_GO:
      begin
         eng_go <= 1'b1; bs <= B_WAIT;
      end
      B_WAIT:
         if (eng_done) bs <= B_IDLE;
      default: bs <= B_IDLE;
      endcase
   end
end

// ---- the sequence after the reset ------------------------------------------------------------------------------------------------------
localparam [3:0] S_RST = 4'd0, S_VCS = 4'd1, S_CFG = 4'd2, S_CFW = 4'd3, S_ID = 4'd4, S_IDW = 4'd5, S_CPR = 4'd6, S_CPW = 4'd7, S_CPG = 4'd8, S_CPD = 4'd9, S_RUN = 4'd10;
localparam IMG_N = (IMG_WORDS > 0) ? IMG_WORDS : 1;
reg [15:0] img [0:IMG_N + 2 * BL - 1];
integer ii;
initial
begin
   for (ii = 0; ii < IMG_N + 2 * BL; ii = ii + 1) img[ii] = 16'd0;
   if (IMG_WORDS > 0 && MEMF != "")
      $readmemh(MEMF, img);
end

reg [3:0]  st;
reg [20:0] ci;                                     // image word
reg [15:0] cw;
reg [15:0] pcnt;
reg        ready_r;
reg        init_go;                                // the back end may start (after the power-up delays)
assign ready_o = ready_r;

// ---- the cache ------------------------------------------------------------------------------------------------------------------------------
reg         done_r;
reg  [1:0]  ack_age;                               // clocks since the acknowledge started
wire        soc_req = cyc_i & stb_i & ready_r & ~done_r;
reg  [15:0] rd_r;
assign ack_o = done_r & cyc_i & stb_i;
assign dat_o = rd_r;

reg  [AW-1:0]  rd_a;
wire [15:0]    q;
reg            w_en;
reg  [AW-1:0]  w_a;
reg  [15:0]    w_d;
reg  [1:0]     w_be;

genvar gl;
generate
for (gl = 0; gl < 2; gl = gl + 1)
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
wire [BLB-1:0]      q_cwi = q_adr[1 +: BLB];
wire [CACHE_AW-1:0] l_idx = adr_i[LBB +: CACHE_AW];
wire [BLB-1:0]      l_cwi = adr_i[1 +: BLB];

localparam [3:0] C_IDLE = 4'd0, C_LOOK = 4'd1, C_WV = 4'd2, C_VCP = 4'd3, C_FLW = 4'd4, C_FLX = 4'd5, C_SET = 4'd6;
reg [3:0]        cs;
reg              abort_r;
reg              served;
reg [BLB:0]      k;
reg [TAG_W-1:0]  v_tag;
reg              v_dirty;

// the word address (21 bits) of the line with the byte address given by tag and index
wire [31:0] v_base = ({{(32-TAG_W){1'b0}}, v_tag} << (CACHE_AW + BLB)) | ({{(32-CACHE_AW){1'b0}}, q_idx} << BLB);
wire [31:0] n_base = ({{(32-TAG_W){1'b0}}, q_tag} << (CACHE_AW + BLB)) | ({{(32-CACHE_AW){1'b0}}, q_idx} << BLB);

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
wire [1:0]  soc_be = q_sel;
wire        live = cyc_i & stb_i & ~abort_r;
reg  [15:0] merged;
always @*
begin
   merged = eng_rd;
   if (soc_be[0]) merged[7:0]  = q_dat[7:0];
   if (soc_be[1]) merged[15:8] = q_dat[15:8];
end

always @(posedge wb_clk_i or posedge rst_i)
begin
   if (rst_i)
   begin
      st <= S_RST; ci <= 21'd0; cw <= 16'd0; ready_r <= 1'b0; pcnt <= 16'd0; phy_reset_n <= 1'b0; init_go <= 1'b0; cfg_rq <= 1'b0; id_rq <= 1'b0;
      cs <= C_IDLE; abort_r <= 1'b0; served <= 1'b0; k <= 0; v_tag <= 0; v_dirty <= 1'b0;
      vb_pend <= 1'b0; vb_go <= 1'b0; vb_base <= 21'd0; rq_rd <= 1'b0; rq_adr <= 21'd0;
      done_r <= 1'b0; ack_age <= 2'd0; rd_r <= 16'd0; id_o <= 16'd0;
      w_en <= 1'b0; w_a <= 0; w_d <= 0; w_be <= 0; t_en <= 1'b0; t_i <= 0; t_tag <= 0; t_v <= 1'b0; t_d <= 1'b0;
      q_adr <= 0; q_we <= 1'b0; q_dat <= 16'd0; q_sel <= 2'd0;
      cnt_hit <= 32'd0; cnt_miss <= 32'd0; cnt_evict <= 32'd0;
   end
   else
   begin
      w_en <= 1'b0;
      t_en <= 1'b0;
      if (eng_rdv && b_op == OP_ID && eng_ri == 4'd0) id_o <= {eng_rd[7:0], eng_rd[15:8]};   // a register word comes high byte first

      // the write of the victim buffer has finished
      if (bs == B_WAIT && eng_done && b_op == OP_WR) begin vb_pend <= 1'b0; vb_go <= 1'b0; end
      // the back end has taken the requests
      if (bs == B_IDLE && lock_i && phy_reset_n && b_idle && init_go)
      begin
         if (cfg_rq) cfg_rq <= 1'b0;
         else if (id_rq) id_rq <= 1'b0;
         else if (rq_rd) rq_rd <= 1'b0;
      end

      case (st)
      S_RST:                                       // RESET# low
         if (!lock_i) pcnt <= 16'd0;
         else
         begin
            pcnt <= pcnt + 1'b1;
            if (pcnt == RST_CYC) begin phy_reset_n <= 1'b1; pcnt <= 16'd0; st <= S_VCS; end
         end
      S_VCS:                                       // tVCS after RESET# high
      begin
         pcnt <= pcnt + 1'b1;
         if (pcnt == VCS_CYC) begin init_go <= 1'b1; st <= S_CFG; end
      end
      S_CFG: begin cfg_rq <= 1'b1; st <= S_CFW; end
      S_CFW: if (!cfg_rq && b_idle) st <= S_ID;
      S_ID:  begin id_rq <= 1'b1; st <= S_IDW; end
      S_IDW: if (!id_rq && b_idle) begin ci <= 21'd0; st <= (IMG_WORDS > 0) ? S_CPR : S_RUN; end
      S_CPR: begin cw <= img[ci]; st <= S_CPW; end
      S_CPW:
      begin
         vb[ci[BLB-1:0]] <= cw;
         ci <= ci + 1'b1;
         if (ci[BLB-1:0] == BL - 1) st <= S_CPG;
         else st <= S_CPR;
      end
      S_CPG:                                      // the line is in the buffer: write it
      begin
         vb_base <= ci - BL;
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
                     w_en <= 1'b1; w_a <= {q_idx, q_cwi}; w_d <= q_dat; w_be <= soc_be;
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

         C_WV:                                       // the buffer must be in the memory before it is reused and before the read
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
               vb_pend <= 1'b1; vb_go <= 1'b0; vb_base <= v_base[20:0];
               cnt_evict <= cnt_evict + 1'b1;
               k <= 0; cs <= C_FLW;
            end
            else k <= k + 1'b1;
         end

         C_FLW:                                      // read the new line as one burst
         begin
            rq_adr <= n_base[20:0]; rq_rd <= 1'b1; k <= 0;
            cs <= C_FLX;
         end
         C_FLX:
            if (eng_rdv && b_op == OP_RD)
            begin
               w_en <= 1'b1; w_a <= {q_idx, k[BLB-1:0]}; w_be <= 2'b11;
               if (k[BLB-1:0] == q_cwi && live && !served)
               begin
                  served <= 1'b1;
                  done_r <= 1'b1;
                  if (q_we) w_d <= merged;
                  else begin w_d <= eng_rd; rd_r <= eng_rd; end
               end
               else
                  w_d <= eng_rd;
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
