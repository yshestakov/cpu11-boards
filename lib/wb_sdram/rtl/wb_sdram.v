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
   parameter SLOW_THR = 80                 // an access of more than this many wb_clk_i is counted as slow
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
   output reg [31:0]    cnt_slow           // accesses longer than SLOW_THR
);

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

// TMS: Trfc[27:24] Trp[23:20] Trcd[19:17] Twr[16:15] WBL[9] OpMode[8:7] CL[6:4] BT[3] BL[2:0] (burst length 8 as in the testbench of the controller)
localparam [31:0] TMS0 = (D_RFC << 24) | (D_RP << 20) | (D_RCD << 17) | (D_WR << 15) | (CL << 4) | 32'd3;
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
reg         done_r;                                // answered, and the SoC has not dropped the request yet
wire        soc_req = cyc_i & stb_i & ready_r & ~done_r;
wire [31:0] soc_madr = WIDE ? {10'd0, adr_i[ADDR_W-1:0]} : {9'd0, adr_i[ADDR_W-1:1], 2'b00};
wire [3:0]  soc_msel = WIDE ? (adr_i[1] ? {sel_i, 2'b00} : {2'b00, sel_i}) : {2'b00, sel_i};
wire [31:0] soc_mdat = WIDE ? {dat_i, dat_i} : {16'd0, dat_i};

wire [31:0] m_adr = ready_r ? soc_madr : f_adr;
wire [31:0] m_dat = ready_r ? soc_mdat : f_dat;
wire [3:0]  m_sel = ready_r ? soc_msel : f_sel;
wire        m_we  = ready_r ? we_i : f_we;
wire        m_stb = ready_r ? soc_req : f_stb;
wire        m_cyc = m_stb;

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

reg [31:0] rd_r;
reg [15:0] lat_c;
wire       ack_any = m_ack | m_err;

always @(posedge wb_clk_i or posedge rst_i)
begin
   if (rst_i)
   begin
      st <= S_RST; ri <= 2'd0; wait_cnt <= 9'd0; ci <= 21'd0; cw <= 16'd0; ready_r <= 1'b0;
      f_adr <= 32'd0; f_dat <= 32'd0; f_sel <= 4'd0; f_we <= 1'b0; f_stb <= 1'b0;
      done_r <= 1'b0; rd_r <= 32'd0; lat_c <= 16'd0; lat_max <= 16'd0; cnt_slow <= 32'd0;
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

      // requests of the SoC
      if (ready_r)
      begin
         if (soc_req & ack_any)
         begin
            rd_r   <= m_dat_o;
            done_r <= 1'b1;
         end
         if (!(cyc_i & stb_i))
            done_r <= 1'b0;
         // latency in wb_clk: from the request to the acknowledge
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
end

assign ack_o = done_r & cyc_i & stb_i;
assign dat_o = (WIDE & adr_i[1]) ? rd_r[31:16] : rd_r[15:0];

endmodule
