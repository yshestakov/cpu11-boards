// SPDX-License-Identifier: MIT
//
// wb_sdram - Wishbone slave (16-bit data, byte address) in front of the OpenCores "WISHBONE Advanced Memory Controller" (mc_top, yshestakov:ip:mem_ctrl)
// with one SDRAM chip on it, for the RAM window of the PDP-11 SoC (wb_soc, MEM_EXT = 1).
//
// What it adds around mc_top:
//   - the registers of the controller are written by a small state machine after the reset (BA_MASK, CSC0, TMS0 = the SDRAM mode register,
//     CSR = the refresh), then an image (MEMF, IMG_WORDS 16-bit words, hex) is copied from a ROM into the SDRAM, then ready_o goes high. Until
//     then a request of the SoC is not passed on and not acknowledged (the SoC is held by ready_o: ext_ready).
//   - the width: the SoC bus is 16 bits wide with a byte address (ADDR_W), mc_top has a 32-bit bus.
//       WIDE = 0: one 16-bit chip on DQ[15:0] (DE0, 4M x 16): every 16-bit word of the SoC is one 32-bit word of mc_top, the upper 16 bits are not
//                 used (address = word number << 2, byte selects in the lower half).
//       WIDE = 1: a 32-bit memory (the SDRAM in the package of the GW2AR-18, 2M x 32): two words of the SoC share one 32-bit word (address bit 1
//                 selects the half, the byte selects follow).
//   - the clocks: the controller wants the memory clock to be the Wishbone clock divided by two and phase synchronous to it (mc_doc.pdf 2.9). So
//     mc_clk_i (the clock of the SDRAM chip) is wb_clk_i divided by two, from the same PLL, edges aligned. The SoC side is in the clock wb_clk_i
//     (the SoC runs on the Wishbone clock of the controller: no clock crossing), or in a clock that is wb_clk_i divided by two and aligned to it (the
//     memory clock): a request of the SoC is held by the SoC until it sees the acknowledge, so the acknowledge is held until the SoC has taken it.
//
// The cache (CACHE_AW > 0, after the write-back cache of wb_ddr3): direct mapped, 2**CACHE_AW lines, a line is one burst of the controller: BL words of
// the controller (BL = 2, 4 or 8, it is also the burst length of the SDRAM mode register), that is 2 * BL bytes with one 16-bit chip, 4 * BL bytes with a
// 32-bit memory. A hit is answered in 3 clocks. A miss: the previous victim must have been written to the SDRAM (the controller is busy until then); a dirty victim
// is copied into a buffer (BL + 1 clocks); the new line is read with BL consecutive reads in one controller cycle (cyc held: the controller serves the following
// words from its read FIFO as a burst) and **the request is answered when its word arrives**, a write is merged into that word, the rest of the line goes on;
// then the buffer is written to the SDRAM in the background (BL single writes: in mc_wb_if.v a write after an acknowledge within a held cyc is a
// read-modify-write; a burst of writes was not tried), while the SoC goes on with hits. The SDRAM is only written with whole lines.
// A request that the SoC drops before it is answered (the bus timeout of a CPU) is not answered later (the next request would get its data) and a write
// that was dropped is not done. CACHE_AW = 0: no cache, every access of the SoC is one single access of the controller.
// Latency (clocks of wb_clk_i, measured in the testbench): hit 3; an isolated miss answers after 23 to 27 clocks for the first word of a line, 32 (32-bit
// memory, BL 4) to 48 (one 16-bit chip, BL 8) for the last word with a clean victim, 42 to 54 with a dirty victim; a miss behind a running write-back
// adds up to BL * 9 clocks. The bus timers of the CPUs: vm2 51, vm1 56 to 63, f11, lsi, am4 64 clocks.
//
// The SDRAM pins are exported as outputs, the data bus as input / output / output enable (no tristate in here). The clock of the chip is a
// separate, phase shifted clock made by the top (sdram_clk is not here).
//
module wb_sdram #(
   parameter ADDR_W   = 22,                // bus address width (bytes)
   parameter WIDE     = 0,                 // 0: one 16-bit chip on DQ[15:0]; 1: a 32-bit memory
   parameter WB_HZ    = 100000000,         // wb_clk_i, Hz (the memory clock is half of it)
   parameter CL       = 2,                 // CAS latency
   parameter T_RFC_NS = 70,                // auto refresh period
   parameter T_RP_NS  = 20,                // precharge
   parameter T_RCD_NS = 20,                // active to read/write
   parameter T_WR_CLK = 2,                 // write recovery, memory clocks
   parameter REF_INT  = 4,                 // refresh interval: 0 0.98us, 1 1.95, 2 3.9, 3 7.8, 4 15.6, 5 32, 6 62.5, 7 125 us
   parameter MEMF     = "",                // image copied to the SDRAM after the initialisation (16-bit hex words)
   parameter IMG_WORDS = 0,                // number of words of the image, 0: none
   parameter SLOW_THR = 80,                // an access of more than this many wb_clk_i is counted as slow
   parameter CACHE_AW = 0,                 // log2 of the number of cache lines, 0: no cache
   parameter BL       = 8,                 // burst length of the SDRAM and words per cache line: 1, 2, 4 or 8
   parameter ACK_HOLD = 1                  // clocks of wb_clk_i the acknowledge lasts: 1 when the SoC runs on wb_clk_i, 2 when it runs on half of it (aligned)
)(
   input                wb_clk_i,          // the clock of the controller and of the SoC side
   input                mc_clk_i,          // wb_clk_i / 2, aligned: the clock of the SDRAM chip (and of the output registers of the controller)
   input                rst_i,             // active high
   // the SoC side (soc_clk domain)
   input  [ADDR_W-1:0]  adr_i,
   input  [15:0]        dat_i,
   output [15:0]        dat_o,
   input                cyc_i,
   input                stb_i,
   input                we_i,
   input  [1:0]         sel_i,
   output               ack_o,
   output               ready_o,           // the SDRAM is initialised and the image is in it
   // the SDRAM pins (the output registers are clocked by mc_clk_i)
   output               sd_cke,
   output               sd_cs_n,
   output               sd_ras_n,
   output               sd_cas_n,
   output               sd_we_n,
   output [3:0]         sd_dqm,
   output [12:0]        sd_a,
   output [1:0]         sd_ba,
   output [31:0]        sd_dq_o,
   output               sd_dq_oe,
   input  [31:0]        sd_dq_i,
   // statistics
   output reg [15:0]    lat_max,           // the longest access, wb_clk_i from the request to the acknowledge
   output reg [31:0]    cnt_slow,          // accesses longer than SLOW_THR
   output reg [31:0]    cnt_hit,           // cache: hits, misses, dirty lines written back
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

// ---- the registers of mc_top ----------------------------------------------------------------------------------------------------------
localparam [31:0] REG_BASE = 32'h6000_0000;
localparam [31:0] A_CSR = REG_BASE + 32'h00, A_BAM = REG_BASE + 32'h08, A_CSC0 = REG_BASE + 32'h10, A_TMS0 = REG_BASE + 32'h14;

// delay fields: (ns / memory clock period) - 2, at least 0 (mc_doc.pdf 3.3.1.1)
localparam integer MC_HZ = WB_HZ / 2;
function integer dly(input integer ns);
   integer n;
begin
   n = (ns * (MC_HZ / 1000) + 999999) / 1000000;      // clocks, rounded up
   dly = (n > 2) ? n - 2 : 0;
end
endfunction
localparam integer D_RFC = (dly(T_RFC_NS) > 15) ? 15 : dly(T_RFC_NS);
localparam integer D_RP  = (dly(T_RP_NS) > 15) ? 15 : dly(T_RP_NS);
localparam integer D_RCD = (dly(T_RCD_NS) > 7) ? 7 : dly(T_RCD_NS);
localparam integer D_WR  = (T_WR_CLK > 2) ? T_WR_CLK - 2 : 0;

// TMS: Trfc[27:24] Trp[23:20] Trcd[19:17] Twr[16:15] WBL[9] OpMode[8:7] CL[6:4] BT[3] BL[2:0] (BL = log2 of the burst length: 3 is 8 as in the testbench of the controller)
localparam [31:0] TMS0 = (D_RFC << 24) | (D_RP << 20) | (D_RCD << 17) | (D_WR << 15) | (CL << 4) | clog2(BL);
// CSC: KRO[10] (keep the row open), MS[7:6] = 0 (64 Mbit), BW[5:4] (device width: 1 = 16 bit, 2 = 32 bit), EN[0], type SDRAM = 0
localparam [31:0] CSC0 = 32'h0000_0400 | ((WIDE ? 2 : 1) << 4) | 32'd1;
// CSR: refresh prescaler [31:24] = clocks of wb_clk_i for 488 ns, minus 1; REF_INT [10:8]
localparam integer PRESC = (WB_HZ / 2048000) - 1;
localparam [31:0] CSR0 = (PRESC << 24) | (REF_INT << 8);

// ---- the image --------------------------------------------------------------------------------------------------------------------------
reg [15:0] img [0:(IMG_WORDS > 0 ? IMG_WORDS : 1)-1];
integer ii;
initial
begin
   for (ii = 0; ii < (IMG_WORDS > 0 ? IMG_WORDS : 1); ii = ii + 1) img[ii] = 16'd0;
   if (IMG_WORDS > 0 && MEMF != "")
      $readmemh(MEMF, img);
end

// ---- mc_top ----------------------------------------------------------------------------------------------------------------------------
reg  [31:0] f_adr, f_dat;                          // the state machine's request
reg  [3:0]  f_sel;
reg         f_we, f_stb;
wire [31:0] m_dat_o;
wire        m_ack, m_err;
wire [23:0] mc_addr;
wire [31:0] mc_dout;
wire        mc_doe, mc_coe;
wire [3:0]  mc_dqm;
wire        mc_cke, mc_we_n, mc_cas_n, mc_ras_n;
wire [7:0]  mc_cs_n;

reg         ready_r;
assign ready_o = ready_r;

// the request of the SoC (sampled in wb_clk_i; a SoC in the memory clock is aligned to it) as mc_top sees it
reg         done_r;                                // answered (the acknowledge lasts ACK_HOLD clocks), and the SoC has not dropped the request yet
reg  [1:0]  ack_age;                               // clocks since the acknowledge started
wire        soc_req = cyc_i & stb_i & ready_r & ~done_r;
wire [31:0] soc_madr = WIDE ? {10'd0, adr_i[ADDR_W-1:0]} : {9'd0, adr_i[ADDR_W-1:1], 2'b00};
wire [3:0]  soc_msel = WIDE ? (adr_i[1] ? {sel_i, 2'b00} : {2'b00, sel_i}) : {2'b00, sel_i};
wire [31:0] soc_mdat = WIDE ? {dat_i, dat_i} : {16'd0, dat_i};

// the cache's request to the controller (CACHE_AW > 0)
reg  [31:0] c_adr, c_dat;
reg         e_we, e_stb, e_cyc, e_act;             // the write-behind engine's request (the cache's victim buffer is written back while the SoC goes on)
reg  [31:0] e_adr, e_dat;
reg         c_we, c_stb, c_cyc;                   // c_cyc: held across the words of a line fill (the controller serves the following words of a burst from its FIFO)
wire [31:0] cache_madr = c_adr;

wire [31:0] m_adr = !ready_r ? f_adr : (CACHE_AW > 0) ? (e_act ? e_adr : c_adr) : soc_madr;
wire [31:0] m_dat = !ready_r ? f_dat : (CACHE_AW > 0) ? (e_act ? e_dat : c_dat) : soc_mdat;
wire [3:0]  m_sel = !ready_r ? f_sel : (CACHE_AW > 0) ? 4'hF  : soc_msel;
wire        m_we  = !ready_r ? f_we  : (CACHE_AW > 0) ? (e_act ? e_we : c_we) : we_i;
wire        m_stb = !ready_r ? f_stb : (CACHE_AW > 0) ? (e_act ? e_stb : c_stb) : soc_req;
wire        m_cyc = !ready_r ? f_stb : (CACHE_AW > 0) ? (e_act ? e_cyc : c_cyc) : soc_req;

// the power-on configuration is read from the data bus during the reset: give it a fixed value (boot device 0, nothing else matters here)
wire [31:0] mc_din = rst_i ? 32'h0000_0008 : sd_dq_i;

mc_top mc (
   .clk_i(wb_clk_i), .rst_i(rst_i),
   .wb_data_i(m_dat), .wb_data_o(m_dat_o), .wb_addr_i(m_adr), .wb_sel_i(m_sel), .wb_we_i(m_we),
   .wb_cyc_i(m_cyc), .wb_stb_i(m_stb), .wb_ack_o(m_ack), .wb_err_o(m_err),
   .susp_req_i(1'b0), .resume_req_i(1'b0), .suspended_o(), .poc_o(),
   .mc_clk_i(mc_clk_i), .mc_br_pad_i(1'b0), .mc_bg_pad_o(), .mc_ack_pad_i(1'b1),
   .mc_addr_pad_o(mc_addr), .mc_data_pad_i(mc_din), .mc_data_pad_o(mc_dout), .mc_dp_pad_i(4'd0), .mc_dp_pad_o(),
   .mc_doe_pad_doe_o(mc_doe), .mc_dqm_pad_o(mc_dqm), .mc_oe_pad_o_(), .mc_we_pad_o_(mc_we_n), .mc_cas_pad_o_(mc_cas_n),
   .mc_ras_pad_o_(mc_ras_n), .mc_cke_pad_o_(mc_cke), .mc_cs_pad_o_(mc_cs_n), .mc_sts_pad_i(1'b1), .mc_rp_pad_o_(),
   .mc_vpen_pad_o(), .mc_adsc_pad_o_(), .mc_adv_pad_o_(), .mc_zz_pad_o(), .mc_coe_pad_coe_o(mc_coe)
);

// the names of the controller have a trailing underscore for the signals that are active low at the chip; mc_cke_ goes to the CKE pin as it is
assign sd_cke   = mc_cke;
assign sd_cs_n  = mc_cs_n[0];
assign sd_ras_n = mc_ras_n;
assign sd_cas_n = mc_cas_n;
assign sd_we_n  = mc_we_n;
assign sd_dqm   = mc_dqm;
assign sd_a     = mc_addr[12:0];
assign sd_ba    = mc_addr[14:13];
assign sd_dq_o  = mc_dout;
assign sd_dq_oe = mc_doe;

// ---- the sequence after the reset ------------------------------------------------------------------------------------------------------
localparam [2:0] S_RST = 3'd0, S_REG = 3'd1, S_LMR = 3'd2, S_CPR = 3'd3, S_CPW = 3'd4, S_RUN = 3'd5;
reg [2:0]  st;
reg [1:0]  ri;                                     // register being written
reg [8:0]  wait_cnt;
reg [20:0] ci;                                     // image word
reg [15:0] cw;                                     // its value
wire [ADDR_W-1:0] c_byte = {ci[ADDR_W-2:0], 1'b0};

reg [31:0] rd_r;                                   // the word read for the SoC (a half of it is selected by adr_i[1] in the wide mode)
wire       ack_any = m_ack | m_err;

always @(posedge wb_clk_i or posedge rst_i)
begin
   if (rst_i)
   begin
      st <= S_RST; ri <= 2'd0; wait_cnt <= 9'd0; ci <= 21'd0; cw <= 16'd0; ready_r <= 1'b0;
      f_adr <= 32'd0; f_dat <= 32'd0; f_sel <= 4'd0; f_we <= 1'b0; f_stb <= 1'b0;
   end
   else
   begin
      case (st)
      S_RST:                                       // the controller needs a few clocks after the reset (its power-on delay is inside)
      begin
         wait_cnt <= wait_cnt + 1'b1;
         if (wait_cnt == 9'd31) begin st <= S_REG; ri <= 2'd0; end
      end

      S_REG:                                       // the registers, one write at a time, the request is held until the acknowledge
      begin
         f_stb <= 1'b1; f_we <= 1'b1; f_sel <= 4'hF;
         case (ri)
            2'd0: begin f_adr <= A_BAM;  f_dat <= 32'h0000_00F0; end
            2'd1: begin f_adr <= A_CSC0; f_dat <= CSC0; end
            2'd2: begin f_adr <= A_TMS0; f_dat <= TMS0; end
            default: begin f_adr <= A_CSR; f_dat <= CSR0; end
         endcase
         if (f_stb & ack_any)
         begin
            f_stb <= 1'b0;
            if (ri == 2'd3) begin st <= S_LMR; wait_cnt <= 9'd0; end
            else ri <= ri + 1'b1;
         end
      end

      S_LMR:                                       // the mode register is loaded after the write of TMS0; the controller then initialises the chip
      begin
         wait_cnt <= wait_cnt + 1'b1;
         if (wait_cnt == 9'd511) begin st <= (IMG_WORDS > 0) ? S_CPR : S_RUN; ci <= 21'd0; end
      end

      S_CPR:                                       // read the next word of the image (a block RAM output register, one clock)
      begin
         cw <= img[ci];
         st <= S_CPW;
      end
      S_CPW:
      begin
         f_stb <= 1'b1; f_we <= 1'b1;
         f_adr <= WIDE ? {10'd0, c_byte} : {9'd0, c_byte[ADDR_W-1:1], 2'b00};
         f_sel <= WIDE ? (c_byte[1] ? 4'b1100 : 4'b0011) : 4'b0011;
         f_dat <= WIDE ? {cw, cw} : {16'd0, cw};
         if (f_stb & ack_any)
         begin
            f_stb <= 1'b0;
            ci <= ci + 1'b1;
            st <= (ci == IMG_WORDS - 1) ? S_RUN : S_CPR;
         end
      end

      S_RUN:
         ready_r <= 1'b1;
      default: st <= S_RST;
      endcase
   end
end

// ---- the latency of the accesses of the SoC (wb_clk from the request to the acknowledge) ------------------------------------------------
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

assign ack_o = done_r & cyc_i & stb_i;
assign dat_o = (WIDE & adr_i[1]) ? rd_r[31:16] : rd_r[15:0];

generate
if (CACHE_AW == 0)
begin : g_nocache
   // ---- no cache: one single access of the controller per access of the SoC ----------------------------------------------------------------
   always @(posedge wb_clk_i or posedge rst_i)
   begin
      if (rst_i)
      begin
         done_r <= 1'b0; ack_age <= 2'd0; rd_r <= 32'd0; c_adr <= 32'd0; c_dat <= 32'd0; c_we <= 1'b0; c_stb <= 1'b0; c_cyc <= 1'b0;
         e_we <= 1'b0; e_stb <= 1'b0; e_cyc <= 1'b0; e_act <= 1'b0; e_adr <= 32'd0; e_dat <= 32'd0;
         cnt_hit <= 32'd0; cnt_miss <= 32'd0; cnt_evict <= 32'd0;
      end
      else if (ready_r)
      begin
         // the acknowledge lasts ACK_HOLD clocks (a SoC on wb_clk_i takes it in the first, a SoC on half of the clock in one of the two); it must not
         // outlive the request: a master may put the next request on the bus in the clock after the acknowledge without releasing cyc and stb
         if (done_r)
         begin
            ack_age <= ack_age + 1'b1;
            if (ack_age == ACK_HOLD - 1) done_r <= 1'b0;
         end
         else
            ack_age <= 2'd0;
         if (soc_req & ack_any)
         begin
            rd_r   <= m_dat_o;
            done_r <= 1'b1;
         end
         if (!(cyc_i & stb_i))
            done_r <= 1'b0;
      end
   end
end
else
begin : g_cache
   // ---- the write-back cache -----------------------------------------------------------------------------------------------------------------
   localparam LINES = 1 << CACHE_AW;
   localparam BLB   = clog2(BL);                   // bits of the word number in a line (BL >= 2)
   localparam CWB   = WIDE ? 32 : 16;              // bits of a word of the controller that are used
   localparam LANES = CWB / 8;
   localparam LBB   = BLB + (WIDE ? 2 : 1);        // bits of the byte number in a line
   localparam TAG_W = ADDR_W - LBB - CACHE_AW;
   localparam DEPTH = LINES * BL;
   localparam AW    = CACHE_AW + BLB;

   initial
      if (BL < 2 || BL > 8 || (BL & (BL - 1)) != 0)
         $display("wb_sdram: BL must be 2, 4 or 8 with a cache (%0d)", BL);

   // the arrays: the data in byte lanes (a block RAM with byte enables each), the tags, valid and dirty bits
   reg  [AW-1:0]  rd_a;
   wire [CWB-1:0] q;
   reg            w_en;
   reg  [AW-1:0]  w_a;
   reg  [CWB-1:0] w_d;
   reg  [LANES-1:0] w_be;

   genvar gl;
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

   // the request being served
   reg [ADDR_W-1:0] q_adr;
   reg              q_we;
   reg [15:0]       q_dat;
   reg [1:0]        q_sel;
   wire [CACHE_AW-1:0] q_idx = q_adr[LBB +: CACHE_AW];
   wire [TAG_W-1:0]    q_tag = q_adr[ADDR_W-1 -: TAG_W];
   wire [BLB-1:0]      q_cwi = WIDE ? q_adr[2 +: BLB] : q_adr[1 +: BLB];
   wire [CACHE_AW-1:0] l_idx = adr_i[LBB +: CACHE_AW];
   wire [BLB-1:0]      l_cwi = WIDE ? adr_i[2 +: BLB] : adr_i[1 +: BLB];

   localparam [3:0] C_IDLE = 4'd0, C_LOOK = 4'd1, C_WV = 4'd2, C_VCP = 4'd3, C_FLW = 4'd4, C_FLX = 4'd5, C_SET = 4'd6;
   reg [3:0]        cs;
   reg              abort_r;                        // the SoC dropped the request before it was answered (a bus timeout of a CPU): the answer is dropped, a write is not done
   reg              served;                         // the request has been answered during the fill (and a write has been merged)
   reg [BLB:0]      k;                              // word of the line (fill), word being copied (victim)
   reg [TAG_W-1:0]  v_tag;                          // tag of the victim
   reg              v_dirty;

   // the victim buffer and the write-behind engine
   reg [CWB-1:0]    vb [0:BL-1];
   reg              vb_pend;                        // the buffer holds a line that is not yet in the SDRAM
   reg              vb_go;                          // the fill has finished: write it
   reg [31:0]       vb_base;
   reg [1:0]        es;
   reg [BLB:0]      e_k;
   localparam [1:0] E_IDLE = 2'd0, E_REQ = 2'd1, E_WAIT = 2'd2;

   // address of word kk of the line with the byte address base, in the address space of the controller
   function [31:0] caddr(input [31:0] base, input [BLB:0] kk);
   begin
      caddr = (WIDE ? base : (base << 1)) + (kk << 2);
   end
   endfunction
   wire [31:0] v_base = ({{(32-TAG_W){1'b0}}, v_tag} << (CACHE_AW + LBB)) | ({{(32-CACHE_AW){1'b0}}, q_idx} << LBB);
   wire [31:0] n_base = ({{(32-TAG_W){1'b0}}, q_tag} << (CACHE_AW + LBB)) | ({{(32-CACHE_AW){1'b0}}, q_idx} << LBB);

   // the address of the next read of the arrays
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
   wire [LANES-1:0] soc_be = WIDE ? (q_adr[1] ? {q_sel, 2'b00} : {2'b00, q_sel}) : q_sel;
   wire [CWB-1:0]   soc_wd = WIDE ? {q_dat, q_dat} : q_dat;
   wire             live = cyc_i & stb_i & ~abort_r;       // the request is still there
   // the word that arrives in the fill, merged with the data of a write
   reg  [CWB-1:0]   merged;
   integer          mi;
   always @*
   begin
      merged = m_dat_o[CWB-1:0];
      for (mi = 0; mi < LANES; mi = mi + 1)
         if (soc_be[mi]) merged[8*mi +: 8] = soc_wd[8*mi +: 8];
   end

   always @(posedge wb_clk_i or posedge rst_i)
   begin
      if (rst_i)
      begin
         cs <= C_IDLE; abort_r <= 1'b0; served <= 1'b0; k <= 0; v_tag <= 0; v_dirty <= 1'b0;
         vb_pend <= 1'b0; vb_go <= 1'b0; vb_base <= 32'd0; es <= E_IDLE; e_k <= 0;
         e_we <= 1'b0; e_stb <= 1'b0; e_cyc <= 1'b0; e_act <= 1'b0; e_adr <= 32'd0; e_dat <= 32'd0;
         done_r <= 1'b0; ack_age <= 2'd0; rd_r <= 32'd0; c_adr <= 32'd0; c_dat <= 32'd0; c_we <= 1'b0; c_stb <= 1'b0; c_cyc <= 1'b0;
         w_en <= 1'b0; w_a <= 0; w_d <= 0; w_be <= 0; t_en <= 1'b0; t_i <= 0; t_tag <= 0; t_v <= 1'b0; t_d <= 1'b0;
         q_adr <= 0; q_we <= 1'b0; q_dat <= 16'd0; q_sel <= 2'd0;
         cnt_hit <= 32'd0; cnt_miss <= 32'd0; cnt_evict <= 32'd0;
      end
      else if (ready_r)
      begin
         w_en <= 1'b0;
         t_en <= 1'b0;
         // the acknowledge lasts ACK_HOLD clocks (a SoC on wb_clk_i takes it in the first, a SoC on half of the clock in one of the two); it must not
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
            if (cs != C_IDLE) abort_r <= 1'b1;       // dropped while it was being served
         end

         // ---- the write-behind engine: the victim buffer to the controller, one single write per word ---------------------------------------
         case (es)
         E_IDLE:
            if (vb_go) begin e_k <= 0; es <= E_REQ; e_act <= 1'b1; end
         E_REQ:
         begin
            e_adr <= caddr(vb_base, e_k); e_dat <= {{(32-CWB){1'b0}}, vb[e_k[BLB-1:0]]}; e_we <= 1'b1; e_stb <= 1'b1; e_cyc <= 1'b1;
            es <= E_WAIT;
         end
         E_WAIT:
            if (ack_any)
            begin
               e_stb <= 1'b0; e_cyc <= 1'b0; e_we <= 1'b0;
               if (e_k == BL - 1) begin vb_pend <= 1'b0; vb_go <= 1'b0; e_act <= 1'b0; es <= E_IDLE; end
               else begin e_k <= e_k + 1'b1; es <= E_REQ; end
            end
         default: es <= E_IDLE;
         endcase

         // ---- the cache ------------------------------------------------------------------------------------------------------------------
         case (cs)
         C_IDLE:                                     // the arrays are read at the address of the request, the request is latched
            if (soc_req)
            begin
               q_adr <= adr_i; q_we <= we_i; q_dat <= dat_i; q_sel <= sel_i;
               abort_r <= 1'b0; served <= 1'b0;
               cs <= C_LOOK;
            end

         C_LOOK:                                     // tag and data of the line are valid
            if (hit)
            begin
               cnt_hit <= cnt_hit + 1'b1;
               if (live)                             // still the request (it cannot have changed without being dropped first)
               begin
                  if (q_we)
                  begin
                     w_en <= 1'b1; w_a <= {q_idx, q_cwi}; w_d <= soc_wd; w_be <= soc_be;
                     t_en <= 1'b1; t_i <= q_idx; t_tag <= q_tag; t_v <= 1'b1; t_d <= 1'b1;
                  end
                  else
                     rd_r <= {{(32-CWB){1'b0}}, q};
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

         C_WV:                                       // the controller is free only when the previous victim is in the SDRAM
            if (!vb_pend)
            begin
               k <= 0;
               cs <= v_dirty ? C_VCP : C_FLW;
            end

         // copy the dirty victim into the buffer (the arrays are read one word per clock, the data arrives a clock later)
         C_VCP:
         begin
            if (k != 0) vb[k[BLB-1:0] - 1'b1] <= q;
            if (k == BL)
            begin
               vb[BL-1] <= q;
               vb_pend <= 1'b1; vb_go <= 1'b0; vb_base <= v_base;
               cnt_evict <= cnt_evict + 1'b1;
               k <= 0; cs <= C_FLW;
            end
            else k <= k + 1'b1;
         end

         // read the new line: word k from the controller into the arrays; the word that was asked for is answered when it arrives
         C_FLW:
         begin
            c_adr <= caddr(n_base, k); c_we <= 1'b0; c_stb <= 1'b1; c_cyc <= 1'b1;
            cs <= C_FLX;
         end
         C_FLX:
            if (ack_any)
            begin
               c_stb <= 1'b0;
               if (k == BL - 1) c_cyc <= 1'b0;
               w_en <= 1'b1; w_a <= {q_idx, k[BLB-1:0]}; w_be <= {LANES{1'b1}};
               if (k[BLB-1:0] == q_cwi && live && !served)
               begin
                  served <= 1'b1;
                  done_r <= 1'b1;
                  if (q_we) w_d <= merged;
                  else begin w_d <= m_dat_o[CWB-1:0]; rd_r <= {{(32-CWB){1'b0}}, m_dat_o[CWB-1:0]}; end
               end
               else
                  w_d <= m_dat_o[CWB-1:0];
               k <= k + 1'b1;
               if (k == BL - 1)
               begin
                  t_en <= 1'b1; t_i <= q_idx; t_tag <= q_tag; t_v <= 1'b1;
                  t_d <= q_we & (served | (k[BLB-1:0] == q_cwi && live));
                  cs <= C_SET;
               end
               else cs <= C_FLW;
            end

         C_SET:                                      // the last word and the tag are written; the victim goes to the SDRAM
         begin
            if (vb_pend) vb_go <= 1'b1;
            cs <= C_IDLE;
         end
         default: cs <= C_IDLE;
         endcase
      end
   end
end
endgenerate

endmodule
