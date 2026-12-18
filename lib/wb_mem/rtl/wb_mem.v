//
// wb_mem - generic Wishbone block RAM (inferred), 2**ADDR_WIDTH 16-bit words
//
// Port of wbc_mem_generic from cpu11 (xen/lib/fusesoc). Read data are registered,
// the write is acknowledged at once, the read after two clocks. The content is
// loaded from the MEMF file ($readmemh, 16-bit hex words), zero if the file is
// not found or MEMF is empty. Boards with vendor RAM primitives may replace
// this module with an own one having the same ports.
//
// Define WB_MEM_BYTE_LANES (FuseSoC parameter of wb_mem.core) for Quartus II 13.0, see below.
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
`ifdef WB_MEM_BYTE_LANES
// Byte lanes as two byte-wide arrays. Quartus II 13.0 infers a block RAM with byte enables only in this style; with
// a byte write as a part-select of one 16-bit array (the default code below) it builds the whole RAM from logic
// elements and registers (131000 of them for 16 KB). Same ports, same timing, same content as the default code.
// The image is read into a 16-bit array first and split, so the same MEMF file can be used. The loops run 2**ADDR_WIDTH
// times: Quartus needs VERILOG_CONSTANT_LOOP_LIMIT above that (boards/de0/syn/de0_quartus.tcl).
reg [7:0]   ram_l [0:(2**ADDR_WIDTH)-1];
reg [7:0]   ram_h [0:(2**ADDR_WIDTH)-1];
reg [15:0]  init  [0:(2**ADDR_WIDTH)-1];
reg [1:0]   ack;
integer     i;
wire [ADDR_WIDTH-1:0] a = wb_adr_i[ADDR_WIDTH:1];

initial
begin
   for (i = 0; i < 2**ADDR_WIDTH; i = i + 1)
      init[i] = 16'h0000;
   $readmemh(MEMF, init, 0, 2**ADDR_WIDTH-1);
   for (i = 0; i < 2**ADDR_WIDTH; i = i + 1)
   begin
      ram_l[i] = init[i][7:0];
      ram_h[i] = init[i][15:8];
   end
end

always @(posedge wb_clk_i)
begin
   if (wb_cyc_i & wb_stb_i)
   begin
      if (wb_we_i & wb_sel_i[0]) ram_l[a] <= wb_dat_i[7:0];
      if (wb_we_i & wb_sel_i[1]) ram_h[a] <= wb_dat_i[15:8];
      wb_dat_o <= {ram_h[a], ram_l[a]};
   end
   ack[0] <= wb_cyc_i & wb_stb_i;
   ack[1] <= wb_cyc_i & ack[0];
end
`else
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

`endif

assign wb_ack_o = wb_cyc_i & wb_stb_i & (ack[1] | wb_we_i);
endmodule
