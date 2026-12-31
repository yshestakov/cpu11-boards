// SPDX-License-Identifier: MIT
//
// wb_sdram_sdc_cc - wb_sdram_sdc with the cache in the clock of the SoC (wb_clk_i), which may be any clock, not related to the clock of the SDRAM
// controller (mem_clk_i, 100 MHz on the DE0) by a ratio: the Wishbone slave, the cache arrays, the lookup, the image copy and the statistics run in
// wb_clk_i; only whole lines cross into the clock of sdram_ctrl (mem_clk_i, with dram_clk_i the same frequency a little behind it for the chip).
// The same idea as lib/wb_ddr3/rtl/wb_ddr3_cc.v for the DDR3 of the QA7: the cache in the clock of the SoC, a line at a time across.
//
// Wishbone slave (16-bit data, byte address) with a write-back cache in front of sdram_ctrl (core yshestakov:ip:sdram_controller,
// github.com/yshestakov/sdram_controller) with the 4M x 16 SDRAM chip of the Terasic DE0 (IS42S16400), for the RAM window of the PDP-11 SoC (wb_soc, MEM_EXT = 1).
// The controller moves a burst of BL words (2, 4 or 8) per request: a cache line is one burst, 2 * BL bytes. Direct mapped, write-back, write-allocate,
// as wb_sdram_sdc. A hit is answered in 3 clocks of wb_clk_i (one clock long, no ACK_HOLD).
//
// The crossing is a toggle handshake, one request at a time (as wb_ddr3_cc and lib/wb_sdio/rtl/wb_sdio_cdc.v): the request registers of the cache side
// are written before the request toggle changes and held until the answer toggle is seen; the line register of the mem_clk_i side is written before the
// answer toggle and held until the next request. A request is {rq_w, vb_base and the victim line vb: write that line; rq_r, rq_adr: read a line}; the
// mem_clk_i side writes the victim first and then reads, so a read of a line that was a victim before is ordered after its write (unlike wb_sdram_sdc the
// victim is not written behind the answer: a dirty miss takes one burst more). The image copy at the start is write-only requests.
//
// Every signal that crosses between the clocks (the board's constraints, boards/de0/syn/de0_sdram_fast.sdc, cut all the other paths between the groups):
//   wb_clk_i -> mem_clk_i: req_t (toggle, two flops req_s), and, held while a request is in flight (stable from before the toggle until the answer toggle):
//                          rq_w, rq_r, vb_base, rq_adr, the victim line vb (as u_wdata)
//   mem_clk_i -> wb_clk_i: ack_t (toggle, two flops ak_s), ini_m (the controller has been ready once; two flops ini_s), and the line ln, held from
//                          before ack_t changes until the next request
//   rst_i (asynchronous, active high, the PLLs are not locked) goes through a reset synchroniser in each clock (rw_s, rm_s)
// The toggles are not reset: the first request after a reset waits until the answer of the one that was running has come (busy).
// ready_o goes high when the controller has been ready once and the image is in the SDRAM; until then the SoC is held by ready_o (ext_ready).
// lat_max and cnt_slow count clocks of wb_clk_i. Clocks of the chip: wb_sdram_sdc, the phase of dram_clk_i is swept on the hardware.
//
module wb_sdram_sdc_cc #(
   parameter ADDR_W   = 22,                // bus address width (bytes), at most 22 (4 MB: 2M words of the 4M words of the chip)
   parameter CLK_HZ   = 100000000,         // mem_clk_i (the controller), Hz: not the clock of the SoC
   parameter CL       = 2,                 // CAS latency
   parameter MEMF     = "",                // image copied to the SDRAM after the initialisation (16-bit hex words)
   parameter IMG_WORDS = 0,                // number of words of the image, 0: none
   parameter SLOW_THR = 80,                // an access of more than this many clocks of wb_clk_i is counted as slow
   parameter CACHE_AW = 4,                 // log2 of the number of cache lines (at least 1)
   parameter BL       = 8                  // words per cache line = burst length: 2, 4 or 8
)(
   input                wb_clk_i,          // the clock of the cache and of the SoC, any frequency
   input                mem_clk_i,         // the clock of the user side of the controller
   input                dram_clk_i,        // the clock of the controller and of the chip, mem_clk_i a little behind
   input                rst_i,             // active high, asynchronous (synchronised inside for both clocks)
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
   // the SDRAM chip (the names of the DE0)
   output               dram_clk_o,
   output               dram_cke_o,
   output               dram_cs_n_o,
   output               dram_ras_n_o,
   output               dram_cas_n_o,
   output               dram_we_n_o,
   output               dram_ldqm_o,
   output               dram_udqm_o,
   output [11:0]        dram_addr_o,
   output               dram_ba0_o,
   output               dram_ba1_o,
   inout  [15:0]        dram_dq_io,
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

localparam CWB   = 16;
localparam LANES = 2;
localparam BLB   = clog2(BL);
localparam LBB   = BLB + 1;                        // bits of the byte number in a line
localparam TAG_W = ADDR_W - LBB - CACHE_AW;
localparam LINES = 1 << CACHE_AW;
localparam DEPTH = LINES * BL;
localparam AW    = CACHE_AW + BLB;
localparam ACK_HOLD = 1;                           // the SoC is on wb_clk_i

// address of the controller for the line that starts at the byte address base
function [21:0] ctrl_addr(input [31:0] base);
   reg [31:0] w;
begin
   w = base >> 1;
   ctrl_addr = {w[9:8], w[7:0], 1'b0, w[20:10]};
end
endfunction

// ---- the resets: asserted at once, released in the clock of the domain -----------------------------------------------------------------
(* ASYNC_REG = "TRUE" *) reg [1:0] rw_s = 2'b11;      // wb_clk_i
(* ASYNC_REG = "TRUE" *) reg [1:0] rm_s = 2'b11;      // mem_clk_i
always @(posedge wb_clk_i or posedge rst_i)
   if (rst_i) rw_s <= 2'b11; else rw_s <= {rw_s[0], 1'b0};
always @(posedge mem_clk_i or posedge rst_i)
   if (rst_i) rm_s <= 2'b11; else rm_s <= {rm_s[0], 1'b0};
wire rst_w = rw_s[1];
wire rst_m = rm_s[1];

// ---- the controller (mem_clk_i: one burst at a time) --------------------------------------------------------------------------------------
reg         u_rd_req, u_wr_req;
reg  [21:0] u_rd_addr, u_wr_addr;
wire [BL*CWB-1:0] u_wdata, u_rdata;
wire        u_ready, u_accept, u_rdv;

sdram_ctrl #(.ClockFreq(CLK_HZ), .BurstLength(BL), .CasLatency(CL)) sdrc (
   .i_sys_clk(mem_clk_i), .i_dram_clk(dram_clk_i), .i_rst_n(~rst_m),
   .o_ready(u_ready), .o_accept(u_accept),
   .i_wr_req(u_wr_req), .i_wr_addr(u_wr_addr), .i_wr_data(u_wdata),
   .i_rd_req(u_rd_req), .i_rd_addr(u_rd_addr), .o_rd_data(u_rdata), .o_rd_rdy(u_rdv),
   .o_dram_addr(dram_addr_o), .io_dram_data(dram_dq_io), .o_dram_ba_0(dram_ba0_o), .o_dram_ba_1(dram_ba1_o),
   .o_dram_ldqm(dram_ldqm_o), .o_dram_udqm(dram_udqm_o), .o_dram_we_n(dram_we_n_o), .o_dram_cas_n(dram_cas_n_o),
   .o_dram_ras_n(dram_ras_n_o), .o_dram_cs_n(dram_cs_n_o), .o_dram_clk(dram_clk_o), .o_dram_cke(dram_cke_o)
);

// ---- the crossing ---------------------------------------------------------------------------------------------------------------------------
// the request, written in wb_clk_i before req_t changes and held until the answer toggle is seen
reg         rq_w;                                  // write the victim line vb (address vb_base)
reg         rq_r;                                  // read a line (address rq_adr)
reg  [21:0] rq_adr;
reg  [21:0] vb_base;
reg         req_t = 1'b0;                          // wb_clk_i: changes when a request is ready
reg         ack_t = 1'b0;                          // mem_clk_i: changes when the request is done (and ln is valid after a read)
(* ASYNC_REG = "TRUE" *) reg [1:0] req_s = 2'b00; // req_t in mem_clk_i
(* ASYNC_REG = "TRUE" *) reg [1:0] ak_s  = 2'b00; // ack_t in wb_clk_i
(* ASYNC_REG = "TRUE" *) reg [1:0] ini_s = 2'b00; // ini_m in wb_clk_i
reg         ini_m;                                 // mem_clk_i: the controller has been ready once
reg [BL*CWB-1:0] ln;                               // the line that was read
wire        busy = (req_t != ak_s[1]);             // a request is on its way (also after a reset of the cache side)

always @(posedge wb_clk_i)
begin
   ak_s  <= {ak_s[0], ack_t};
   ini_s <= {ini_s[0], ini_m};
end

reg [CWB-1:0] vb [0:BL-1];
genvar gv;
generate
for (gv = 0; gv < BL; gv = gv + 1)
begin : g_vb
   assign u_wdata[gv*CWB +: CWB] = vb[gv];
end
endgenerate

// mem_clk_i: take the request, write the victim, read the line, answer
reg [2:0]   ms;
reg         m_wr;
localparam [2:0] M_IDLE = 3'd0, M_ADDR = 3'd1, M_REQ = 3'd2, M_RUN = 3'd3;
wire        req_new = (req_s[1] != ack_t);
always @(posedge mem_clk_i or posedge rst_m)
begin
   if (rst_m)
   begin
      u_rd_req <= 1'b0; u_wr_req <= 1'b0; u_rd_addr <= 22'd0; u_wr_addr <= 22'd0; ms <= M_IDLE; m_wr <= 1'b0; ini_m <= 1'b0;
   end
   else
   begin
      req_s <= {req_s[0], req_t};
      if (u_ready) ini_m <= 1'b1;
      case (ms)
      M_IDLE:
         if (req_new && u_ready && ~u_accept)
         begin
            if (rq_w) begin u_wr_addr <= vb_base; m_wr <= 1'b1; ms <= M_ADDR; end
            else      begin u_rd_addr <= rq_adr;  m_wr <= 1'b0; ms <= M_ADDR; end
         end
      M_ADDR:                                      // the address is on the controller's input a clock before the request (the paths from u_*_addr are two clock paths, see syn/de0_sdram.sdc)
         begin
            if (m_wr) u_wr_req <= 1'b1; else u_rd_req <= 1'b1;
            ms <= M_REQ;
         end
      M_REQ:                                       // the request stays up until the controller has taken it (a refresh may go first)
         if (u_accept) begin u_rd_req <= 1'b0; u_wr_req <= 1'b0; ms <= M_RUN; end
      M_RUN:
         if (!m_wr)
         begin
            if (u_rdv) begin ln <= u_rdata; ack_t <= ~ack_t; ms <= M_IDLE; end     // the burst has arrived: answer
         end
         else if (u_ready & ~u_accept)             // the write has finished
         begin
            if (rq_r) begin u_rd_addr <= rq_adr; m_wr <= 1'b0; ms <= M_ADDR; end
            else begin ack_t <= ~ack_t; ms <= M_IDLE; end
         end
      default: ms <= M_IDLE;
      endcase
   end
end

// ---- the image into the SDRAM, a line at a time through the victim buffer ----------------------------------------------------------------
localparam [2:0] S_RST = 3'd0, S_CPR = 3'd1, S_CPW = 3'd2, S_CPG = 3'd3, S_CPD = 3'd4, S_RUN = 3'd5, S_CPT = 3'd6;
localparam IMG_N = (IMG_WORDS > 0) ? IMG_WORDS : 1;
reg [15:0] img [0:IMG_N + BL - 1];
integer ii;
initial
begin
   for (ii = 0; ii < IMG_N + BL; ii = ii + 1) img[ii] = 16'd0;
   if (IMG_WORDS > 0 && MEMF != "")
      $readmemh(MEMF, img);
end

reg [2:0]  st;
reg [20:0] ci;                                     // image word
reg [15:0] cw;
reg        ready_r;
assign ready_o = ready_r;
wire [20:0] ci_line = ci >> BLB;                   // line being built

// ---- the cache ------------------------------------------------------------------------------------------------------------------------------
reg         done_r;
reg  [1:0]  ack_age;                               // clocks since the acknowledge started
wire        soc_req = cyc_i & stb_i & ready_r & ~done_r;
reg  [15:0] rd_r;
assign ack_o = done_r & cyc_i & stb_i;
assign dat_o = rd_r;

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
wire [BLB-1:0]      q_cwi = q_adr[1 +: BLB];
wire [CACHE_AW-1:0] l_idx = adr_i[LBB +: CACHE_AW];
wire [BLB-1:0]      l_cwi = adr_i[1 +: BLB];

localparam [3:0] C_IDLE = 4'd0, C_LOOK = 4'd1, C_WV = 4'd2, C_VCP = 4'd3, C_FLW = 4'd4, C_FLX = 4'd5, C_FWR = 4'd6, C_SET = 4'd7, C_FLT = 4'd8;
reg [3:0]        cs;
reg              abort_r;
reg              served;
reg              wmerged;                          // the write of the request has been merged into the line
reg [BLB:0]      k;
reg [TAG_W-1:0]  v_tag;
reg              v_dirty;
reg [BL*CWB-1:0] fl;                               // the line that came from the SDRAM, on its way into the arrays

// byte address of the line (tag and index)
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
wire [LANES-1:0] soc_be = q_sel;
wire [CWB-1:0]   soc_wd = q_dat;
wire             live = cyc_i & stb_i & ~abort_r;
// the line from the SDRAM with the write of the request merged into its word
reg  [BL*CWB-1:0] flm;
integer           mi, lj;
always @*
begin
   flm = ln;
   for (mi = 0; mi < BL; mi = mi + 1)
      if (mi == q_cwi)
         for (lj = 0; lj < LANES; lj = lj + 1)
            if (soc_be[lj]) flm[mi*CWB + 8*lj +: 8] = soc_wd[8*lj +: 8];
end

always @(posedge wb_clk_i or posedge rst_w)
begin
   if (rst_w)
   begin
      st <= S_RST; ci <= 21'd0; cw <= 16'd0; ready_r <= 1'b0;
      cs <= C_IDLE; abort_r <= 1'b0; served <= 1'b0; wmerged <= 1'b0; k <= 0; v_tag <= 0; v_dirty <= 1'b0; fl <= 0;
      rq_w <= 1'b0; rq_r <= 1'b0; vb_base <= 22'd0; rq_adr <= 22'd0;
      done_r <= 1'b0; ack_age <= 2'd0; rd_r <= 16'd0;
      w_en <= 1'b0; w_a <= 0; w_d <= 0; w_be <= 0; t_en <= 1'b0; t_i <= 0; t_tag <= 0; t_v <= 1'b0; t_d <= 1'b0;
      q_adr <= 0; q_we <= 1'b0; q_dat <= 16'd0; q_sel <= 2'd0;
      cnt_hit <= 32'd0; cnt_miss <= 32'd0; cnt_evict <= 32'd0;
   end
   else
   begin
      w_en <= 1'b0;
      t_en <= 1'b0;

      // ---- the image into the SDRAM, a line at a time through the victim buffer --------------------------------------------------------
      case (st)
      S_RST: if (ini_s[1] && !busy) begin ci <= 21'd0; st <= (IMG_WORDS > 0) ? S_CPR : S_RUN; end
      S_CPR: begin cw <= img[ci]; st <= S_CPW; end
      S_CPW:
      begin
         vb[ci[BLB-1:0]] <= cw;
         ci <= ci + 1'b1;
         if (ci[BLB-1:0] == BL - 1) st <= S_CPG;
         else st <= S_CPR;
      end
      S_CPG:                                      // the line is in the buffer: write it (a write-only request)
      begin
         vb_base <= ctrl_addr({ci_line - 21'd1, {LBB{1'b0}}});
         rq_w <= 1'b1; rq_r <= 1'b0; st <= S_CPT;
      end
      S_CPT: begin req_t <= ~req_t; st <= S_CPD; end         // the request registers have settled: the toggle
      S_CPD:
         if (!busy) st <= (ci >= IMG_WORDS) ? S_RUN : S_CPR;
      S_RUN:
         ready_r <= 1'b1;
      default: st <= S_RST;
      endcase

      if (ready_r)
      begin
         // the acknowledge lasts ACK_HOLD clocks and does not outlive the request (a master may put the next request on the bus in the clock after the
         // acknowledge without releasing cyc and stb)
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
               abort_r <= 1'b0; served <= 1'b0; wmerged <= 1'b0;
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

         C_WV:                                       // the last request is done (always, here: C_FLX waits for the answer): the buffer may be reused
            if (!busy)
            begin
               k <= 0;
               rq_w <= 1'b0;
               cs <= v_dirty ? C_VCP : C_FLW;
            end

         C_VCP:                                      // the dirty victim into the buffer (the arrays are read one word per clock, the data arrives a clock later)
         begin
            if (k != 0) vb[k[BLB-1:0] - 1'b1] <= q;
            if (k == BL)
            begin
               vb[BL-1] <= q;
               rq_w <= 1'b1; vb_base <= ctrl_addr(v_base);
               cnt_evict <= cnt_evict + 1'b1;
               k <= 0; cs <= C_FLW;
            end
            else k <= k + 1'b1;
         end

         C_FLW:                                      // the request: write the dirty victim (rq_w), read the new line as one burst
         begin
            rq_adr <= ctrl_addr(n_base); rq_r <= 1'b1; k <= 0;
            cs <= C_FLT;
         end
         C_FLT:                                      // the request registers have settled: the toggle
         begin
            req_t <= ~req_t;
            cs <= C_FLX;
         end
         C_FLX:
            if (!busy)                               // the answer (the line is in ln, also when the request was dropped: the toggles must stay in step): answer the request, then the line goes into the arrays
            begin
               if (live && q_we)
               begin
                  fl <= flm; wmerged <= 1'b1;
                  done_r <= 1'b1; served <= 1'b1;
               end
               else
               begin
                  fl <= ln;
                  if (live)
                  begin
                     rd_r <= ln[q_cwi*CWB +: CWB];
                     done_r <= 1'b1; served <= 1'b1;
                  end
               end
               k <= 0;
               cs <= C_FWR;
            end

         C_FWR:                                      // the line into the arrays, a word per clock
         begin
            w_en <= 1'b1; w_a <= {q_idx, k[BLB-1:0]}; w_d <= fl[k[BLB-1:0]*CWB +: CWB]; w_be <= {LANES{1'b1}};
            k <= k + 1'b1;
            if (k == BL - 1)
            begin
               t_en <= 1'b1; t_i <= q_idx; t_tag <= q_tag; t_v <= 1'b1; t_d <= wmerged;
               cs <= C_SET;
            end
         end

         C_SET:
            cs <= C_IDLE;
         default: cs <= C_IDLE;
         endcase
      end
   end
end

// ---- the latency of the accesses of the SoC ---------------------------------------------------------------------------------------------
reg [15:0] lat_c;
always @(posedge wb_clk_i or posedge rst_w)
begin
   if (rst_w)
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
