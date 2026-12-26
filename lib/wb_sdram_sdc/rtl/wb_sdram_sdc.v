// SPDX-License-Identifier: MIT
//
// wb_sdram_sdc - Wishbone slave (16-bit data, byte address) with a write-back cache in front of sdram_ctrl (core yshestakov:ip:sdram_controller,
// github.com/yshestakov/sdram_controller) with the 4M x 16 SDRAM chip of the Terasic DE0 (IS42S16400), for the RAM window of the PDP-11 SoC
// (wb_soc, MEM_EXT = 1).
//
// The controller moves a burst of BL words (1, 2, 4 or 8) per request: a cache line is one burst, 2 * BL bytes. Direct mapped, write-back, write-allocate,
// as wb_sdram_gw (the same cache for the embedded SDRAM of the GW2AR-18 with the Gowin controller): a hit is answered in 3 clocks; a miss copies a dirty victim
// into a buffer, reads the new line (the request is answered when the burst has arrived), and the buffer is written to the SDRAM in the background
// while the SoC goes on with hits. A request that the SoC drops before it is answered (the bus timeout of a CPU) is not answered later and a write that
// was dropped is not done. The acknowledge lasts ACK_HOLD clocks (1: the SoC runs on wb_clk_i, 2: on half of it, aligned).
//
// Clocks: wb_clk_i is the clock of the cache and of the user side of the controller (i_sys_clk); dram_clk_i is the same frequency, a little behind it (the PLL
// of the board makes it: the controller and the chip run on dram_clk_i, the data of the read are taken with wb_clk_i); the lag is 0 to 4 ns in the simulation, see the
// testbench of the controller (0 to 4 ns without pad delays at 100 MHz, 2 ns in the middle; on the board the pad delays move the window and the lag is swept on the hardware). The DRAM pins are those of the DE0 (A12 is not used by this chip).
//
// Address of the controller: {bank[1:0], column[7:0], row[11:0]} of the word address w = byte address / 2: column = w[7:0], bank = w[9:8], row = w[20:10], so a
// line is a burst on one row and the banks alternate every 256 words (512 bytes), a sequential access has a row open in each bank.
//
// After the reset an image (MEMF, IMG_WORDS 16-bit words, hex) is copied into the SDRAM line by line, then ready_o goes high; until then the SoC is held by
// ready_o (ext_ready). The statistics are those of wb_sdram.
//
module wb_sdram_sdc #(
   parameter ADDR_W   = 22,                // bus address width (bytes), at most 22 (4 MB: 2M words of the 4M words of the chip)
   parameter CLK_HZ   = 100000000,         // dram_clk_i, Hz
   parameter CL       = 2,                 // CAS latency
   parameter MEMF     = "",                // image copied to the SDRAM after the initialisation (16-bit hex words)
   parameter IMG_WORDS = 0,                // number of words of the image, 0: none
   parameter SLOW_THR = 80,                // an access of more than this many wb_clk_i is counted as slow
   parameter CACHE_AW = 4,                 // log2 of the number of cache lines (at least 1)
   parameter BL       = 8,                 // words per cache line = burst length: 2, 4 or 8
   parameter ACK_HOLD = 1                  // clocks the acknowledge is held: 1 when the SoC runs on wb_clk_i, 2 when it runs on half of it (aligned)
)(
   input                wb_clk_i,          // the clock of the cache and of the SoC
   input                dram_clk_i,        // the clock of the controller and of the chip, wb_clk_i a little behind
   input                rst_i,             // active high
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

// address of the controller for the line that starts at the byte address base
function [21:0] ctrl_addr(input [31:0] base);
   reg [31:0] w;
begin
   w = base >> 1;
   ctrl_addr = {w[9:8], w[7:0], 1'b0, w[20:10]};
end
endfunction

// ---- the controller (the back end: one burst at a time) ---------------------------------------------------------------------------------
reg         u_rd_req, u_wr_req;
reg  [21:0] u_rd_addr, u_wr_addr;
wire [BL*CWB-1:0] u_wdata, u_rdata;
wire        u_ready, u_accept, u_rdv;

sdram_ctrl #(.ClockFreq(CLK_HZ), .BurstLength(BL), .CasLatency(CL)) sdrc (
   .i_sys_clk(wb_clk_i), .i_dram_clk(dram_clk_i), .i_rst_n(~rst_i),
   .o_ready(u_ready), .o_accept(u_accept),
   .i_wr_req(u_wr_req), .i_wr_addr(u_wr_addr), .i_wr_data(u_wdata),
   .i_rd_req(u_rd_req), .i_rd_addr(u_rd_addr), .o_rd_data(u_rdata), .o_rd_rdy(u_rdv),
   .o_dram_addr(dram_addr_o), .io_dram_data(dram_dq_io), .o_dram_ba_0(dram_ba0_o), .o_dram_ba_1(dram_ba1_o),
   .o_dram_ldqm(dram_ldqm_o), .o_dram_udqm(dram_udqm_o), .o_dram_we_n(dram_we_n_o), .o_dram_cas_n(dram_cas_n_o),
   .o_dram_ras_n(dram_ras_n_o), .o_dram_cs_n(dram_cs_n_o), .o_dram_clk(dram_clk_o), .o_dram_cke(dram_cke_o)
);

// requests to the back end
reg         rq_rd;                                 // read a line (address rq_adr): cache fill
reg  [21:0] rq_adr;
reg         vb_go;                                 // write the victim buffer (address vb_base) after the fill
reg  [21:0] vb_base;
reg         vb_pend;
reg  [1:0]  bs;
reg         b_wr;
localparam [1:0] B_IDLE = 2'd0, B_ADDR = 2'd3, B_REQ = 2'd1, B_RUN = 2'd2;

reg [CWB-1:0] vb [0:BL-1];
genvar gv;
generate
for (gv = 0; gv < BL; gv = gv + 1)
begin : g_vb
   assign u_wdata[gv*CWB +: CWB] = vb[gv];
end
endgenerate

always @(posedge wb_clk_i or posedge rst_i)
begin
   if (rst_i)
   begin
      u_rd_req <= 1'b0; u_wr_req <= 1'b0; u_rd_addr <= 22'd0; u_wr_addr <= 22'd0; bs <= B_IDLE; b_wr <= 1'b0;
   end
   else
   begin
      case (bs)
      B_IDLE:
         if (u_ready & ~u_accept)
         begin
            if (rq_rd) begin u_rd_addr <= rq_adr; b_wr <= 1'b0; bs <= B_ADDR; end
            else if (vb_go) begin u_wr_addr <= vb_base; b_wr <= 1'b1; bs <= B_ADDR; end
         end
      B_ADDR:                                      // the address is on the controller's input a clock before the request (the paths from u_*_addr are two clock paths, see syn/de0_sdram.sdc)
         begin
            if (b_wr) u_wr_req <= 1'b1; else u_rd_req <= 1'b1;
            bs <= B_REQ;
         end
      B_REQ:                                       // the request stays up until the controller has taken it (a refresh may go first)
         if (u_accept) begin u_rd_req <= 1'b0; u_wr_req <= 1'b0; bs <= B_RUN; end
      B_RUN:                                       // the access runs, the controller is ready again at the end
         if (u_ready & ~u_accept) begin bs <= B_IDLE; b_wr <= 1'b0; end
      default: bs <= B_IDLE;
      endcase
   end
end

// ---- the image into the SDRAM, a line at a time through the victim buffer ----------------------------------------------------------------
localparam [2:0] S_RST = 3'd0, S_CPR = 3'd1, S_CPW = 3'd2, S_CPG = 3'd3, S_CPD = 3'd4, S_RUN = 3'd5;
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

localparam [3:0] C_IDLE = 4'd0, C_LOOK = 4'd1, C_WV = 4'd2, C_VCP = 4'd3, C_FLW = 4'd4, C_FLX = 4'd5, C_FWR = 4'd6, C_SET = 4'd7;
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
   flm = u_rdata;
   for (mi = 0; mi < BL; mi = mi + 1)
      if (mi == q_cwi)
         for (lj = 0; lj < LANES; lj = lj + 1)
            if (soc_be[lj]) flm[mi*CWB + 8*lj +: 8] = soc_wd[8*lj +: 8];
end

always @(posedge wb_clk_i or posedge rst_i)
begin
   if (rst_i)
   begin
      st <= S_RST; ci <= 21'd0; cw <= 16'd0; ready_r <= 1'b0;
      cs <= C_IDLE; abort_r <= 1'b0; served <= 1'b0; wmerged <= 1'b0; k <= 0; v_tag <= 0; v_dirty <= 1'b0; fl <= 0;
      vb_pend <= 1'b0; vb_go <= 1'b0; vb_base <= 22'd0; rq_rd <= 1'b0; rq_adr <= 22'd0;
      done_r <= 1'b0; ack_age <= 2'd0; rd_r <= 16'd0;
      w_en <= 1'b0; w_a <= 0; w_d <= 0; w_be <= 0; t_en <= 1'b0; t_i <= 0; t_tag <= 0; t_v <= 1'b0; t_d <= 1'b0;
      q_adr <= 0; q_we <= 1'b0; q_dat <= 16'd0; q_sel <= 2'd0;
      cnt_hit <= 32'd0; cnt_miss <= 32'd0; cnt_evict <= 32'd0;
   end
   else
   begin
      w_en <= 1'b0;
      t_en <= 1'b0;

      // the controller has taken the read, the write of the victim buffer has finished
      if (bs == B_REQ && u_accept && !b_wr) rq_rd <= 1'b0;
      if (bs == B_RUN && u_ready && ~u_accept && b_wr) begin vb_pend <= 1'b0; vb_go <= 1'b0; end

      // ---- the image into the SDRAM, a line at a time through the victim buffer --------------------------------------------------------
      case (st)
      S_RST: begin ci <= 21'd0; st <= (IMG_WORDS > 0) ? S_CPR : S_RUN; end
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
         vb_base <= ctrl_addr({ci_line - 21'd1, {LBB{1'b0}}});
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

         C_WV:                                       // the buffer must be in the SDRAM before it is reused and before the read
            if (!vb_pend)
            begin
               k <= 0;
               cs <= v_dirty ? C_VCP : C_FLW;
            end

         C_VCP:                                      // the dirty victim into the buffer (the arrays are read one word per clock, the data arrives a clock later)
         begin
            if (k != 0) vb[k[BLB-1:0] - 1'b1] <= q;
            if (k == BL)
            begin
               vb[BL-1] <= q;
               vb_pend <= 1'b1; vb_go <= 1'b0; vb_base <= ctrl_addr(v_base);
               cnt_evict <= cnt_evict + 1'b1;
               k <= 0; cs <= C_FLW;
            end
            else k <= k + 1'b1;
         end

         C_FLW:                                      // read the new line as one burst
         begin
            rq_adr <= ctrl_addr(n_base); rq_rd <= 1'b1; k <= 0;
            cs <= C_FLX;
         end
         C_FLX:
            if (u_rdv)                               // the burst has arrived: answer the request, then the line goes into the arrays
            begin
               if (live && q_we)
               begin
                  fl <= flm; wmerged <= 1'b1;
                  done_r <= 1'b1; served <= 1'b1;
               end
               else
               begin
                  fl <= u_rdata;
                  if (live)
                  begin
                     rd_r <= u_rdata[q_cwi*CWB +: CWB];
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
