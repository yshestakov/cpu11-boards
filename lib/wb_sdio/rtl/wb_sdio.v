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
// The access is acknowledged after the 32-bit access has finished (a few clocks). o_int of the controller goes out as irq_o (not used yet).
// The SD clock is at most wb_clk_i / 4 (no DDR, no SERDES): the clock divider of the PHY register is relative to a 100 MHz clock, see wb_clk_i
// in the header of sdio_top.v; at 50 MHz the divider values are half as fast.
//
// Without a vendor IO primitive: the pins are inout ports with the generic IOBUF of the core yshestakov:ip:sdio (rtl/iobuf_generic.v).
//
module wb_sdio #(
   parameter ADDR_W = 22,
   parameter LGFIFO = 10,                // log2 of the FIFO bytes of the controller (10: 1 KB, a block of 512 bytes fits twice)
   parameter NUMIO  = 1                  // the data lines of the card: 1 (SD mode, 1 bit), 4 (the bus width 4 can be set: ACMD6 and the PHY register, bits 11:10 = 01)
)(
   input                wb_clk_i,
   input                wb_rst_i,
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
   output               irq_o
);
localparam [2:0] S_IDLE = 3'd0, S_ISSUE = 3'd1, S_WAIT = 3'd2, S_DONE = 3'd3;

reg  [2:0]  state;
reg  [15:0] lo_dat;                       // the latched low half of a write
reg  [1:0]  lo_sel;
reg  [31:0] rd32;                         // the last 32-bit read
reg  [3:0]  reg_n;
reg         is_wr;
reg  [15:0] hi_dat;
reg  [1:0]  hi_sel;

wire        hi    = wb_adr_i[1];
wire        req   = wb_cyc_i & wb_stb_i & ~wb_ack_o & (state == S_IDLE);
wire        local_acc = hi ? ~wb_we_i : wb_we_i;      // read of the high half, write of the low half: no controller access

wire        sd_stall, sd_ack;
wire [31:0] sd_rdata;
wire        sd_stb = (state == S_ISSUE);

always @(posedge wb_clk_i)
begin
   wb_ack_o <= 1'b0;
   if (wb_rst_i)
   begin
      state  <= S_IDLE;
      lo_sel <= 2'b00;
      lo_dat <= 16'h0000;
      rd32   <= 32'h0;
   end
   else
   case (state)
   S_IDLE:
      if (req)
      begin
         if (local_acc)
         begin
            if (wb_we_i) begin lo_dat <= wb_dat_i; lo_sel <= wb_sel_i; end
            else         wb_dat_o <= rd32[31:16];
            wb_ack_o <= 1'b1;
         end
         else
         begin
            reg_n  <= wb_adr_i[5:2];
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
            rd32     <= sd_rdata;
            wb_dat_o <= sd_rdata[15:0];
         end
         else lo_sel <= 2'b00;
         wb_ack_o <= 1'b1;
         state    <= S_IDLE;
      end
   default: state <= S_IDLE;
   endcase
end

// the controller keeps its pipeline only while cyc is high
wire        sd_cyc  = (state == S_ISSUE) | (state == S_WAIT);
wire [31:0] sd_wdata = {hi_dat, lo_dat};
wire  [3:0] sd_wsel  = {hi_sel, lo_sel};

wire        sdclk_unused;
wire [31:0] dbg_unused;
wire        dma_cyc_unused, dma_stb_unused, dma_we_unused, sdm_valid_unused, sdm_last_unused, sds_ready_unused;
wire [44:0] dma_addr_unused;
wire [63:0] dma_data_unused;
wire  [7:0] dma_sel_unused;
wire [31:0] sdm_data_unused;
wire        hwreset_unused, v1p8_unused;

sdio_top #(
   .LGFIFO(LGFIFO), .NUMIO(NUMIO), .OPT_DMA(1'b0), .OPT_EMMC(1'b0), .OPT_SERDES(1'b0), .OPT_DDR(1'b0),
   .OPT_1P8V(1'b0), .OPT_CARD_DETECT(1'b0), .OPT_BOOTEN(1'b0)
) sdio
(
   .i_clk(wb_clk_i), .i_reset(wb_rst_i), .i_hsclk(wb_clk_i),
   .i_wb_cyc(sd_cyc), .i_wb_stb(sd_stb), .i_wb_we(is_wr),
   .i_wb_addr(reg_n), .i_wb_data(sd_wdata), .i_wb_sel(is_wr ? sd_wsel : 4'hf),
   .o_wb_stall(sd_stall), .o_wb_ack(sd_ack), .o_wb_data(sd_rdata),
   .o_dma_cyc(dma_cyc_unused), .o_dma_stb(dma_stb_unused), .o_dma_we(dma_we_unused),
   .o_dma_addr(dma_addr_unused), .o_dma_data(dma_data_unused), .o_dma_sel(dma_sel_unused),
   .i_dma_stall(1'b0), .i_dma_ack(1'b0), .i_dma_data(64'h0), .i_dma_err(1'b0),
   .s_valid(1'b0), .s_ready(sds_ready_unused), .s_data(32'h0),
   .m_valid(sdm_valid_unused), .m_ready(1'b1), .m_data(sdm_data_unused), .m_last(sdm_last_unused),
   .o_ck(sd_clk_o), .i_ds(1'b0),
   .io_cmd(sd_cmd_io), .io_dat(sd_dat_io),
   .i_card_detect(1'b1), .o_hwreset_n(hwreset_unused), .o_1p8v(v1p8_unused), .i_1p8v(1'b0),
   .o_int(irq_o), .o_debug(dbg_unused)
);
endmodule
