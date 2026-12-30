// SPDX-License-Identifier: MIT
//
// wb_sdio_tb - the 16-bit bridge against the SD card model of ZipCPU/sdspi (mdl_sdio, flag sdio_models of yshestakov:ip:sdio)
//
// Does what a PDP-11 driver does: 16-bit accesses (low half first), SD initialisation of an SDSC card (CMD0, CMD8, ACMD41, CMD2, CMD3, CMD7),
// writes a block of 512 bytes through FIFOA (CMD24), reads it back (CMD17) and compares. Ends with PASS or FAIL.
// With CSR = 1 it checks the control and status word (register 15: INT, IE, the pulse irq_o, init_i, no interference with a FIFO read).
//
`timescale 1ns/1ps
module wb_sdio_tb;

localparam [31:0] SDIO_ERR = 32'h8000, SDIO_BUSY = 32'h0010_4800 | 32'h4000 | 32'h2000;   // CARDBUSY | MEM | CMDBUSY | DMA
localparam [31:0] R1 = 32'h100, R2 = 32'h200, R1B = 32'h300, CMD = 32'h40, WRITE = 32'h400, MEM = 32'h800, ACK = 32'h0400_0000;
localparam [31:0] SECTOR_512B = 32'h0900_0000, CK_12MHZ = 32'h4;
localparam R_CMD = 0, R_ARG = 1, R_FIFOA = 2, R_FIFOB = 3, R_PHY = 4;

localparam R_FIFOAS = 10, R_FIFOBS = 11;           // BSWAP = 1: FIFOA, FIFOB with the byte order of the PDP-11
localparam R_CSR = 15;
reg         clk = 0, rst = 1, init = 0;
integer     irqs = 0;                              // pulses of irq_o
integer     err1 = 0, err0 = 0;                     // commands that ended with ERR set / clear (the CSR bit 5 must equal bit 15 of the CMD word)
reg  [15:0] csrv;
wire        irq;
reg  [21:0] adr = 0;
reg  [15:0] dat_i = 0;
wire [15:0] dat_o;
reg         cyc = 0, stb = 0, we = 0;
reg   [1:0] sel = 2'b11;
wire        ack;

wire        sd_clk;
tri1        sd_cmd;
tri1  [3:0] sd_dat;

always #10 clk = ~clk;                        // 50 MHz
`ifdef TB_ASYNC                                   // the SD controller in its own, unrelated clock (wb_sdio ASYNC = 1): `SDHALF ns half period
localparam ASY = 1;
reg sdclk = 0;
initial #3 forever #(`SDHALF) sdclk = ~sdclk;
`else
localparam ASY = 0;
wire sdclk = clk;
`endif

wb_sdio #(.ADDR_W(22), .LGFIFO(10), .NUMIO(4), .BSWAP(1), .CSR(1), .ASYNC(ASY)) dut
(
   .wb_clk_i(clk), .wb_rst_i(rst), .sdclk_i(sdclk), .wb_adr_i(adr), .wb_dat_i(dat_i), .wb_dat_o(dat_o),
   .wb_cyc_i(cyc), .wb_stb_i(stb), .wb_we_i(we), .wb_sel_i(sel), .wb_ack_o(ack),
   .sd_clk_o(sd_clk), .sd_cmd_io(sd_cmd), .sd_dat_io(sd_dat), .irq_o(irq), .init_i(init),
   .m_cyc_i(1'b0), .m_stb_i(1'b0), .m_we_i(1'b0), .m_adr_i(4'h0), .m_dat_i(32'h0), .m_sel_i(4'h0), .m_stall_o(), .m_ack_o(), .m_dat_o()
);

always @(posedge clk) if (irq === 1'b1) irqs = irqs + 1;

mdl_sdio #(.LGMEMSZ(16), .OPT_HIGH_CAPACITY(1'b0)) card (.sd_clk(sd_clk), .sd_cmd(sd_cmd), .sd_dat(sd_dat), .i_1p8v(1'b0));

integer errors = 0;
integer accesses = 0;

task wr16(input [21:0] a, input [15:0] d, input [1:0] s);
begin
   @(posedge clk); adr <= a; dat_i <= d; sel <= s; we <= 1; cyc <= 1; stb <= 1;
   @(posedge clk); while (!ack) @(posedge clk);
   stb <= 0; cyc <= 0; we <= 0; accesses = accesses + 1;
end
endtask

task rd16(input [21:0] a, output [15:0] d);
begin
   @(posedge clk); adr <= a; we <= 0; sel <= 2'b11; cyc <= 1; stb <= 1;
   @(posedge clk); while (!ack) @(posedge clk);
   d = dat_o; stb <= 0; cyc <= 0; accesses = accesses + 1;
end
endtask

task wr32(input integer n, input [31:0] v);        // low half, then high half
begin
   wr16(n * 4,     v[15:0],  2'b11);
   wr16(n * 4 + 2, v[31:16], 2'b11);
end
endtask

task rd32(input integer n, output [31:0] v);       // low half, then high half
reg [15:0] lo, hi;
begin
   rd16(n * 4,     lo);
   rd16(n * 4 + 2, hi);
   v = {hi, lo};
end
endtask

task wait_idle(output [31:0] st);
integer k;
begin
   st = SDIO_BUSY;
   for (k = 0; k < 4000 && (st & SDIO_BUSY) != 0; k = k + 1) begin repeat (100) @(posedge clk); rd32(R_CMD, st); end
   if ((st & SDIO_BUSY) != 0) begin $display("FAIL: timeout, CMD = %h", st); errors = errors + 1; end
end
endtask

// The ERR bit (15) in a command word also clears a latched error: the controller refuses commands while one is pending (the R3 reply of ACMD41 has no CRC and
// always latches one), so every command carries it, as in sw/emmcdrv.c.
// send a command, wait, return the card's reply (ARG) and the command word
task command(input [31:0] c, input [31:0] arg, output [31:0] st, output [31:0] rsp);
begin
   wr32(R_ARG, arg);
   wr32(R_CMD, c);
   wait_idle(st);
   rd16(R_CSR * 4, csrv);                                  // ERR of the CSR is the level of bit 15 of the CMD word
   if (csrv[5] !== st[15] || (csrv & 16'h1F) !== 0) begin $display("FAIL: CSR %h, CMD %h (ERR bit 5 must equal bit 15, bits 4..0 read 0)", csrv, st); errors = errors + 1; end
   if (st[15]) err1 = err1 + 1; else err0 = err0 + 1;
   rd32(R_ARG, rsp);
end
endtask

reg [31:0] st, rsp, v, rca;
reg [31:0] buffer [0:127];
reg [31:0] buf0 [0:127];
reg [31:0] buf1 [0:127];
reg [15:0] pw [0:255];                             // the words of the PDP-11 for the FIFOAS tests
reg [15:0] lo16, hi16;
reg [31:0] exp32;
integer i, tries;

initial begin
   $dumpfile("wb_sdio_tb.vcd");
   $dumpvars(0, wb_sdio_tb);
   repeat (10) @(posedge clk);
   rst <= 0;
   repeat (10) @(posedge clk);

   // the CSR after the reset: INT = 0, IE = 0; the high word reads 0
   rd16(R_CSR * 4, v[15:0]);
   if (v[15:0] !== 16'h0000) begin $display("FAIL: CSR after reset %h", v[15:0]); errors = errors + 1; end
   // the bridge: ARG is a plain 32-bit register
   wr32(R_ARG, 32'h1234_5678);
   rd32(R_ARG, v);
   if (v !== 32'h1234_5678) begin $display("FAIL: ARG readback %h", v); errors = errors + 1; end
   // a lone write of the high half changes only the upper 16 bits
   wr16(R_ARG * 4 + 2, 16'hCAFE, 2'b11);
   rd32(R_ARG, v);
   if (v !== 32'hCAFE_5678) begin $display("FAIL: lone high write, ARG = %h", v); errors = errors + 1; end

   // an access to the CSR between the low and the high half of a 32-bit read does not disturb the read (the high half comes from the latch of the low read);
   // a CSR write between the two halves of a 32-bit write does not disturb the write either
   wr32(R_ARG, 32'hA5A5_5A5A);
   rd16(R_ARG * 4, v[15:0]);
   rd16(R_CSR * 4, st[15:0]);
   rd16(R_ARG * 4 + 2, v[31:16]);
   if (v !== 32'hA5A5_5A5A) begin $display("FAIL: a CSR read between the halves changed the read: %h", v); errors = errors + 1; end
   wr16(R_ARG * 4,     16'h1111, 2'b11);
   wr16(R_CSR * 4,     16'h0000, 2'b01);
   wr16(R_ARG * 4 + 2, 16'h2222, 2'b11);
   rd32(R_ARG, v);
   if (v !== 32'h2222_1111) begin $display("FAIL: a CSR write between the halves changed the write: %h", v); errors = errors + 1; end

   wr32(R_PHY, SECTOR_512B | 32'h3000 | CK_12MHZ);   // push-pull CMD and DAT, as sdtest.s does
   rd32(R_PHY, v);
   $display("PHY = %h", v);

   command(CMD | SDIO_ERR, 0, st, rsp);                                  // CMD0
   if (st & SDIO_ERR) begin $display("FAIL: CMD0 %h", st); errors = errors + 1; end
   // CSR: CMD0 ended, the controller gave a pulse: INT is set, IE is 0, so irq_o stayed low
   rd16(R_CSR * 4, v[15:0]);
   $display("CSR after CMD0: %h, irq pulses %0d", v[15:0], irqs);
   if (v[15:0] !== 16'h0080) begin $display("FAIL: CSR after CMD0 %h (INT without IE expected)", v[15:0]); errors = errors + 1; end
   if (irqs !== 0) begin $display("FAIL: irq_o with IE = 0 (%0d pulses)", irqs); errors = errors + 1; end
   // the high word of the slot is 0 and a write to it changes nothing; a write of the high byte only (sel 10) does not reach IE
   rd16(R_CSR * 4 + 2, v[15:0]);
   if (v[15:0] !== 16'h0000) begin $display("FAIL: CSR high word %h", v[15:0]); errors = errors + 1; end
   wr16(R_CSR * 4 + 2, 16'h00C0, 2'b11);
   wr16(R_CSR * 4,     16'h00C0, 2'b10);
   rd16(R_CSR * 4, v[15:0]);
   if (v[15:0] !== 16'h0080) begin $display("FAIL: CSR changed by a write that must be ignored: %h", v[15:0]); errors = errors + 1; end
   // IE while INT is pending: a pulse at once, INT stays set until cleared (write 80 only clears; 40 alone sets IE and leaves INT)
   wr16(R_CSR * 4, 16'h0040, 2'b01);
   repeat (4) @(posedge clk);
   rd16(R_CSR * 4, v[15:0]);
   if (v[15:0] !== 16'h00C0 || irqs !== 1) begin $display("FAIL: IE with INT pending: CSR %h, %0d pulses (0 0C0, 1 expected)", v[15:0], irqs); errors = errors + 1; end
   repeat (20) @(posedge clk);
   if (irqs !== 1) begin $display("FAIL: irq_o is not a single pulse (%0d)", irqs); errors = errors + 1; end
   // write 1 to INT clears it, IE stays
   wr16(R_CSR * 4, 16'h00C0, 2'b01);
   rd16(R_CSR * 4, v[15:0]);
   if (v[15:0] !== 16'h0040) begin $display("FAIL: INT not cleared: CSR %h", v[15:0]); errors = errors + 1; end
   // the ISR of SD.SYS reads the CSR, an event of the other kind arrives, then the ISR clears the bits it read: the level (INT | CPINT) & IE does not fall,
   // so there is no rising edge, and the event would be stranded (f11 with the SD controller in the CPU clock). A write that leaves the level high pulses again.
   begin : strand
      integer p0;
      wr16(R_CSR * 4, 16'h00C0, 2'b01);                    // IE = 1, INT = 0 (a clear of the INT of the step above)
      p0 = irqs;
      @(negedge clk); dut.csr_int = 1'b1;                  // an event of the first kind: INT (the pulse is the one the ISR is serving)
      repeat (4) @(posedge clk);
      @(negedge clk); dut.csr_cp = 1'b1;                   // the second event arrives after the ISR read the CSR
      repeat (2) @(posedge clk);
      if (irqs - p0 !== 1) begin $display("FAIL: strand: %0d pulses before the clear (1 expected)", irqs - p0); errors = errors + 1; end
      p0 = irqs;
      wr16(R_CSR * 4, 16'h0080 | 16'h0040, 2'b01);         // the ISR clears INT, which it read
      repeat (6) @(posedge clk);
      rd16(R_CSR * 4, v[15:0]);
      $display("strand: CSR %h, %0d pulses since", v[15:0], irqs - p0);
      if (v[15:0] !== 16'h0050) begin $display("FAIL: strand: CSR %h (0050: CPINT and IE) expected", v[15:0]); errors = errors + 1; end
      if (irqs - p0 !== 1) begin $display("FAIL: strand: the write that leaves CPINT pending gave %0d pulses (1 expected)", irqs - p0); errors = errors + 1; end
      wr16(R_CSR * 4, 16'h0050, 2'b01);                    // clear CPINT
      repeat (6) @(posedge clk);
      rd16(R_CSR * 4, v[15:0]);
      if (v[15:0] !== 16'h0040 || irqs - p0 !== 1) begin $display("FAIL: strand: after the clear CSR %h, %0d pulses (0040, 1 expected)", v[15:0], irqs - p0); errors = errors + 1; end
   end
   // a command with IE = 1: one pulse at the end of the command
   command((CMD | R1 | SDIO_ERR) + 8, 32'h1AA, st, rsp);                 // CMD8
   repeat (20) @(posedge clk);
   rd16(R_CSR * 4, v[15:0]);
   $display("CSR after CMD8: %h, irq pulses %0d", v[15:0], irqs);
   if (v[15:0] !== 16'h00C0 || irqs < 2) begin $display("FAIL: CMD8 with IE = 1: CSR %h, %0d pulses", v[15:0], irqs); errors = errors + 1; end
   // the CSR is inside the bridge: the INIT clears IE and INT
   @(posedge clk); init <= 1; @(posedge clk); init <= 0; @(posedge clk);
   rd16(R_CSR * 4, v[15:0]);
   if (v[15:0] !== 16'h0000) begin $display("FAIL: CSR after INIT %h", v[15:0]); errors = errors + 1; end
   $display("CMD8: cmd %h reply %h", st, rsp);
   if (st & SDIO_ERR || rsp[11:0] !== 12'h1AA) begin $display("FAIL: CMD8"); errors = errors + 1; end
   rsp = 0;
   for (tries = 0; tries < 400 && !rsp[31]; tries = tries + 1) begin       // ACMD41 until the card is ready
      command((CMD | R1 | SDIO_ERR) + 55, 0, st, rsp);
      command((CMD | R1 | SDIO_ERR) + 41, 32'h00FF_8000, st, rsp);
   end
   $display("ACMD41: cmd %h OCR %h after %0d tries", st, rsp, tries);
   if (!rsp[31]) begin $display("FAIL: the card did not become ready"); errors = errors + 1; end
   // ERR is read only: a write that tries to clear it (bit 5 = 0, and bit 5 = 1 too) changes nothing; only the CMD word clears it
   if (!st[15]) begin $display("FAIL: no ERR after ACMD41 (the R1 form of ACMD41 latches one): the read-only test cannot run, CMD %h", st); errors = errors + 1; end
   else begin
      wr16(R_CSR * 4, 16'h0000, 2'b01);
      rd16(R_CSR * 4, v[15:0]);
      if (v[5] !== 1'b1) begin $display("FAIL: a CSR write cleared ERR: %h", v[15:0]); errors = errors + 1; end
      wr16(R_CSR * 4, 16'h0020, 2'b11);
      rd16(R_CSR * 4, v[15:0]);
      if (v[5] !== 1'b1 || v[6] !== 1'b0) begin $display("FAIL: a CSR write changed ERR or IE: %h", v[15:0]); errors = errors + 1; end
   end

   command((CMD | R2 | SDIO_ERR) + 2, 0, st, rsp);                       // CMD2: the CID in FIFOA
   $display("CMD2: cmd %h", st);
   for (i = 0; i < 4; i = i + 1) begin rd32(R_FIFOA, v); $display("  CID word %0d = %h", i, v); end
   command((CMD | R1 | SDIO_ERR) + 3, 0, st, rsp);                       // CMD3
   rca = {16'h0, rsp[31:16]};
   $display("CMD3: RCA = %h", rca);
   command((CMD | R1B | SDIO_ERR) + 7, rca << 16, st, rsp);                          // CMD7
   if (st & SDIO_ERR) begin $display("FAIL: CMD7 %h", st); errors = errors + 1; end

   // write a block
   for (i = 0; i < 128; i = i + 1) begin buffer[i] = {16'hA500 + i[15:0], 16'h0000 | (i[15:0] * 16'h0101) ^ 16'h5AA5}; buf0[i] = buffer[i]; wr32(R_FIFOA, buffer[i]); end
   command((CMD | R1 | SDIO_ERR | ACK | WRITE | MEM) + 24, 32'h0000_0000, st, rsp);   // CMD24, byte address 0
   $display("CMD24: cmd %h reply %h", st, rsp);
   if (st & (SDIO_ERR | 32'h0040_0000)) begin $display("FAIL: CMD24"); errors = errors + 1; end

   // clear the FIFO with zeroes, so that the read-back cannot be the old content
   wr32(R_CMD, 32'h80);
   for (i = 0; i < 128; i = i + 1) wr32(R_FIFOA, 32'h0);
   wr32(R_CMD, 32'h80);

   // read it back
   command((CMD | R1 | SDIO_ERR | MEM) + 17, 32'h0000_0000, st, rsp);                  // CMD17
   $display("CMD17: cmd %h reply %h", st, rsp);
   if (st & (SDIO_ERR | 32'h0040_0000)) begin $display("FAIL: CMD17"); errors = errors + 1; end
   for (i = 0; i < 128; i = i + 1) begin
      rd32(R_FIFOA, v);
      if (v !== buffer[i]) begin
         if (errors < 10) $display("FAIL: word %0d = %h, expected %h", i, v, buffer[i]);
         errors = errors + 1;
      end
   end

   // 4-bit mode: ACMD6 (the bus width 4) and the width field of the PHY register (bits 11:10 = 01), then the same block again
   command((CMD | R1 | SDIO_ERR) + 55, rca << 16, st, rsp);
   command((CMD | R1 | SDIO_ERR) + 6, 32'h2, st, rsp);                          // ACMD6, argument 2: 4 bits
   $display("ACMD6: cmd %h reply %h", st, rsp);
   if (st & SDIO_ERR) begin $display("FAIL: ACMD6"); errors = errors + 1; end
   wr32(R_PHY, SECTOR_512B | 32'h3000 | 32'h0400 | CK_12MHZ);
   repeat (200) @(posedge clk);
   rd32(R_PHY, v);
   $display("PHY (4 bits) = %h", v);
   if (v[11:10] !== 2'b01) begin $display("FAIL: the PHY register shows the width %b", v[11:10]); errors = errors + 1; end
   wr32(R_CMD, 32'h80);
   for (i = 0; i < 128; i = i + 1) wr32(R_FIFOA, 32'h0);
   wr32(R_CMD, 32'h80);
   command((CMD | R1 | SDIO_ERR | MEM) + 17, 32'h0000_0000, st, rsp);                  // CMD17 on four lines
   $display("CMD17 (4 bits): cmd %h reply %h", st, rsp);
   if (st & (SDIO_ERR | 32'h0040_0000)) begin $display("FAIL: CMD17 (4 bits)"); errors = errors + 1; end
   for (i = 0; i < 128; i = i + 1) begin
      rd32(R_FIFOA, v);
      if (v !== buffer[i]) begin
         if (errors < 10) $display("FAIL: 4-bit word %0d = %h, expected %h", i, v, buffer[i]);
         errors = errors + 1;
      end
   end
   // a block written on four lines (CMD24) and read back on four lines
   for (i = 0; i < 128; i = i + 1) begin buffer[i] = {16'h5A00 + i[15:0], 16'hC3C3 ^ (i[15:0] * 16'h0111)}; buf1[i] = buffer[i]; wr32(R_FIFOA, buffer[i]); end
   command((CMD | R1 | SDIO_ERR | ACK | WRITE | MEM) + 24, 32'h0000_0200, st, rsp);   // block 1
   $display("CMD24 (4 bits): cmd %h reply %h", st, rsp);
   if (st & (SDIO_ERR | 32'h0040_0000)) begin $display("FAIL: CMD24 (4 bits)"); errors = errors + 1; end
   wr32(R_CMD, 32'h80);
   for (i = 0; i < 128; i = i + 1) wr32(R_FIFOA, 32'h0);
   wr32(R_CMD, 32'h80);
   command((CMD | R1 | SDIO_ERR | MEM) + 17, 32'h0000_0200, st, rsp);
   if (st & (SDIO_ERR | 32'h0040_0000)) begin $display("FAIL: CMD17 block 1 (4 bits)"); errors = errors + 1; end
   for (i = 0; i < 128; i = i + 1) begin
      rd32(R_FIFOA, v);
      if (v !== buffer[i]) begin
         if (errors < 10) $display("FAIL: 4-bit block 1 word %0d = %h, expected %h", i, v, buffer[i]);
         errors = errors + 1;
      end
   end

   // BSWAP: FIFOAS (register 10) takes and gives the words of the PDP-11 in memory order. Write a block of 256 words through FIFOAS, read it with CMD17 through the plain FIFOA
   // (the bytes come out in the order of the card: the first byte in bits 31:24) and through FIFOAS again (the words as written)
   for (i = 0; i < 256; i = i + 1) pw[i] = (16'h1000 + i[15:0] * 16'h0301) ^ 16'hA55A;
   wr32(R_CMD, 32'h80);
   for (i = 0; i < 128; i = i + 1) begin wr16(R_FIFOAS * 4, pw[2*i], 2'b11); wr16(R_FIFOAS * 4 + 2, pw[2*i+1], 2'b11); end
   command((CMD | R1 | SDIO_ERR | ACK | WRITE | MEM) + 24, 32'h0000_0400, st, rsp);   // block 2
   if (st & (SDIO_ERR | 32'h0040_0000)) begin $display("FAIL: CMD24 block 2 (FIFOAS)"); errors = errors + 1; end
   wr32(R_CMD, 32'h80);
   for (i = 0; i < 128; i = i + 1) wr32(R_FIFOA, 32'h0);
   wr32(R_CMD, 32'h80);
   command((CMD | R1 | SDIO_ERR | MEM) + 17, 32'h0000_0400, st, rsp);
   if (st & (SDIO_ERR | 32'h0040_0000)) begin $display("FAIL: CMD17 block 2 (FIFOAS)"); errors = errors + 1; end
   for (i = 0; i < 128; i = i + 1) begin
      rd32(R_FIFOA, v);
      exp32 = {pw[2*i][7:0], pw[2*i][15:8], pw[2*i+1][7:0], pw[2*i+1][15:8]};
      if (v !== exp32) begin if (errors < 10) $display("FAIL: FIFOAS write, FIFOA word %0d = %h, expected %h", i, v, exp32); errors = errors + 1; end
   end
   wr32(R_CMD, 32'h80);
   for (i = 0; i < 128; i = i + 1) wr32(R_FIFOA, 32'h0);
   wr32(R_CMD, 32'h80);
   command((CMD | R1 | SDIO_ERR | MEM) + 17, 32'h0000_0400, st, rsp);
   for (i = 0; i < 128; i = i + 1) begin
      rd16(R_FIFOAS * 4, lo16);                                       // low half first: the first word of the pair
      rd16(R_FIFOAS * 4 + 2, hi16);
      if (lo16 !== pw[2*i] || hi16 !== pw[2*i+1]) begin
         if (errors < 10) $display("FAIL: FIFOAS read, words %0d, %0d = %h %h, expected %h %h", 2*i, 2*i+1, lo16, hi16, pw[2*i], pw[2*i+1]);
         errors = errors + 1;
      end
   end
   // FIFOAS and FIFOA address the same FIFO: the blocks 0 and 1 written earlier through FIFOA read back swapped through FIFOAS
   command((CMD | R1 | SDIO_ERR | MEM) + 17, 32'h0000_0200, st, rsp);                  // block 1: buffer / buf1, four lines
   for (i = 0; i < 128; i = i + 1) begin
      rd16(R_FIFOAS * 4, lo16);
      rd16(R_FIFOAS * 4 + 2, hi16);
      exp32 = {buf1[i][7:0], buf1[i][15:8], buf1[i][23:16], buf1[i][31:24]};
      if ({hi16, lo16} !== exp32) begin if (errors < 10) $display("FAIL: FIFOAS read of block 1, word %0d = %h %h, expected %h", i, hi16, lo16, exp32); errors = errors + 1; end
   end
   // the byte selects are reversed with the data: a byte of the low half (sel 01) is the first byte of the word, the high byte of the high half (sel 10) the last one
   wr32(R_CMD, 32'h80);
   for (i = 0; i < 128; i = i + 1) wr32(R_FIFOA, 32'h0);
   wr32(R_CMD, 32'h80);
   wr16(R_FIFOAS * 4,     16'h12AB, 2'b01);  wr16(R_FIFOAS * 4 + 2, 16'hCD34, 2'b10);      // only the bytes AB (first) and CD (fourth)
   wr16(R_FIFOAS * 4,     16'h56EF, 2'b10);  wr16(R_FIFOAS * 4 + 2, 16'h9A78, 2'b01);      // only the bytes 56 (second) and 78 (third)
   wr32(R_CMD, 32'h80);
   rd32(R_FIFOA, v);
   if (v !== 32'hAB00_00CD) begin $display("FAIL: byte selects of FIFOAS, word 0 = %h, expected AB0000CD", v); errors = errors + 1; end
   rd32(R_FIFOA, v);
   if (v !== 32'h0056_7800) begin $display("FAIL: byte selects of FIFOAS, word 1 = %h, expected 00567800", v); errors = errors + 1; end
   // FIFOBS (register 11) is FIFOB with the byte order of the PDP-11: block 0 and block 1 by CMD18, block 1 (the second FIFO) through FIFOBS
   wr32(R_PHY, SECTOR_512B | 32'h3000 | 32'h0400 | 32'h8000 | CK_12MHZ);
   repeat (200) @(posedge clk);
   command((CMD | R1 | SDIO_ERR | MEM) + 18, 32'h0000_0000, st, rsp);
   wr32(R_CMD, MEM | 32'h1000);                                                          // the next block into FIFOB
   for (i = 0; i < 128; i = i + 1) rd32(R_FIFOA, v);                                      // block 0 out of FIFOA (as readmulti does)
   wait_idle(st);
   wr32(R_ARG, 0);
   wr32(R_CMD, (CMD | R1B | SDIO_ERR) + 12);
   for (i = 0; i < 128; i = i + 1) begin
      rd16(R_FIFOBS * 4, lo16);
      rd16(R_FIFOBS * 4 + 2, hi16);
      exp32 = {buf1[i][7:0], buf1[i][15:8], buf1[i][23:16], buf1[i][31:24]};
      if ({hi16, lo16} !== exp32) begin if (errors < 10) $display("FAIL: FIFOBS read of block 1, word %0d = %h %h, expected %h", i, hi16, lo16, exp32); errors = errors + 1; end
   end
   wait_idle(st);
   // the latency of the bridge for one FIFO read, strobe to ack, in clocks (two 16 bit accesses make one 32 bit read of the controller)
   wr32(R_CMD, 32'h80);
   command((CMD | R1 | SDIO_ERR | MEM) + 17, 32'h0000_0400, st, rsp);
   begin : lat
      integer t0, t1, t2;
      @(posedge clk); adr <= R_FIFOAS * 4; we <= 0; sel <= 2'b11; cyc <= 1; stb <= 1; t0 = 0;
      @(posedge clk); while (!ack) begin @(posedge clk); t0 = t0 + 1; end
      stb <= 0; cyc <= 0;
      @(posedge clk); adr <= R_FIFOAS * 4 + 2; cyc <= 1; stb <= 1; t1 = 0;
      @(posedge clk); while (!ack) begin @(posedge clk); t1 = t1 + 1; end
      stb <= 0; cyc <= 0;
      $display("bridge latency: low half read (the 32 bit read of the controller) %0d clocks to the ack, high half %0d", t0 + 1, t1 + 1);
   end

   // the registers 12 .. 14 stay unused and read 0; a read of FIFOAS does not disturb the CSR latch sequence: low, CSR, high
   rd16(12 * 4, v[15:0]);
   if (v[15:0] !== 16'h0000) begin $display("FAIL: register 12 reads %h", v[15:0]); errors = errors + 1; end
   command((CMD | R1 | SDIO_ERR | MEM) + 17, 32'h0000_0400, st, rsp);
   rd16(R_FIFOAS * 4, lo16);
   rd16(R_CSR * 4, v[15:0]);
   rd16(R_FIFOAS * 4 + 2, hi16);
   if (lo16 !== pw[0] || hi16 !== pw[1]) begin $display("FAIL: a CSR read between the halves of FIFOAS: %h %h", lo16, hi16); errors = errors + 1; end

   // multi-block read (CMD18) of the blocks 0 and 1 on four lines, in the order of readmulti in lib/soc/tst/sdlib.s: the clock shutdown bit of the PHY register; CMD18; when block 0 has arrived the next
   // block is requested into FIFOB (a command without CMD, with MEM and the FIFO bit) and block 0 is read out of FIFOA; when block 1 has arrived CMD12 goes out and block 1 is read out of FIFOB.
   // The FIFO read pointer is shared by the two FIFOs: every one of these commands resets it, so the reads start at the word 0.
   wr32(R_PHY, SECTOR_512B | 32'h3000 | 32'h0400 | 32'h8000 | CK_12MHZ);
   repeat (200) @(posedge clk);
   command((CMD | R1 | SDIO_ERR | MEM) + 18, 32'h0000_0000, st, rsp);                  // CMD18, block 0 arrives in FIFOA
   $display("CMD18: cmd %h reply %h", st, rsp);
   if (st & (SDIO_ERR | 32'h0040_0000)) begin $display("FAIL: CMD18"); errors = errors + 1; end
   wr32(R_CMD, MEM | 32'h1000);                                                          // the next block into FIFOB
   for (i = 0; i < 128; i = i + 1) begin
      rd32(R_FIFOA, v);
      if (v !== buf0[i]) begin if (errors < 10) $display("FAIL: CMD18 block 0 word %0d = %h, expected %h", i, v, buf0[i]); errors = errors + 1; end
   end
   wait_idle(st);                                                                        // block 1 has arrived
   wr32(R_ARG, 0);
   wr32(R_CMD, (CMD | R1B | SDIO_ERR) + 12);                                            // CMD12 before the last block is read out
   for (i = 0; i < 128; i = i + 1) begin
      rd32(R_FIFOB, v);
      if (v !== buf1[i]) begin if (errors < 10) $display("FAIL: CMD18 block 1 word %0d = %h, expected %h", i, v, buf1[i]); errors = errors + 1; end
   end
   wait_idle(st);
   $display("CMD12: cmd %h", st);
   if (st & SDIO_ERR) begin $display("FAIL: CMD12"); errors = errors + 1; end

   $display("CSR ERR checked after %0d commands: %0d with ERR set, %0d clear", err1 + err0, err1, err0);
   if (err1 == 0 || err0 == 0) begin $display("FAIL: the ERR check is vacuous (both levels must occur)"); errors = errors + 1; end
   $display("%0d bridge accesses, %0d errors", accesses, errors);
   if (errors == 0) $display("PASS"); else $display("FAIL");
   $finish;
end

initial begin
   #200_000_000;
   $display("FAIL: simulation timeout");
   $finish;
end
endmodule
