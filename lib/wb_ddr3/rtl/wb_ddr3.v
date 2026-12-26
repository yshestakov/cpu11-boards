// SPDX-License-Identifier: MIT
//
// wb_ddr3 - Wishbone slave (16-bit data, byte address) in front of the user interface of a Xilinx MIG 7-series DDR3 controller
//
// A direct-mapped write-back cache with lines of 16 bytes: one line is exactly one DDR3 burst of 8 on a 16-bit
// memory, which is one 128-bit word of the 4:1 user interface. One request at a time, no clock domain crossing:
// the Wishbone side runs in the clock of the user interface (ui_clk), or in a related one (see ACK_HOLD).
//
// Timing: a hit is acknowledged 3 clocks after the strobe (capture, lookup, ack). A miss reads the line (about 300 ns on a DDR3-800)
// and answers from the arriving line at once; a dirty line that is replaced (the victim) is parked in a buffer and written to the
// DDR3 afterwards, before the next request is taken (write behind), so the CPU does not wait for it. Write allocate. A byte write is
// a merge into the cached line, the MIG is only written with whole lines, so the byte masks of the interface are not used.
//
// Why the latency matters: the f11 gives a bus cycle 64 of its clocks (640 ns at 100 MHz) and then takes a bus error. lat_max and
// cnt_slow measure the longest access (clocks from the capture to the acknowledge) and count the accesses over SLOW_THR clocks.
//
// Address: bits [3:0] byte in the line, [3:1] the word; the index follows, then the tag. The MIG address (app_addr) is
// the word address of the line: the byte address >> 1, bits [2:0] are zero for a burst of 8.
//
// Preload: PRELOAD_LINES lines are filled from MEMF at configuration time and marked valid and dirty, so a
// program image of up to the cache size needs no copy loop (it is written back when its line is evicted).
//
// The module does not touch anything until init_calib_complete (the DDR3 calibration), no acknowledge before that.
//
// A master in a clock that is a fraction of ui_clk (the SoC at 50 MHz, ui_clk 100 MHz, clocks from one MMCM, so related) sees a
// one clock acknowledge only by chance: ACK_HOLD = 2 holds it for two clocks; the request is held by the master until it sees it.
//
module wb_ddr3 #(
   parameter ADDR_W        = 22,        // bus address width (bytes)
   parameter CACHE_AW      = 9,         // log2 of the number of lines (9: 512 lines = 8 KB)
   parameter PRELOAD_LINES = 0,         // lines taken from MEMF (<= 2**CACHE_AW)
   parameter ACK_HOLD      = 1,         // clocks of ui_clk the acknowledge is held: 2 for a master at half the clock
   parameter SLOW_THR      = 62,        // an access that takes more clocks than this (capture to acknowledge) is counted as slow
   parameter IMG_WIDE      = 0,         // 0: MEMF has 16-bit hex words (simulation); 1: one 128-bit hex line per cache line, loaded directly into the
                                        //    RAM array: the only form that Vivado turns into the initial contents of the block RAM
   parameter MEMF          = ""         // image
)(
   input                wb_clk_i,        // ui_clk of the MIG
   input                wb_rst_i,        // ui_clk_sync_rst
   input  [ADDR_W-1:0]  wb_adr_i,
   input  [15:0]        wb_dat_i,
   output [15:0]        wb_dat_o,
   input                wb_cyc_i,
   input                wb_we_i,
   input  [1:0]         wb_sel_i,
   input                wb_stb_i,
   output               wb_ack_o,

   // MIG user interface
   input                init_calib_complete,
   output reg [27:0]    app_addr,
   output reg [2:0]     app_cmd,
   output reg           app_en,
   input                app_rdy,
   output reg [127:0]   app_wdf_data,
   output [15:0]        app_wdf_mask,
   output reg           app_wdf_wren,
   output               app_wdf_end,
   input                app_wdf_rdy,
   input  [127:0]       app_rd_data,
   input                app_rd_data_valid,

   // statistics (since the reset of the FPGA)
   output reg [31:0]    cnt_hit,
   output reg [31:0]    cnt_miss,
   output reg [31:0]    cnt_evict,
   output reg [15:0]    lat_max,         // the longest access, clocks from the capture to the acknowledge
   output reg [31:0]    cnt_slow         // accesses longer than SLOW_THR clocks
);

localparam LINES = 1 << CACHE_AW;
localparam TAG_W = ADDR_W - 4 - CACHE_AW;
localparam IDX_L = 4;
localparam IDX_H = 4 + CACHE_AW - 1;

localparam [2:0] S_IDLE   = 3'd0,    // wait for a request (first the write of a parked victim)
                 S_LOOK   = 3'd1,    // compare the tag, hit: answer, miss: park the victim and read the line
                 S_FILLC  = 3'd2,    // the read command is taken by the MIG
                 S_FILLW  = 3'd3,    // the line arrives: answer, write it into the arrays
                 S_DONE   = 3'd4,    // acknowledge
                 S_VICW   = 3'd5;    // the write of the victim is taken by the MIG

reg [2:0]         st;

// the request being served
reg [ADDR_W-1:0]  lat_adr;
reg               lat_we;
reg [1:0]         lat_sel;
reg [15:0]        lat_dat;
reg [15:0]        dat_r;

wire [CACHE_AW-1:0] lat_idx = lat_adr[IDX_H:IDX_L];
wire [TAG_W-1:0]    lat_tag = lat_adr[ADDR_W-1:IDX_H+1];
wire [2:0]          lat_wrd = lat_adr[3:1];

reg [11:0]        lat;                     // clocks since the capture
reg [1:0]         hold;                    // clocks the acknowledge has been held

// the parked victim: a dirty line that was replaced and is not yet in the DDR3
reg               vic_pend;
reg [27:0]        vic_addr;
reg [127:0]       vic_data;

// ---- the cache arrays -------------------------------------------------------------------------------------------------
// data: one 128-bit wide RAM with a write enable per byte (a block RAM in SDP mode with byte write enables: 2 RAMB36 for
// 512 lines), read port and write port separate
reg [127:0]       dram   [0:LINES-1];
reg [TAG_W-1:0]   tagram [0:LINES-1];
reg               vld    [0:LINES-1];
reg               dty    [0:LINES-1];

wire              rd_en  = (st == S_IDLE);
wire [CACHE_AW-1:0] rd_idx = wb_adr_i[IDX_H:IDX_L];

reg [TAG_W-1:0]   rd_tag;
reg               rd_v, rd_d;
reg  [127:0]      rd_line;

reg               wr_en;                 // write the data bytes selected by wr_be
reg [15:0]        wr_be;
reg [127:0]       wr_line;
reg [CACHE_AW-1:0] wr_idx;

integer           j;
always @(posedge wb_clk_i)
begin
   if (rd_en)
      rd_line <= dram[rd_idx];
   if (wr_en)
      for (j = 0; j < 16; j = j + 1)
         if (wr_be[j])
            dram[wr_idx][8*j +: 8] <= wr_line[8*j +: 8];
end

reg [15:0]        img [0:(PRELOAD_LINES > 0 ? PRELOAD_LINES*8 : 1)-1];
integer           pi, pw;
initial
begin
   for (pi = 0; pi < LINES; pi = pi + 1)
   begin
      dram[pi]   = 128'd0;
      tagram[pi] = {TAG_W{1'b0}};
      vld[pi]    = 1'b0;
      dty[pi]    = 1'b0;
   end
   if (PRELOAD_LINES > 0)
   begin
      for (pi = 0; pi < PRELOAD_LINES; pi = pi + 1)    // lines with the image: valid and dirty
      begin
         vld[pi] = 1'b1;
         dty[pi] = 1'b1;
      end
      if (IMG_WIDE)
         $readmemh(MEMF, dram);
      else
      begin
         for (pi = 0; pi < PRELOAD_LINES*8; pi = pi + 1)
            img[pi] = 16'h0000;
         $readmemh(MEMF, img);
         for (pi = 0; pi < PRELOAD_LINES; pi = pi + 1)
            for (pw = 0; pw < 8; pw = pw + 1)
               dram[pi][16*pw +: 16] = img[pi*8 + pw];
      end
   end
end

always @(posedge wb_clk_i)
   if (rd_en)
   begin
      rd_tag <= tagram[rd_idx];
      rd_v   <= vld[rd_idx];
      rd_d   <= dty[rd_idx];
   end

// ---- the lookup -------------------------------------------------------------------------------------------------------
wire        hit      = rd_v & (rd_tag == lat_tag);
wire [15:0] rd_word  = rd_line[16*lat_wrd +: 16];

// the arriving line with the bytes of a write request merged in
wire [15:0]  mrg_be = {14'd0, lat_sel} << {lat_wrd, 1'b0};
reg  [127:0] mrg;
integer      m;
always @*
   for (m = 0; m < 16; m = m + 1)
      mrg[8*m +: 8] = mrg_be[m] ? (m % 2 ? lat_dat[15:8] : lat_dat[7:0]) : app_rd_data[8*m +: 8];

assign wb_dat_o     = dat_r;
assign wb_ack_o     = (st == S_DONE);
assign app_wdf_mask = 16'h0000;                  // all bytes are written
assign app_wdf_end  = app_wdf_wren;              // one beat per burst on the 4:1 interface

// MIG word address of a line
function [27:0] line_addr;
   input [TAG_W-1:0]     tag;
   input [CACHE_AW-1:0]  idx;
   begin
      line_addr = 28'd0;
      line_addr[TAG_W+CACHE_AW+2:3] = {tag, idx};
   end
endfunction

always @(posedge wb_clk_i)
begin
   wr_en <= 1'b0;
   if (wb_rst_i)
   begin
      st           <= S_IDLE;
      app_en       <= 1'b0;
      app_wdf_wren <= 1'b0;
      app_cmd      <= 3'b000;
      app_addr     <= 28'd0;
      app_wdf_data <= 128'd0;
      cnt_hit      <= 32'd0;
      cnt_miss     <= 32'd0;
      cnt_evict    <= 32'd0;
      dat_r        <= 16'd0;
      hold         <= 2'd0;
      lat          <= 12'd0;
      lat_max      <= 16'd0;
      cnt_slow     <= 32'd0;
      vic_pend     <= 1'b0;
   end
   else
   begin
   if (st != S_IDLE && lat != 12'hFFF)
      lat <= lat + 12'd1;
   case (st)
   S_IDLE:
      if (vic_pend)
      begin
         // first the write of the parked victim: a later read of the same line then finds the new data in the DDR3
         app_addr     <= vic_addr;
         app_cmd      <= 3'b000;
         app_en       <= 1'b1;
         app_wdf_data <= vic_data;
         app_wdf_wren <= 1'b1;
         st           <= S_VICW;
      end
      else if (init_calib_complete & wb_cyc_i & wb_stb_i)
      begin
         lat     <= 12'd1;
         lat_adr <= wb_adr_i;
         lat_we  <= wb_we_i;
         lat_sel <= wb_sel_i;
         lat_dat <= wb_dat_i;
         st      <= S_LOOK;
      end

   S_LOOK:
      if (hit)
      begin
         cnt_hit <= cnt_hit + 32'd1;
         if (lat_we)
         begin
            wr_en   <= 1'b1;
            wr_idx  <= lat_idx;
            wr_line <= {8{lat_dat}};
            wr_be   <= mrg_be;
            dty[lat_idx] <= 1'b1;
         end
         else
            dat_r <= rd_word;
         st <= S_DONE;
      end
      else
      begin
         cnt_miss <= cnt_miss + 32'd1;
         if (rd_v & rd_d)
         begin
            // park the old line, it is written after the answer
            cnt_evict <= cnt_evict + 32'd1;
            vic_pend  <= 1'b1;
            vic_addr  <= line_addr(rd_tag, lat_idx);
            vic_data  <= rd_line;
         end
         app_addr <= line_addr(lat_tag, lat_idx);
         app_cmd  <= 3'b001;
         app_en   <= 1'b1;
         st       <= S_FILLC;
      end

   S_FILLC:
      if (app_en & app_rdy)
      begin
         app_en <= 1'b0;
         st     <= S_FILLW;
      end

   S_FILLW:
      if (app_rd_data_valid)
      begin
         // answer from the arriving line; the arrays get it (merged with a write) one clock later
         wr_en   <= 1'b1;
         wr_idx  <= lat_idx;
         wr_line <= lat_we ? mrg : app_rd_data;
         wr_be   <= 16'hFFFF;
         tagram[lat_idx] <= lat_tag;
         vld[lat_idx]    <= 1'b1;
         dty[lat_idx]    <= lat_we;
         if (!lat_we)
            dat_r <= app_rd_data[16*lat_wrd +: 16];
         st <= S_DONE;
      end

   S_VICW:
      if (!app_en && !app_wdf_wren)
      begin
         vic_pend <= 1'b0;                       // both the command and the data were taken
         st       <= S_IDLE;
      end
      else
      begin
         if (app_en & app_rdy)
            app_en <= 1'b0;
         if (app_wdf_wren & app_wdf_rdy)
            app_wdf_wren <= 1'b0;
      end

   S_DONE:
   begin
      if (hold == 2'd0)
      begin
         if ({4'd0, lat} > lat_max)
            lat_max <= {4'd0, lat};
         if (lat > SLOW_THR)
            cnt_slow <= cnt_slow + 32'd1;
      end
      if (hold == ACK_HOLD - 1)
      begin
         hold <= 2'd0;
         st   <= S_IDLE;
      end
      else
         hold <= hold + 2'd1;
   end

   default:
      st <= S_IDLE;
   endcase
   end
end

endmodule
