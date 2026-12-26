// SPDX-License-Identifier: MIT
//
// Serial 8N1 receiver and transmitter, BIT_CLKS clocks per bit
//
module wb_ser_rx #(
   parameter BIT_CLKS = 8
)(
   input          clk,
   input          rst,
   input          rxd_i,
   output reg [7:0] data_o,
   output reg     valid_o,       // one clock pulse, data_o is valid
   output reg     ferr_o         // one clock pulse, stop bit was not high (byte dropped)
);
localparam CW = log2(BIT_CLKS);
reg [1:0]      sync = 2'b11;
reg [CW-1:0]   cnt;
reg [3:0]      bitn;
reg [7:0]      sh;
reg            busy;

always @(posedge clk)
begin
   sync    <= {sync[0], rxd_i};
   valid_o <= 1'b0;
   ferr_o  <= 1'b0;
   if (rst)
      busy <= 1'b0;
   else
      if (!busy)
      begin
         if (!sync[1])
         begin
            busy <= 1'b1;
            bitn <= 4'd0;
            cnt  <= (BIT_CLKS/2) - 1;       // to the middle of the start bit
         end
      end
      else
         if (cnt == 0)
         begin
            cnt <= BIT_CLKS - 1;
            if (bitn == 4'd0)
            begin
               if (sync[1]) busy <= 1'b0;   // glitch, not a start bit
               else bitn <= 4'd1;
            end
            else
               if (bitn < 4'd9)
               begin
                  sh   <= {sync[1], sh[7:1]};
                  bitn <= bitn + 1'b1;
               end
               else
               begin
                  busy <= 1'b0;
                  if (sync[1])
                  begin
                     data_o  <= sh;
                     valid_o <= 1'b1;
                  end
                  else
                     ferr_o <= 1'b1;
               end
         end
         else
            cnt <= cnt - 1'b1;
end

function integer log2(input integer value);
   for (log2=0; value>0; log2=log2+1)
      value = value >> 1;
endfunction
endmodule

module wb_ser_tx #(
   parameter BIT_CLKS = 8
)(
   input          clk,
   input          rst,
   input  [7:0]   data_i,
   input          start_i,       // takes the byte if not busy
   output reg     busy_o,
   output         txd_o
);
localparam CW = log2(BIT_CLKS);
reg [9:0]      sh = 10'h3ff;
reg [CW-1:0]   cnt;
reg [3:0]      n;

assign txd_o = sh[0];

always @(posedge clk)
begin
   if (rst)
   begin
      sh     <= 10'h3ff;
      busy_o <= 1'b0;
   end
   else
      if (!busy_o)
      begin
         if (start_i)
         begin
            sh     <= {1'b1, data_i, 1'b0};
            busy_o <= 1'b1;
            n      <= 4'd10;
            cnt    <= BIT_CLKS - 1;
         end
      end
      else
         if (cnt == 0)
         begin
            cnt <= BIT_CLKS - 1;
            sh  <= {1'b1, sh[9:1]};
            n   <= n - 1'b1;
            if (n == 4'd1) busy_o <= 1'b0;
         end
         else
            cnt <= cnt - 1'b1;
end

function integer log2(input integer value);
   for (log2=0; value>0; log2=log2+1)
      value = value >> 1;
endfunction
endmodule
