//
// wb_mem - generic Wishbone block RAM (inferred), 2**ADDR_WIDTH 16-bit words
//
// Port of wbc_mem_generic from cpu11 (xen/lib/fusesoc). Read data are registered,
// the write is acknowledged at once, the read after two clocks. The content is
// loaded from the MEMF file ($readmemh, 16-bit hex words), zero if the file is
// not found or MEMF is empty. Boards with vendor RAM primitives may replace
// this module with an own one having the same ports.
//
module wb_mem #(
   parameter ADDR_W     = 22,        // bus address width (bytes)
   parameter ADDR_WIDTH = 13,        // RAM address width (words)
   parameter MEMF       = "test.mem" // memory image file
)(
   input                wb_clk_i,
   input  [ADDR_W-1:0]  wb_adr_i,
   input  [15:0]        wb_dat_i,
   output reg [15:0]    wb_dat_o,
   input                wb_cyc_i,
   input                wb_we_i,
   input  [1:0]         wb_sel_i,
   input                wb_stb_i,
   output               wb_ack_o
);
reg [15:0]  ram [0:(2**ADDR_WIDTH)-1];
reg [1:0]   ack;
integer     i;

initial
begin
   for (i = 0; i < 2**ADDR_WIDTH; i = i + 1)
      ram[i] = 16'h0000;
   $readmemh(MEMF, ram, 0, 2**ADDR_WIDTH-1);
end

always @(posedge wb_clk_i)
begin
   if (wb_cyc_i & wb_stb_i)
   begin
      if (wb_we_i)
      begin
         if (wb_sel_i[0]) ram[wb_adr_i[ADDR_WIDTH:1]][7:0]  <= wb_dat_i[7:0];
         if (wb_sel_i[1]) ram[wb_adr_i[ADDR_WIDTH:1]][15:8] <= wb_dat_i[15:8];
      end
      wb_dat_o <= ram[wb_adr_i[ADDR_WIDTH:1]];
   end
   ack[0] <= wb_cyc_i & wb_stb_i;
   ack[1] <= wb_cyc_i & ack[0];
end

assign wb_ack_o = wb_cyc_i & wb_stb_i & (ack[1] | wb_we_i);
endmodule
