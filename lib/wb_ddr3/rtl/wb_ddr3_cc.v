// SPDX-License-Identifier: MIT
//
// wb_ddr3_cc - wb_ddr3 with the cache in the clock of the SoC (wb_clk_i): the Wishbone slave, the cache arrays, the lookup and the
// statistics run in wb_clk_i, which may be any clock (not related to ui_clk by a ratio); only whole lines cross into the clock of the
// MIG user interface (ui_clk_i): a miss is one request {victim line and address, if the replaced line is dirty; address of the line to read},
// the answer is the 128-bit line.
//
// The crossing is a toggle handshake, one request at a time (as lib/wb_sdio/rtl/wb_sdio_cdc.v): the request registers of the cache side
// are written before the request toggle changes and held until the answer toggle is seen; the line register of the ui_clk side is written
// before the answer toggle. The toggles go through two ASYNC_REG flops. The paths of the data between the clocks are only bounded
// (set_max_delay -datapath_only, boards/qa7/syn/qa7_ddr3_cdc.xdc), there is no check against the edges of the two clocks.
//
// The ui_clk side takes the request when it sees the toggle: writes the victim (command and data taken by the MIG), reads the line,
// latches it, toggles the answer. The read follows the write of the victim in the MIG, so a read of a line that was a victim before is
// ordered after it. Unlike wb_ddr3 the write of the victim is not parked behind the answer: the miss waits for it (the MIG takes a write
// in a few clocks, it does not wait for the DRAM).
//
// A hit is acknowledged 3 clocks (of wb_clk_i) after the strobe, one clock long (no ACK_HOLD). lat_max and cnt_slow are in clocks of wb_clk_i.
// The reset of the cache side (wb_rst_i) does not touch the toggles: the first request after it waits until the ui_clk side has answered
// the one that was running.
//
module wb_ddr3_cc #(
   parameter ADDR_W        = 22,        // bus address width (bytes)
   parameter CACHE_AW      = 9,         // log2 of the number of lines (9: 512 lines = 8 KB)
   parameter PRELOAD_LINES = 0,         // lines taken from MEMF (<= 2**CACHE_AW)
   parameter SLOW_THR      = 62,        // an access that takes more clocks (of wb_clk_i) than this, capture to acknowledge, is counted as slow
   parameter IMG_WIDE      = 0,         // see wb_ddr3
   parameter MEMF          = ""         // image
)(
   input                wb_clk_i,        // the clock of the SoC
   input                wb_rst_i,        // synchronous to wb_clk_i, active high; not the reset of the MIG
   input  [ADDR_W-1:0]  wb_adr_i,
   input  [15:0]        wb_dat_i,
   output [15:0]        wb_dat_o,
   input                wb_cyc_i,
   input                wb_we_i,
   input  [1:0]         wb_sel_i,
   input                wb_stb_i,
   output               wb_ack_o,

   // MIG user interface, ui_clk_i
   input                ui_clk_i,
   input                ui_rst_i,        // ui_clk_sync_rst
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

   // statistics (since the reset of the FPGA), wb_clk_i
   output reg [31:0]    cnt_hit,
   output reg [31:0]    cnt_miss,
   output reg [31:0]    cnt_evict,
   output reg [15:0]    lat_max,         // the longest access, clocks of wb_clk_i from the capture to the acknowledge
   output reg [31:0]    cnt_slow
);

localparam LINES = 1 << CACHE_AW;
localparam TAG_W = ADDR_W - 4 - CACHE_AW;
localparam IDX_L = 4;
localparam IDX_H = 4 + CACHE_AW - 1;

localparam [2:0] S_IDLE   = 3'd0,    // wait for a request
                 S_LOOK   = 3'd1,    // compare the tag, hit: answer, miss: send the request to the ui_clk side
                 S_WAIT   = 3'd2,    // wait for the line, answer from it, write it into the arrays
                 S_DONE   = 3'd4;    // acknowledge

reg [2:0]         st;

// ---- the crossing: toggles, flags and the request / answer registers (data held while the toggle is in flight) -------------
(* ASYNC_REG = "TRUE" *) reg [1:0] calib_s = 2'b00;      // wb_clk_i
(* ASYNC_REG = "TRUE" *) reg [1:0] ack_s   = 2'b00;      // the answer toggle in wb_clk_i
(* ASYNC_REG = "TRUE" *) reg [1:0] req_s   = 2'b00;      // the request toggle in ui_clk_i
reg               req_t = 1'b0;          // wb_clk_i: changes when a request is ready in rq_*
reg               ack_t = 1'b0;          // ui_clk_i: changes when fill_line is valid
reg               rq_vic;                // the request has a victim to write
reg  [27:0]       rq_vaddr;
reg  [127:0]      rq_vdata;
reg  [27:0]       rq_addr;               // the line to read
reg  [127:0]      fill_line;             // the line read

always @(posedge wb_clk_i)
begin
   calib_s <= {calib_s[0], init_calib_complete};
   ack_s   <= {ack_s[0], ack_t};
end

wire              busy = (req_t != ack_s[1]);     // a request is on its way (also after a reset of the cache side)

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

// ---- the cache arrays -------------------------------------------------------------------------------------------------
reg [127:0]       dram   [0:LINES-1];
reg [TAG_W-1:0]   tagram [0:LINES-1];
reg               vld    [0:LINES-1];
reg               dty    [0:LINES-1];

wire              rd_en  = (st == S_IDLE);
wire [CACHE_AW-1:0] rd_idx = wb_adr_i[IDX_H:IDX_L];

reg [TAG_W-1:0]   rd_tag;
reg               rd_v, rd_d;
reg  [127:0]      rd_line;

reg               wr_en;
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
      mrg[8*m +: 8] = mrg_be[m] ? (m % 2 ? lat_dat[15:8] : lat_dat[7:0]) : fill_line[8*m +: 8];

assign wb_dat_o     = dat_r;
assign wb_ack_o     = (st == S_DONE);
assign app_wdf_mask = 16'h0000;                  // all bytes are written
assign app_wdf_end  = app_wdf_wren;              // one beat per burst on the 4:1 interface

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
      st        <= S_IDLE;
      cnt_hit   <= 32'd0;
      cnt_miss  <= 32'd0;
      cnt_evict <= 32'd0;
      dat_r     <= 16'd0;
      lat       <= 12'd0;
      lat_max   <= 16'd0;
      cnt_slow  <= 32'd0;
   end
   else
   begin
   if (st != S_IDLE && lat != 12'hFFF)
      lat <= lat + 12'd1;
   case (st)
   S_IDLE:
      if (calib_s[1] & ~busy & wb_cyc_i & wb_stb_i)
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
         rq_vic   <= rd_v & rd_d;
         if (rd_v & rd_d)
            cnt_evict <= cnt_evict + 32'd1;
         rq_vaddr <= line_addr(rd_tag, lat_idx);
         rq_vdata <= rd_line;
         rq_addr  <= line_addr(lat_tag, lat_idx);
         req_t    <= ~req_t;                     // the registers above are held until the answer comes
         st       <= S_WAIT;
      end

   S_WAIT:
      if (!busy)
      begin
         // answer from the arrived line; the arrays get it (merged with a write) one clock later
         wr_en   <= 1'b1;
         wr_idx  <= lat_idx;
         wr_line <= lat_we ? mrg : fill_line;
         wr_be   <= 16'hFFFF;
         tagram[lat_idx] <= lat_tag;
         vld[lat_idx]    <= 1'b1;
         dty[lat_idx]    <= lat_we;
         if (!lat_we)
            dat_r <= fill_line[16*lat_wrd +: 16];
         st <= S_DONE;
      end

   S_DONE:
   begin
      if ({4'd0, lat} > lat_max)
         lat_max <= {4'd0, lat};
      if (lat > SLOW_THR)
         cnt_slow <= cnt_slow + 32'd1;
      st <= S_IDLE;
   end

   default:
      st <= S_IDLE;
   endcase
   end
end

// ---- the ui_clk side: the MIG user interface ------------------------------------------------------------------------------
localparam [2:0] U_IDLE = 3'd0,
                 U_VICW = 3'd1,      // the write of the victim is taken by the MIG
                 U_RDC  = 3'd2,      // the read command is taken
                 U_RDD  = 3'd3;      // the line arrives

reg [2:0] ust;

always @(posedge ui_clk_i)
   req_s <= {req_s[0], req_t};

always @(posedge ui_clk_i)
   if (ui_rst_i)
   begin
      ust          <= U_IDLE;
      app_en       <= 1'b0;
      app_wdf_wren <= 1'b0;
      app_cmd      <= 3'b000;
      app_addr     <= 28'd0;
      app_wdf_data <= 128'd0;
   end
   else
      case (ust)
      U_IDLE:
         if (init_calib_complete && req_s[1] != ack_t)
         begin
            if (rq_vic)
            begin
               app_addr     <= rq_vaddr;
               app_cmd      <= 3'b000;
               app_en       <= 1'b1;
               app_wdf_data <= rq_vdata;
               app_wdf_wren <= 1'b1;
               ust          <= U_VICW;
            end
            else
            begin
               app_addr <= rq_addr;
               app_cmd  <= 3'b001;
               app_en   <= 1'b1;
               ust      <= U_RDC;
            end
         end

      U_VICW:
         if (!app_en && !app_wdf_wren)
         begin
            app_addr <= rq_addr;                // both the command and the data were taken: read the line
            app_cmd  <= 3'b001;
            app_en   <= 1'b1;
            ust      <= U_RDC;
         end
         else
         begin
            if (app_en & app_rdy)
               app_en <= 1'b0;
            if (app_wdf_wren & app_wdf_rdy)
               app_wdf_wren <= 1'b0;
         end

      U_RDC:
         if (app_en & app_rdy)
         begin
            app_en <= 1'b0;
            ust    <= U_RDD;
         end

      U_RDD:
         if (app_rd_data_valid)
         begin
            fill_line <= app_rd_data;
            ack_t     <= ~ack_t;                // fill_line is written one clock before the toggle is seen
            ust       <= U_IDLE;
         end

      default:
         ust <= U_IDLE;
      endcase

endmodule
