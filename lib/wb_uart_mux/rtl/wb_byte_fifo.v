// SPDX-License-Identifier: MIT
//
// wb_byte_fifo - synchronous byte FIFO, 2**AW entries, first word fall through
//
// The caller must not write when full or read when empty.
//
module wb_byte_fifo #(
   parameter AW = 6
)(
   input          clk,
   input          rst,
   input  [7:0]   din,
   input          wr,
   output         full,
   output [7:0]   dout,
   input          rd,
   output         empty
);
reg [7:0]   mem [0:(2**AW)-1];
reg [AW:0]  wptr, rptr;

assign full  = ((wptr - rptr) == (2**AW));
assign empty = (wptr == rptr);
assign dout  = mem[rptr[AW-1:0]];

always @(posedge clk)
begin
   if (rst)
   begin
      wptr <= 0;
      rptr <= 0;
   end
   else
   begin
      if (wr)
      begin
         mem[wptr[AW-1:0]] <= din;
         wptr <= wptr + 1'b1;
      end
      if (rd)
         rptr <= rptr + 1'b1;
   end
end
endmodule
