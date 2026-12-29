// SPDX-License-Identifier: MIT
//
// wb_sdsrv_tb - the frames of the host (docs/sdsrv.md) against wb_sdsrv + wb_sdio + the SD card model of ZipCPU/sdspi (mdl_sdio). The host side here does what
// tools/sdsrv.py does: card initialisation (CMD0, CMD8, ACMD41, CMD2, CMD3, CMD7), a block through WR_FIFO and CMD24, the same block back through CMD17 and RD_FIFO,
// then a CMD18 of two blocks, bad frames (checksum, timeout inside a frame), and the CPU side of wb_sdio in the same run (a register read through the bridge
// between the accesses of the second master). Ends with PASS or FAIL.
//
`timescale 1ns/1ps
module wb_sdsrv_tb;

localparam [31:0] SDIO_ERR = 32'h8000, SDIO_BUSY = 32'h0010_4800 | 32'h4000 | 32'h2000;
localparam [31:0] R1 = 32'h100, R2 = 32'h200, R1B = 32'h300, CMD = 32'h40, WRITE = 32'h400, MEM = 32'h800, ACK = 32'h0400_0000;
localparam [31:0] SECTOR_512B = 32'h0900_0000, CK_12MHZ = 32'h4;
localparam R_CMD = 0, R_ARG = 1, R_FIFOA = 2, R_FIFOB = 3, R_PHY = 4;

reg         clk = 0, rst = 1;
always #10 clk = ~clk;                        // 50 MHz
`ifdef TB_ASYNC                                   // the SD controller in its own, unrelated clock (wb_sdio ASYNC = 1): `SDHALF ns half period
localparam ASY = 1;
reg sdclk = 0;
initial #3 forever #(`SDHALF) sdclk = ~sdclk;
`else
localparam ASY = 0;
wire sdclk = clk;
`endif

// the stream of the channel
reg  [7:0]  rx_data = 0;
reg         rx_valid = 0;
wire        rx_ready;
wire [7:0]  tx_data;
wire        tx_valid;
wire        m_cyc, m_stb, m_we, m_stall, m_ack;
wire [3:0]  m_adr, m_sel;
wire [31:0] m_dato, m_dati;

// the CPU side of wb_sdio (one read through the bridge)
reg  [21:0] adr = 0;
reg         cyc = 0, stb = 0, we = 0;
wire [15:0] dat_o;
wire        ack;

wire        sd_clk;
tri1        sd_cmd;
tri1  [3:0] sd_dat;

wb_sdio #(.ADDR_W(22), .LGFIFO(10), .NUMIO(4), .ASYNC(ASY)) sdio
(
   .wb_clk_i(clk), .wb_rst_i(rst), .sdclk_i(sdclk), .wb_adr_i(adr), .wb_dat_i(16'h0), .wb_dat_o(dat_o),
   .wb_cyc_i(cyc), .wb_stb_i(stb), .wb_we_i(we), .wb_sel_i(2'b11), .wb_ack_o(ack),
   .sd_clk_o(sd_clk), .sd_cmd_io(sd_cmd), .sd_dat_io(sd_dat), .irq_o(), .init_i(1'b0),
   .m_cyc_i(m_cyc), .m_stb_i(m_stb), .m_we_i(m_we), .m_adr_i(m_adr), .m_dat_i(m_dato), .m_sel_i(m_sel),
   .m_stall_o(m_stall), .m_ack_o(m_ack), .m_dat_o(m_dati)
);

wb_sdsrv #(.CLK_HZ(50000000)) dut
(
   .clk_i(clk), .rst_i(rst),
   .rx_data_i(rx_data), .rx_valid_i(rx_valid), .rx_ready_o(rx_ready),
   .tx_data_o(tx_data), .tx_valid_o(tx_valid), .tx_ready_i(1'b1),
   .m_cyc_o(m_cyc), .m_stb_o(m_stb), .m_we_o(m_we), .m_adr_o(m_adr), .m_dat_o(m_dato), .m_sel_o(m_sel),
   .m_stall_i(m_stall), .m_ack_i(m_ack), .m_dat_i(m_dati)
);

mdl_sdio #(.LGMEMSZ(16), .OPT_HIGH_CAPACITY(1'b0)) card (.sd_clk(sd_clk), .sd_cmd(sd_cmd), .sd_dat(sd_dat), .i_1p8v(1'b0));

integer errors = 0, frames = 0;

// ---- the host: send a frame, collect the response
reg [7:0] pl [0:255];                          // request payload
reg [7:0] rp [0:255];                          // response payload
reg [7:0] rst_st;
integer   rlen, got;
reg       got_frame;
reg [7:0] rxb [0:299];
integer   nrx = 0;

always @(posedge clk) if (tx_valid) begin rxb[nrx] = tx_data; nrx = nrx + 1; end

task sendbyte(input [7:0] b);
begin
   @(posedge clk); rx_data <= b; rx_valid <= 1;
   @(posedge clk); while (!rx_ready) @(posedge clk);
   rx_valid <= 0;
end
endtask

task send_frame(input [7:0] cmd, input integer len, input bad);
integer i; reg [7:0] s;
begin
   nrx = 0;
   sendbyte(8'h02); sendbyte(cmd); sendbyte(len[7:0]);
   s = cmd + len[7:0];
   for (i = 0; i < len; i = i + 1) begin sendbyte(pl[i]); s = s + pl[i]; end
   sendbyte((8'd0 - s) ^ (bad ? 8'h40 : 8'h00));
end
endtask

// request and wait for the response; rst_st, rlen, rp[] are set; cksum checked
task xfer(input [7:0] cmd, input integer len);
integer i, w; reg [7:0] s;
begin
   send_frame(cmd, len, 0);
   w = 0;
   while (nrx < 4 && w < 2000000) begin @(posedge clk); w = w + 1; end
   while (nrx < 3 + rxb[2] + 1 && w < 2000000) begin @(posedge clk); w = w + 1; end
   frames = frames + 1;
   if (w >= 2000000) begin $display("FAIL: no response to cmd %h len %0d (%0d bytes: %h %h %h %h) at %0t", cmd, len, nrx, rxb[0], rxb[1], rxb[2], rxb[3], $time); errors = errors + 1; rlen = -1; end
   else
   begin
      rlen = rxb[2]; rst_st = rxb[1];
      s = 0;
      for (i = 1; i < 3 + rlen + 1; i = i + 1) s = s + rxb[i];
      if (rxb[0] !== 8'h02 || s !== 8'h00) begin $display("FAIL: bad response frame to cmd %h: STX %h sum %h", cmd, rxb[0], s); errors = errors + 1; end
      for (i = 0; i < rlen; i = i + 1) rp[i] = rxb[3 + i];
      repeat (4) @(posedge clk);
   end
end
endtask

task wrreg(input [3:0] a, input [31:0] v);
begin
   pl[0] = a; pl[1] = v[7:0]; pl[2] = v[15:8]; pl[3] = v[23:16]; pl[4] = v[31:24];
   xfer(8'h02, 5);
   if (rst_st !== 8'h00 || rlen !== 0) begin $display("FAIL: WR_REG %0d: st %h len %0d", a, rst_st, rlen); errors = errors + 1; end
end
endtask

task rdreg(input [3:0] a, output [31:0] v);
begin
   pl[0] = a; xfer(8'h01, 1);
   if (rst_st !== 8'h00 || rlen !== 4) begin $display("FAIL: RD_REG %0d: st %h len %0d", a, rst_st, rlen); errors = errors + 1; v = 32'hx; end
   else v = {rp[3], rp[2], rp[1], rp[0]};
end
endtask

task wait_idle(output [31:0] st);
integer k;
begin
   st = SDIO_BUSY;
   for (k = 0; k < 4000 && (st & SDIO_BUSY) != 0; k = k + 1) rdreg(R_CMD, st);
   if ((st & SDIO_BUSY) != 0) begin $display("FAIL: timeout, CMD = %h", st); errors = errors + 1; end
end
endtask

task command(input [31:0] c, input [31:0] arg, output [31:0] st, output [31:0] rsp);
begin
   wrreg(R_ARG, arg);
   wrreg(R_CMD, c);
   wait_idle(st);
   rdreg(R_ARG, rsp);
end
endtask

// words of the FIFO: n <= 63
reg [31:0] blk [0:255];                        // two blocks
reg [31:0] got32;
integer    nw, base, j;

task fifo_write(input [3:0] a, input integer first, input integer n);
integer i;
begin
   pl[0] = a;
   for (i = 0; i < n; i = i + 1) begin
      pl[1 + 4*i] = blk[first + i][31:24]; pl[2 + 4*i] = blk[first + i][23:16]; pl[3 + 4*i] = blk[first + i][15:8]; pl[4 + 4*i] = blk[first + i][7:0];
   end
   xfer(8'h04, 1 + 4*n);
   if (rst_st !== 8'h00 || rlen !== 0) begin $display("FAIL: WR_FIFO: st %h len %0d", rst_st, rlen); errors = errors + 1; end
end
endtask

reg [31:0] rdb [0:255];
task fifo_read(input [3:0] a, input integer first, input integer n);
integer i;
begin
   pl[0] = a; pl[1] = n;
   xfer(8'h03, 2);
   if (rst_st !== 8'h00 || rlen !== 4*n) begin $display("FAIL: RD_FIFO: st %h len %0d (expected %0d)", rst_st, rlen, 4*n); errors = errors + 1; end
   else for (i = 0; i < n; i = i + 1) rdb[first + i] = {rp[4*i], rp[4*i+1], rp[4*i+2], rp[4*i+3]};
end
endtask

reg [31:0] st, rsp, v, rca;
reg [15:0] cpu16;
integer i, tries;

initial begin
   $dumpfile("wb_sdsrv_tb.vcd");
   $dumpvars(0, wb_sdsrv_tb);
   repeat (10) @(posedge clk);
   rst <= 0;
   repeat (10) @(posedge clk);

   // ID
   xfer(8'h7F, 0);
   if (rst_st !== 0 || rlen !== 5 || rp[0] !== "S" || rp[1] !== "D" || rp[2] !== "S" || rp[3] !== "1" || rp[4] !== 8'd1) begin $display("FAIL: ID %0d %h", rlen, rst_st); errors = errors + 1; end
   // an unknown command, a bad register number, bad lengths
   xfer(8'h55, 0);
   if (rst_st !== 8'h01) begin $display("FAIL: unknown cmd st %h", rst_st); errors = errors + 1; end
   pl[0] = 16; xfer(8'h01, 1);
   if (rst_st !== 8'h02) begin $display("FAIL: reg 16 st %h", rst_st); errors = errors + 1; end
   pl[0] = 2; pl[1] = 0; xfer(8'h03, 2);
   if (rst_st !== 8'h01) begin $display("FAIL: RD_FIFO n = 0 st %h", rst_st); errors = errors + 1; end
   pl[0] = 2; pl[1] = 0; pl[2] = 0; xfer(8'h04, 3);
   if (rst_st !== 8'h01) begin $display("FAIL: WR_FIFO len 3 st %h", rst_st); errors = errors + 1; end

   // ARG is a plain 32-bit register
   wrreg(R_ARG, 32'h1234_5678);
   rdreg(R_ARG, v);
   if (v !== 32'h1234_5678) begin $display("FAIL: ARG readback %h", v); errors = errors + 1; end

   // a bad checksum gets no answer and changes nothing; the next good frame works
   pl[0] = R_ARG; pl[1] = 8'hEE; pl[2] = 8'hEE; pl[3] = 8'hEE; pl[4] = 8'hEE;
   send_frame(8'h02, 5, 1);
   repeat (2000) @(posedge clk);
   if (nrx !== 0) begin $display("FAIL: an answer to a frame with a bad checksum"); errors = errors + 1; end
   rdreg(R_ARG, v);
   if (v !== 32'h1234_5678) begin $display("FAIL: the frame with a bad checksum wrote ARG = %h", v); errors = errors + 1; end
   // a frame that stops (STX, cmd, len and nothing) times out after 4 ms and the next frame is understood
   sendbyte(8'h02); sendbyte(8'h02); sendbyte(8'd5); sendbyte(R_ARG);
   repeat (260000) @(posedge clk);
   rdreg(R_ARG, v);
   if (v !== 32'h1234_5678) begin $display("FAIL: after the timeout ARG = %h", v); errors = errors + 1; end

   // the CPU side: a read of the ARG register through the bridge works between the accesses of the second master
   @(posedge clk); adr <= R_ARG * 4; we <= 0; cyc <= 1; stb <= 1;
   @(posedge clk); while (!ack) @(posedge clk);
   cpu16 = dat_o; stb <= 0; cyc <= 0;
   if (cpu16 !== 16'h5678) begin $display("FAIL: the CPU read of ARG = %h", cpu16); errors = errors + 1; end

   wrreg(R_PHY, SECTOR_512B | 32'h3000 | CK_12MHZ);
   command(CMD | SDIO_ERR, 0, st, rsp);                                                  // CMD0
   command((CMD | R1 | SDIO_ERR) + 8, 32'h1AA, st, rsp);                                 // CMD8
   if (st & SDIO_ERR || rsp[11:0] !== 12'h1AA) begin $display("FAIL: CMD8 %h %h", st, rsp); errors = errors + 1; end
   rsp = 0;
   for (tries = 0; tries < 400 && !rsp[31]; tries = tries + 1) begin
      command((CMD | R1 | SDIO_ERR) + 55, 0, st, rsp);
      command((CMD | R1 | SDIO_ERR) + 41, 32'h00FF_8000, st, rsp);
   end
   $display("ACMD41: OCR %h after %0d tries", rsp, tries);
   if (!rsp[31]) begin $display("FAIL: the card did not become ready"); errors = errors + 1; end
   command((CMD | R2 | SDIO_ERR) + 2, 0, st, rsp);                                       // CMD2
   fifo_read(R_FIFOA, 0, 4);
   $display("CID %h %h %h %h", rdb[0], rdb[1], rdb[2], rdb[3]);
   command((CMD | R1 | SDIO_ERR) + 3, 0, st, rsp);                                       // CMD3
   rca = {16'h0, rsp[31:16]};
   command((CMD | R1B | SDIO_ERR) + 7, rca << 16, st, rsp);                              // CMD7
   if (st & SDIO_ERR) begin $display("FAIL: CMD7 %h", st); errors = errors + 1; end

   // a block through WR_FIFO (63 + 63 + 2 words) and CMD24 at the byte address 0, two blocks: the second at 512
   for (i = 0; i < 256; i = i + 1) blk[i] = {8'hA5 + i[7:0], i[7:0] ^ 8'h3C, i[7:0] * 8'd3, 8'h11 + i[7:0]};
   for (j = 0; j < 2; j = j + 1) begin
      wrreg(R_CMD, 32'h80);                                                              // clear the FIFO pointer
      fifo_write(R_FIFOA, j*128, 63); fifo_write(R_FIFOA, j*128 + 63, 63); fifo_write(R_FIFOA, j*128 + 126, 2);
      command((CMD | R1 | SDIO_ERR | ACK | WRITE | MEM) + 24, j * 512, st, rsp);
      if (st & (SDIO_ERR | 32'h0040_0000)) begin $display("FAIL: CMD24 block %0d: %h", j, st); errors = errors + 1; end
   end
   // read block 0 back through RD_FIFO
   wrreg(R_CMD, 32'h80);
   command((CMD | R1 | SDIO_ERR | MEM) + 17, 32'h0, st, rsp);
   if (st & (SDIO_ERR | 32'h0040_0000)) begin $display("FAIL: CMD17: %h", st); errors = errors + 1; end
   fifo_read(R_FIFOA, 0, 63); fifo_read(R_FIFOA, 63, 63); fifo_read(R_FIFOA, 126, 2);
   for (i = 0; i < 128; i = i + 1) if (rdb[i] !== blk[i]) begin
      if (errors < 10) $display("FAIL: block 0 word %0d = %h, expected %h", i, rdb[i], blk[i]);
      errors = errors + 1;
   end
   // block 1 through CMD17 at 512 and the FIFOB read (the second FIFO)
   command((CMD | R1 | SDIO_ERR | MEM | 32'h1000) + 17, 32'd512, st, rsp);
   if (st & (SDIO_ERR | 32'h0040_0000)) begin $display("FAIL: CMD17 block 1: %h", st); errors = errors + 1; end
   fifo_read(R_FIFOB, 128, 63); fifo_read(R_FIFOB, 191, 63); fifo_read(R_FIFOB, 254, 2);
   for (i = 128; i < 256; i = i + 1) if (rdb[i] !== blk[i]) begin
      if (errors < 10) $display("FAIL: block 1 word %0d = %h, expected %h", i, rdb[i], blk[i]);
      errors = errors + 1;
   end

   $display("%0d frames, %0d errors", frames, errors);
   if (errors == 0) $display("PASS"); else $display("FAIL");
   $finish;
end

initial begin
   #4000000000;
   $display("FAIL: simulation timeout");
   $finish;
end
endmodule
