//
// wb_pc11r - PC11 high-speed paper tape reader, byte stream side
//
// Registers (wb_adr_i[1]):  0 PRS (177550)   1 PRB (177552)
//   PRS: [11] busy   [7] done   [6] interrupt enable (stored, no interrupt is raised yet)
//        [0] reader enable, write only: writing 1 starts a read (ignored while busy), clears done
//        [15] error is always 0 (the reader is always ready)
//   PRB: [7:0] the byte read, reading it clears done
//
// Pull protocol on the stream side (lossless, no flow control needed on the link):
//   the host never sends a byte nobody asked for. When software starts a read and no byte is
//   waiting, the device sends ONE request token (req_*, the byte REQ_BYTE) and the host answers
//   with one byte (rx_*). A byte that is already waiting is used without a token. If the host has
//   no more tape it just does not answer and the reader stays busy, like a reader without tape.
//
// The PDP-11 bootstrap loader (tools/boot_loader.py) uses `INC @PRS`, `TSTB @PRS`, `MOVB PRB`.
//
module wb_pc11r #(
   parameter REQ_BYTE = 8'h01          // request token
)(
   input                wb_clk_i,   // system clock
   input                wb_rst_i,   // peripheral reset
                                    //
   input  [2:0]         wb_adr_i,   //
   input  [15:0]        wb_dat_i,   //
   output reg [15:0]    wb_dat_o,   //
   input                wb_cyc_i,   //
   input                wb_we_i,    //
   input                wb_stb_i,   //
   output reg           wb_ack_o,   //
                                    //
   output [7:0]         req_data_o, // request token to the host
   output               req_valid_o,//
   input                req_ready_i,//
                                    //
   input  [7:0]         rx_data_i,  // tape byte from the host
   input                rx_valid_i, //
   output               rx_ready_o  //
);
reg        busy, done, ie, need_req;
reg [7:0]  prb;

wire       is_prb = wb_adr_i[1];
wire       wstb   = wb_cyc_i & wb_stb_i &  wb_we_i &  wb_ack_o;
wire       rstb   = wb_cyc_i & wb_stb_i & ~wb_we_i & ~wb_ack_o;
wire       start  = wstb & ~is_prb & wb_dat_i[0] & ~busy;
wire       take   = busy & rx_valid_i;

assign rx_ready_o  = busy;
assign req_valid_o = busy & need_req & ~rx_valid_i;
assign req_data_o  = REQ_BYTE;

wire [15:0] prs = {4'b0000, busy, 3'b000, done, ie, 6'b000000};

always @(posedge wb_clk_i)
   wb_ack_o <= wb_cyc_i & wb_stb_i & ~wb_ack_o;

always @(posedge wb_clk_i or posedge wb_rst_i)
begin
   if (wb_rst_i)
      wb_dat_o <= 16'h0000;
   else
      if (rstb)
         wb_dat_o <= is_prb ? {8'h00, prb} : prs;
end

always @(posedge wb_clk_i or posedge wb_rst_i)
begin
   if (wb_rst_i)
   begin
      busy     <= 1'b0;
      done     <= 1'b0;
      ie       <= 1'b0;
      need_req <= 1'b0;
      prb      <= 8'h00;
   end
   else
   begin
      if (wstb & ~is_prb)
         ie <= wb_dat_i[6];

      if (start)
      begin
         busy     <= 1'b1;
         done     <= 1'b0;
         need_req <= 1'b1;
      end
      else
         if (take)
         begin
            prb      <= rx_data_i;
            busy     <= 1'b0;
            done     <= 1'b1;
            need_req <= 1'b0;
         end
         else
         begin
            if (req_valid_o & req_ready_i)
               need_req <= 1'b0;
            if (rstb & is_prb)
               done <= 1'b0;
         end
   end
end
endmodule
