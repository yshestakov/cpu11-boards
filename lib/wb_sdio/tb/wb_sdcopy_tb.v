// SPDX-License-Identifier: MIT
//
// wb_sdcopy_tb - the copy engine of wb_sdio (COPY = 1, docs/wb-sdcopy.md) against the SD card model of ZipCPU/sdspi (mdl_sdio)
//
// A memory model with random wait states sits on the master port cp_* behind a model of the arbiter of wb_soc (fixed priority for the CPU, the engine owns the bus
// from the clock after it asks until the ack, the grant is withdrawn for a random time while a "CPU cycle" is open). The test drives the registers as a PDP-11 driver
// would (16-bit accesses): initialises the card, writes three blocks through FIFOAS, reads them back with CMD17 / CMD18 and copies them with the engine.
// The expected memory image is the data written through FIFOAS (the byte order of the PDP-11), not a second read of the FIFO.
// Ends with PASS or FAIL; prints the counters that show the test is not vacuous. Mutations of the RTL that must be caught: wb_sdcopy_mut.sh.
//
`timescale 1ns/1ps
module wb_sdcopy_tb;

localparam [31:0] SDIO_ERR = 32'h8000, SDIO_BUSY = 32'h0010_4800 | 32'h4000 | 32'h2000;
localparam [31:0] R1 = 32'h100, R2 = 32'h200, R1B = 32'h300, CMD = 32'h40, WRITE = 32'h400, MEM = 32'h800, ACK = 32'h0400_0000;
localparam [31:0] SECTOR_512B = 32'h0900_0000, CK_12MHZ = 32'h4;
localparam R_CMD = 0, R_ARG = 1, R_FIFOA = 2, R_FIFOB = 3, R_PHY = 4, R_FIFOAS = 10, R_FIFOBS = 11, R_CPADR = 12, R_CPCNT = 13, R_CPCTL = 14, R_CSR = 15;
localparam [21:0] IOPAGE = 22'o17760000;

reg         clk = 0, rst = 1, init = 0;
integer     irqs = 0;
reg  [21:0] adr = 0;
reg  [15:0] dat_i = 0;
wire [15:0] dat_o;
reg         cyc = 0, stb = 0, we = 0;
reg   [1:0] sel = 2'b11;
wire        ack, irq;
wire        sd_clk;
tri1        sd_cmd;
tri1  [3:0] sd_dat;

// the master port of the engine
wire [21:0] cp_adr;
wire [15:0] cp_dat;
wire        cp_cyc, cp_stb, cp_we;
wire  [1:0] cp_sel;
wire        cp_ack;
reg         own = 0;                 // the arbiter gave the bus to the engine
reg         cpu_hold = 0;            // a CPU cycle is open: the engine is not given the bus
reg         mem_dead = 0;            // the memory never answers
integer     mem_wait_max = 0;        // random wait states of a write (0 .. max)
reg   [8:0] wleft = 0;
integer     seed = 32'h1234_5678;

always #10 clk = ~clk;
`ifdef TB_ASYNC                                   // the SD controller in its own, unrelated clock (wb_sdio ASYNC = 1): `SDHALF ns half period
localparam ASY = 1;
reg sdclk = 0;
initial #3 forever #(`SDHALF) sdclk = ~sdclk;
`else
localparam ASY = 0;
wire sdclk = clk;
`endif

wb_sdio #(.ADDR_W(22), .LGFIFO(10), .NUMIO(4), .BSWAP(1), .CSR(1), .COPY(1), .ASYNC(ASY)) dut
(
   .wb_clk_i(clk), .wb_rst_i(rst), .sdclk_i(sdclk), .wb_adr_i(adr), .wb_dat_i(dat_i), .wb_dat_o(dat_o),
   .wb_cyc_i(cyc), .wb_stb_i(stb), .wb_we_i(we), .wb_sel_i(sel), .wb_ack_o(ack),
   .sd_clk_o(sd_clk), .sd_cmd_io(sd_cmd), .sd_dat_io(sd_dat), .irq_o(irq), .init_i(init),
   .cp_adr_o(cp_adr), .cp_dat_o(cp_dat), .cp_cyc_o(cp_cyc), .cp_stb_o(cp_stb), .cp_we_o(cp_we), .cp_sel_o(cp_sel), .cp_ack_i(cp_ack), .cp_gnt_i(own),
   .m_cyc_i(1'b0), .m_stb_i(1'b0), .m_we_i(1'b0), .m_adr_i(4'h0), .m_dat_i(32'h0), .m_sel_i(4'h0), .m_stall_o(), .m_ack_o(), .m_dat_o()
);

always @(posedge clk) if (irq === 1'b1) irqs = irqs + 1;

mdl_sdio #(.LGMEMSZ(16), .OPT_HIGH_CAPACITY(1'b0)) card (.sd_clk(sd_clk), .sd_cmd(sd_cmd), .sd_dat(sd_dat), .i_1p8v(1'b0));

function integer rnd(input integer n);                  // 0 .. n-1, a fixed generator: the runs are reproducible
begin
   seed = seed * 1103515245 + 12345;
   rnd = ((seed >> 8) & 32'h00FF_FFFF) % n;
end
endfunction

//______________________________________________________________________________
// arbiter model (as in wb_soc, DMA = 1) and the memory
//
wire ack_p = own & cp_stb & (wleft == 0) & ~mem_dead;
assign cp_ack = ack_p;
always @(posedge clk)
begin
   if (rst) own <= 1'b0;
   else if (own) own <= ~ack_p & cp_cyc;
   else own <= cp_cyc & cp_stb & ~cpu_hold;
   if (!own) wleft <= (mem_wait_max == 0) ? 9'd0 : rnd(mem_wait_max + 1);
   else if (wleft != 0) wleft <= wleft - 9'd1;
end

reg  [15:0] mem [0:65535];                                 // word index = byte address [16:1]; addresses of 128 KB and more are only counted
integer     n_wr = 0, n_wr_hi = 0, n_gnt_clk = 0;
integer     bad_proto = 0;
reg  [21:0] last_adr = 0;
reg         first_wr = 1;
reg  [21:0] hold_adr;
reg  [15:0] hold_dat;
reg         hold_v = 0;
integer     k;
initial for (k = 0; k < 65536; k = k + 1) mem[k] = 16'hDEAD;

always @(posedge clk) if (!rst)
begin
   if (own) n_gnt_clk = n_gnt_clk + 1;
   // the engine must keep address and data stable until the ack
   if (hold_v && cp_cyc && !ack_p && (cp_adr !== hold_adr || cp_dat !== hold_dat)) begin $display("FAIL: cp_adr / cp_dat changed before the ack"); bad_proto = bad_proto + 1; end
   hold_v <= own & cp_cyc & ~ack_p;
   hold_adr <= cp_adr; hold_dat <= cp_dat;
   if (cp_cyc && !own && cp_ack) begin $display("FAIL: ack without grant"); bad_proto = bad_proto + 1; end
   if (cp_stb && !cp_cyc) begin $display("FAIL: stb without cyc"); bad_proto = bad_proto + 1; end
   if (ack_p)
   begin
      if (!cp_we || cp_sel !== 2'b11) begin $display("FAIL: the engine does a read or a partial write (we %b sel %b)", cp_we, cp_sel); bad_proto = bad_proto + 1; end
      if (cp_adr[0]) begin $display("FAIL: odd address %o", cp_adr); bad_proto = bad_proto + 1; end
      if (cp_adr >= IOPAGE) begin $display("FAIL: a write to the I/O page, %o", cp_adr); bad_proto = bad_proto + 1; end
      if (!first_wr && cp_adr !== last_adr + 22'd2) begin $display("FAIL: address %o after %o", cp_adr, last_adr); bad_proto = bad_proto + 1; end
      first_wr <= 0; last_adr <= cp_adr;
      n_wr = n_wr + 1;
      if (cp_adr < 22'h20000) mem[cp_adr[16:1]] <= cp_dat; else n_wr_hi = n_wr_hi + 1;
   end
end

//______________________________________________________________________________
// the CPU side
//
integer errors = 0;
integer accesses = 0;
integer maxlat = 0, n_slow = 0;                            // bridge latency during a copy
reg [15:0] csrv;

task wr16(input [21:0] a, input [15:0] d, input [1:0] s);
integer t;
begin
   @(posedge clk); adr <= a; dat_i <= d; sel <= s; we <= 1; cyc <= 1; stb <= 1; t = 0;
   @(posedge clk); while (!ack) begin @(posedge clk); t = t + 1; end
   stb <= 0; cyc <= 0; we <= 0; accesses = accesses + 1;
   if (dut.g_cp.est != 0) begin if (t > maxlat) maxlat = t; if (t > 3) n_slow = n_slow + 1; end
end
endtask

task rd16(input [21:0] a, output [15:0] d);
integer t;
begin
   @(posedge clk); adr <= a; we <= 0; sel <= 2'b11; cyc <= 1; stb <= 1; t = 0;
   @(posedge clk); while (!ack) begin @(posedge clk); t = t + 1; end
   d = dat_o; stb <= 0; cyc <= 0; accesses = accesses + 1;
   if (dut.g_cp.est != 0) begin if (t > maxlat) maxlat = t; if (t > 3) n_slow = n_slow + 1; end
end
endtask

task wr32(input integer n, input [31:0] v);
begin wr16(n * 4, v[15:0], 2'b11); wr16(n * 4 + 2, v[31:16], 2'b11); end
endtask

task rd32(input integer n, output [31:0] v);
reg [15:0] lo, hi;
begin rd16(n * 4, lo); rd16(n * 4 + 2, hi); v = {hi, lo}; end
endtask

task wait_idle(output [31:0] st);
integer kk;
begin
   st = SDIO_BUSY;
   for (kk = 0; kk < 4000 && (st & SDIO_BUSY) != 0; kk = kk + 1) begin repeat (100) @(posedge clk); rd32(R_CMD, st); end
   if ((st & SDIO_BUSY) != 0) begin $display("FAIL: timeout, CMD = %h", st); errors = errors + 1; end
end
endtask

task command(input [31:0] c, input [31:0] arg, output [31:0] st, output [31:0] rsp);
begin
   wr32(R_ARG, arg);
   wr32(R_CMD, c);
   wait_idle(st);
   rd32(R_ARG, rsp);
end
endtask

// the engine registers
task cp_setup(input [21:0] a, input integer cnt);
begin
   first_wr = 1;                                          // the next write starts a new address sequence
   wr16(R_CPADR * 4,     a[15:0], 2'b11);
   wr16(R_CPADR * 4 + 2, {10'h0, a[21:16]}, 2'b11);
   wr16(R_CPCNT * 4,     cnt[15:0], 2'b11);
end
endtask
task cp_go(input fifob);
begin wr16(R_CPCTL * 4, {14'h0, fifob, 1'b1}, 2'b01); end
endtask
task cp_wait(output [15:0] sta);                           // until BUSY falls (the CPU polls CPSTA, as a handler would)
integer kk;
begin
   sta = 16'h8000;
   for (kk = 0; kk < 20000 && sta[15]; kk = kk + 1) rd16(R_CPCTL * 4 + 2, sta);
   if (sta[15]) begin $display("FAIL: BUSY never fell"); errors = errors + 1; end
end
endtask
task cp_clear;                                             // DONE, ERR and CPINT
reg [15:0] x;
begin wr16(R_CPCTL * 4 + 2, 16'h6000, 2'b11); wr16(R_CSR * 4, 16'h0010, 2'b01); end
endtask

// the data
reg [15:0] pwb [0:767];                                    // three blocks of 256 words, as the PDP-11 sees them
integer    nblk = 0;
integer    loaded = -1;
reg [31:0] st, rsp, v, rca;
reg [15:0] sta;
integer i, j, n, tries, m;

task fill_mem(input [21:0] a, input integer words);        // sentinel
integer kk;
begin for (kk = 0; kk < words; kk = kk + 1) mem[(a >> 1) + kk] = 16'hDEAD; end
endtask

task load_block(input integer b);                          // CMD17 into FIFOA, pointer at 0
begin
   wr32(R_CMD, 32'h80);
   command((CMD | R1 | SDIO_ERR | MEM) + 17, b * 512, st, rsp);
   if (st & (SDIO_ERR | 32'h0040_0000)) begin $display("FAIL: CMD17 block %0d: %h", b, st); errors = errors + 1; end
   wr32(R_CMD, 32'h80);
   loaded = b;
end
endtask

// compare the memory with the block, words 0 .. 2*cnt - 1
task check_mem(input [21:0] a, input integer cnt, input integer b, input [319:0] what);
integer kk, bad;
begin
   bad = 0;
   for (kk = 0; kk < 2 * cnt && kk < 256; kk = kk + 1)
      if (mem[(a >> 1) + kk] !== pwb[b * 256 + kk]) begin
         if (bad < 4) $display("FAIL: %0s: word %0d at %o = %h, expected %h", what, kk, a + 2 * kk, mem[(a >> 1) + kk], pwb[b * 256 + kk]);
         bad = bad + 1;
      end
   if (mem[(a >> 1) - 1] !== 16'hDEAD && a != 0) begin $display("FAIL: %0s: the word before the buffer was written", what); bad = bad + 1; end
   if (cnt < 128 && mem[(a >> 1) + 2 * cnt] !== 16'hDEAD) begin $display("FAIL: %0s: the word after the buffer was written", what); bad = bad + 1; end
   errors = errors + (bad != 0);
end
endtask

integer w0;
task ff;                                                   // +ff: stop at the end of the first case that failed (the mutation runs)
begin
   if (errors != 0 && $test$plusargs("ff")) begin $display("FAIL (+ff): stopped after %0d errors", errors); $finish; end
end
endtask
reg [15:0] x16;
integer irq0, iter, ev0;
reg [21:0] a22;
integer cnt;
integer   hist [0:7];
integer   n_ioerr = 0, n_viol = 0, n_tmo = 0, n_rand = 0, n_init = 0;
integer   t_own0, t_tmo;

initial begin
   if ($test$plusargs("vcd")) begin $dumpfile("wb_sdcopy_tb.vcd"); $dumpvars(0, wb_sdcopy_tb); end
   repeat (10) @(posedge clk);
   rst <= 0;
   repeat (10) @(posedge clk);

   //_____ the card
   wr32(R_PHY, SECTOR_512B | 32'h3000 | CK_12MHZ);
   command(CMD | SDIO_ERR, 0, st, rsp);                                  // CMD0
   command((CMD | R1 | SDIO_ERR) + 8, 32'h1AA, st, rsp);                 // CMD8
   rsp = 0;
   for (tries = 0; tries < 400 && !rsp[31]; tries = tries + 1) begin
      command((CMD | R1 | SDIO_ERR) + 55, 0, st, rsp);
      command((CMD | R1 | SDIO_ERR) + 41, 32'h00FF_8000, st, rsp);
   end
   if (!rsp[31]) begin $display("FAIL: the card did not become ready"); errors = errors + 1; end
   command((CMD | R2 | SDIO_ERR) + 2, 0, st, rsp);
   command((CMD | R1 | SDIO_ERR) + 3, 0, st, rsp);
   rca = {16'h0, rsp[31:16]};
   command((CMD | R1B | SDIO_ERR) + 7, rca << 16, st, rsp);
   if (st & SDIO_ERR) begin $display("FAIL: CMD7 %h", st); errors = errors + 1; end

   // three blocks written through FIFOAS (the words of the PDP-11 in memory order)
   for (i = 0; i < 768; i = i + 1) pwb[i] = (16'h1000 + i[15:0] * 16'h0301) ^ 16'hA55A ^ (i[15:0] >> 3);
   for (j = 0; j < 3; j = j + 1) begin
      wr32(R_CMD, 32'h80);
      for (i = 0; i < 128; i = i + 1) begin wr16(R_FIFOAS * 4, pwb[j*256+2*i], 2'b11); wr16(R_FIFOAS * 4 + 2, pwb[j*256+2*i+1], 2'b11); end
      command((CMD | R1 | SDIO_ERR | ACK | WRITE | MEM) + 24, j * 512, st, rsp);
      if (st & (SDIO_ERR | 32'h0040_0000)) begin $display("FAIL: CMD24 block %0d", j); errors = errors + 1; end
   end

   // the registers after the reset
   rd16(R_CPCTL * 4 + 2, x16);  if (x16 !== 16'h0000) begin $display("FAIL: CPSTA after reset %h", x16); errors = errors + 1; end
   rd16(R_CSR * 4, x16);        if (x16[4] !== 1'b0) begin $display("FAIL: CPINT after reset"); errors = errors + 1; end

   //_____ 1. a sector from FIFOA, no wait states; CPINT, the request pulse, DONE, the address after the copy
   ff;
   $display("case 1: one sector, FIFOA");
   load_block(0);
   fill_mem(22'h1000 - 8, 128 * 2 + 16);
   wr16(R_CSR * 4, 16'h0080, 2'b01);                                     // INT of the CMD17 cleared, IE = 0
   wr16(R_CSR * 4, 16'h0040, 2'b01);                                     // IE
   repeat (6) @(posedge clk);
   irq0 = irqs; w0 = n_wr; first_wr = 1;
   cp_setup(22'h1000, 128);
   rd16(R_CPADR * 4, x16);  if (x16 !== 16'h1000) begin $display("FAIL: CPADRL readback %h", x16); errors = errors + 1; end
   cp_go(0);
   cp_wait(sta);
   repeat (4) @(posedge clk);
   if (sta[14:13] !== 2'b10) begin $display("FAIL: CPSTA %h, expected DONE without ERR", sta); errors = errors + 1; end
   if (n_wr - w0 !== 256) begin $display("FAIL: %0d writes, expected 256", n_wr - w0); errors = errors + 1; end
   check_mem(22'h1000, 128, 0, "case 1");
   rd16(R_CSR * 4, x16);
   if (x16[4] !== 1'b1 || x16[7] !== 1'b0) begin $display("FAIL: CSR %h after the copy: CPINT must be set and INT clear", x16); errors = errors + 1; end
   if (irqs - irq0 !== 1) begin $display("FAIL: %0d request pulses for one copy", irqs - irq0); errors = errors + 1; end
   rd16(R_CPADR * 4, x16);       if (x16 !== 16'h1200) begin $display("FAIL: CPADRL after the copy %h", x16); errors = errors + 1; end
   wr16(R_CSR * 4, 16'h0050, 2'b01);                                     // clear CPINT (write 1), IE stays
   rd16(R_CSR * 4, x16);         if (x16[4] !== 1'b0 || x16[6] !== 1'b1) begin $display("FAIL: CPINT not cleared by a write of 1: %h", x16); errors = errors + 1; end
   rd16(R_CPCTL * 4 + 2, sta);   if (sta[14] !== 1'b1) begin $display("FAIL: DONE cleared by the CSR write"); errors = errors + 1; end
   wr16(R_CPCTL * 4 + 2, 16'h4000, 2'b11);                               // write 1 clears DONE
   rd16(R_CPCTL * 4 + 2, sta);   if (sta[14] !== 1'b0) begin $display("FAIL: DONE not cleared"); errors = errors + 1; end

   //_____ 2. CMD18: FIFOA, then FIFOB, in the order of the handler (next command first, then GO; no command while BUSY)
   ff;
   $display("case 2: CMD18, FIFOA then FIFOB");
   wr32(R_PHY, SECTOR_512B | 32'h3000 | 32'h8000 | CK_12MHZ);            // the clock shutdown bit
   repeat (200) @(posedge clk);
   fill_mem(22'h2000 - 8, 1024);
   wr32(R_CMD, 32'h80);
   command((CMD | R1 | SDIO_ERR | MEM) + 18, 0, st, rsp);                // block 0 arrives in FIFOA
   wr32(R_CMD, MEM | 32'h1000);                                          // the next block into FIFOB
   cp_setup(22'h2000, 128); first_wr = 1; cp_go(0); cp_wait(sta);
   if (sta[14:13] !== 2'b10) begin $display("FAIL: case 2 FIFOA: CPSTA %h", sta); errors = errors + 1; end
   check_mem(22'h2000, 128, 0, "case 2 FIFOA");
   wait_idle(st);
   wr32(R_ARG, 0);
   wr32(R_CMD, (CMD | R1B | SDIO_ERR) + 12);                             // CMD12 (resets the read pointer)
   cp_setup(22'h2400, 128); first_wr = 1; cp_go(1); cp_wait(sta);
   if (sta[14:13] !== 2'b10) begin $display("FAIL: case 2 FIFOB: CPSTA %h", sta); errors = errors + 1; end
   check_mem(22'h2400, 128, 1, "case 2 FIFOB");
   wait_idle(st);
   wr32(R_PHY, SECTOR_512B | 32'h3000 | CK_12MHZ);
   repeat (200) @(posedge clk);
   cp_clear;

   //_____ 3. wait states of the memory and a CPU that holds the bus
   ff;
   $display("case 3: wait states, a busy CPU");
   for (m = 0; m < 6; m = m + 1) begin
      mem_wait_max = (m == 0) ? 0 : (m == 1) ? 1 : (m == 2) ? 3 : (m == 3) ? 20 : (m == 4) ? 70 : 9;
      load_block(m % 3);
      a22 = 22'h3000 + m * 22'h400;
      fill_mem(a22 - 8, 128 * 2 + 16); w0 = n_wr; first_wr = 1;
      cp_setup(a22, 128); cp_go(0);
      // the CPU: random cycles that withhold the bus
      while (dut.g_cp.est != 0) begin cpu_hold = 1; repeat (1 + rnd(12)) @(posedge clk); cpu_hold = 0; repeat (1 + rnd(6)) @(posedge clk); end
      cpu_hold = 0;
      cp_wait(sta);
      if (sta[14:13] !== 2'b10) begin $display("FAIL: case 3 (%0d): CPSTA %h", m, sta); errors = errors + 1; end
      if (n_wr - w0 !== 256) begin $display("FAIL: case 3 (%0d): %0d writes", m, n_wr - w0); errors = errors + 1; end
      check_mem(a22, 128, m % 3, "case 3");
      cp_clear;
   end
   mem_wait_max = 0;

   //_____ 4. counts: 1, 2, 255, 0 (= 256), 100 and the rest by the CPU through FIFOAS
   ff;
   $display("case 4: counts");
   for (m = 0; m < 5; m = m + 1) begin
      cnt = (m == 0) ? 1 : (m == 1) ? 2 : (m == 2) ? 255 : (m == 3) ? 0 : 100;
      load_block(1);
      a22 = 22'h6000;
      fill_mem(a22 - 8, 1024 + 16); w0 = n_wr; first_wr = 1;
      cp_setup(a22, cnt); cp_go(0); cp_wait(sta);
      if (sta[14:13] !== 2'b10) begin $display("FAIL: case 4 (%0d): CPSTA %h", cnt, sta); errors = errors + 1; end
      n = (cnt == 0) ? 256 : cnt;
      if (n_wr - w0 !== 2 * n) begin $display("FAIL: case 4 (count %0d): %0d writes, expected %0d", cnt, n_wr - w0, 2 * n); errors = errors + 1; end
      for (i = 0; i < 2 * n && i < 256; i = i + 1)
         if (mem[(a22 >> 1) + i] !== pwb[256 + i]) begin if (errors < 10) $display("FAIL: case 4 (count %0d): word %0d", cnt, i); errors = errors + 1; end
      if (n < 128 && mem[(a22 >> 1) + 2 * n] !== 16'hDEAD) begin $display("FAIL: case 4 (count %0d): written beyond the count", cnt); errors = errors + 1; end
      if (cnt == 100) begin                                              // the rest of the block by the CPU: the read pointer is where the engine left it
         for (i = 100; i < 128; i = i + 1) begin
            rd16(R_FIFOAS * 4, x16); if (x16 !== pwb[256 + 2*i])   begin $display("FAIL: case 4: CPU word %0d = %h", 2*i, x16);   errors = errors + 1; end
            rd16(R_FIFOAS * 4 + 2, x16); if (x16 !== pwb[256 + 2*i+1]) begin $display("FAIL: case 4: CPU word %0d = %h", 2*i+1, x16); errors = errors + 1; end
         end
      end
      rd16(R_CPADR * 4, x16);
      if (x16 !== (a22 + 4 * n) % 65536) begin $display("FAIL: case 4 (count %0d): CPADRL %h", cnt, x16); errors = errors + 1; end
      cp_clear;
   end

   //_____ 5. CPU traffic to the allowed registers during a copy: nothing is lost, the latency stays small
   ff;
   $display("case 5: CPU traffic during a copy");
   load_block(2);
   a22 = 22'h8000; fill_mem(a22 - 8, 128 * 2 + 16); first_wr = 1; maxlat = 0; n_slow = 0;
   cp_setup(a22, 128); cp_go(0);
   while (dut.g_cp.est != 0) begin
      case (rnd(5))
      0: begin rd16(R_CSR * 4, x16); if (x16[4]) begin end end
      1: begin rd16(R_CPCTL * 4 + 2, x16); end
      2: begin rd16(R_PHY * 4, x16); end
      3: begin rd16(R_CPADR * 4, x16); end
      4: begin wr16(R_ARG * 4, 16'h0000 + rnd(65536), 2'b11); end                     // ARG: a plain register
      endcase
   end
   cp_wait(sta);
   if (sta[14:13] !== 2'b10) begin $display("FAIL: case 5: CPSTA %h", sta); errors = errors + 1; end
   check_mem(a22, 128, 2, "case 5");
   $display("  CPU accesses during the copy: %0d slow (more than 3 clocks), the longest %0d clocks", n_slow, maxlat);
   // ASYNC = 1: every access of the controller crosses two clock domains (a few clocks of the slower one each way), a CPU access can wait for one engine access; the limit stays below the bus timeouts of the CPUs (vm2 51 clocks, f11 and am4 64)
   if (maxlat > (ASY ? 48 : 16)) begin $display("FAIL: a CPU access waited %0d clocks for the bridge (limit %0d)", maxlat, ASY ? 48 : 16); errors = errors + 1; end
   if (n_slow == 0) begin $display("FAIL: no CPU access met the engine: the traffic test is vacuous"); errors = errors + 1; end
   cp_clear;

   //_____ 5b. a CPU access to the controller that starts at every clock of the engine's cycle: the port is never used by both
   $display("case 5b: a controller access at every phase");
   load_block(0);
   rd32(R_PHY, v);                                                       // the reference
   for (m = 0; m < 40; m = m + 1) begin
      wr32(R_CMD, 32'h80);
      a22 = 22'h9000; fill_mem(a22 - 8, 128 * 2 + 16); first_wr = 1;
      cp_setup(a22, 128); cp_go(0);
      repeat (m) @(posedge clk);
      rd16(R_PHY * 4, x16);
      if (x16 !== v[15:0]) begin $display("FAIL: case 5b (phase %0d): a read of PHY returned %h, expected %h", m, x16, v[15:0]); errors = errors + 1; end
      cp_wait(sta);
      if (sta[14:13] !== 2'b10) begin $display("FAIL: case 5b (phase %0d): CPSTA %h", m, sta); errors = errors + 1; end
      check_mem(a22, 128, 0, "case 5b");
      cp_clear;
   end

   //_____ 5c. DONE of the last copy is cleared by the next GO
   $display("case 5c: DONE cleared by GO");
   load_block(0); mem_wait_max = 10;
   cp_setup(22'h9000, 128); cp_go(0); cp_wait(sta);                      // DONE stays set (not cleared)
   if (sta[14] !== 1'b1) begin $display("FAIL: case 5c: DONE not set after a copy"); errors = errors + 1; end
   wr32(R_CMD, 32'h80); cp_setup(22'h9000, 128); cp_go(0);
   rd16(R_CPCTL * 4 + 2, sta);
   if (sta[15:13] !== 3'b100) begin $display("FAIL: case 5c: CPSTA %h after the second GO (BUSY only expected)", sta); errors = errors + 1; end
   cp_wait(sta); cp_clear; mem_wait_max = 0;

   //_____ 6. the rules: GO while BUSY, CMD and FIFO accesses while BUSY, the address register while BUSY, the I/O page
   ff;
   $display("case 6: errors of the program");
   load_block(0);
   a22 = 22'hA000; fill_mem(a22 - 8, 128 * 2 + 16); first_wr = 1;
   mem_wait_max = 6;                                                     // a longer copy, so that the accesses fall into it
   cp_setup(a22, 128); cp_go(0);
   wr16(R_CPCTL * 4, 16'h0001, 2'b01);                                   // GO again
   rd16(R_CPCTL * 4 + 2, sta);
   if (sta[13] !== 1'b1 || sta[15] !== 1'b1) begin $display("FAIL: GO while BUSY: CPSTA %h (ERR and BUSY expected)", sta); errors = errors + 1; end else n_viol = n_viol + 1;
   wr16(R_CPADR * 4, 16'h0000, 2'b11);                                   // the address register while BUSY: ignored
   rd16(R_CPADR * 4, x16);
   if (x16 === 16'h0000) begin $display("FAIL: the address was changed while BUSY"); errors = errors + 1; end
   cp_wait(sta);
   check_mem(a22, 128, 0, "case 6: the first copy must complete undisturbed");
   cp_clear;
   rd16(R_CPCTL * 4 + 2, sta); if (sta[13] !== 1'b0) begin $display("FAIL: ERR not cleared by a write of 1: %h", sta); errors = errors + 1; end
   // a CMD write, then a read of FIFOA, FIFOB, FIFOAS, FIFOBS while BUSY: each sets ERR
   for (m = 0; m < 5; m = m + 1) begin
      load_block(0);
      mem_wait_max = 10;
      cp_setup(22'hA000, 128); cp_go(0);
      case (m)
      0: wr16(R_CMD * 4 + 2, 16'h0000, 2'b11);
      1: rd16(R_FIFOA * 4, x16);
      2: rd16(R_FIFOB * 4, x16);
      3: rd16(R_FIFOAS * 4, x16);
      4: rd16(R_FIFOBS * 4, x16);
      endcase
      rd16(R_CPCTL * 4 + 2, sta);
      if (sta[13] !== 1'b1) begin $display("FAIL: case 6.%0d: ERR not set by the access during BUSY (CPSTA %h)", m, sta); errors = errors + 1; end else n_viol = n_viol + 1;
      rd16(R_CSR * 4, x16);
      if (sta[15] !== 1'b1 || x16[4] !== 1'b1) begin $display("FAIL: case 6.%0d: CPINT %b / BUSY %b while the error is the only event", m, x16[4], sta[15]); errors = errors + 1; end
      cp_wait(sta); cp_clear;
   end
   // reads of the high half of FIFOA are not a pointer move: no error
   load_block(0); cp_setup(22'hA000, 128); cp_go(0);
   rd16(R_FIFOA * 4 + 2, x16);
   rd16(R_CPCTL * 4 + 2, sta);
   if (sta[13] === 1'b1) begin $display("FAIL: a read of the high half of FIFOA (no pointer move) set ERR"); errors = errors + 1; end
   cp_wait(sta); cp_clear;
   mem_wait_max = 0;
   // the I/O page: GO with an address there writes nothing and sets ERR; an address that reaches it during the copy stops it
   load_block(0); w0 = n_wr; n = n_wr_hi;
   cp_setup(IOPAGE, 4); cp_go(0); cp_wait(sta);
   if (sta[13] !== 1'b1 || sta[14] !== 1'b0 || n_wr !== w0 || n_wr_hi !== n) begin $display("FAIL: GO to the I/O page: CPSTA %h, %0d writes", sta, n_wr - w0); errors = errors + 1; end else n_ioerr = n_ioerr + 1;
   rd16(R_CSR * 4, x16); if (x16[4] !== 1'b1) begin $display("FAIL: no CPINT after the error"); errors = errors + 1; end
   cp_clear;
   load_block(0); w0 = n_wr; n = n_wr_hi;
   cp_setup(IOPAGE - 4, 4); cp_go(0); cp_wait(sta);                      // 2 words fit below the page (one double word), the second double word is refused
   if (sta[13] !== 1'b1 || (n_wr - w0) !== 2 || n_wr_hi !== n + 2) begin $display("FAIL: copy into the I/O page: CPSTA %h, %0d writes (2 expected)", sta, n_wr - w0); errors = errors + 1; end else n_ioerr = n_ioerr + 1;
   cp_clear;

   //_____ 7. the memory never answers: the timeout; and a long withdrawn grant is not a timeout
   ff;
   $display("case 7: timeout");
   load_block(0);
   mem_dead = 1; a22 = 22'hC000; fill_mem(a22 - 8, 64);
   cp_setup(a22, 4); cp_go(0);
   t_own0 = -1; t_tmo = 0;
   while (dut.g_cp.est != 0 && t_tmo < 2000) begin @(posedge clk); if (own) begin if (t_own0 < 0) t_own0 = 0; t_own0 = t_own0 + 1; end t_tmo = t_tmo + 1; end
   $display("  timeout after %0d clocks of grant", t_own0);
   if (t_own0 < 255 || t_own0 > 262) begin $display("FAIL: the timeout took %0d clocks of grant (255 expected)", t_own0); errors = errors + 1; end
   repeat (4) @(posedge clk);
   rd16(R_CPCTL * 4 + 2, sta);
   if (sta[15] !== 1'b0 || sta[13] !== 1'b1 || sta[14] !== 1'b0) begin $display("FAIL: after the timeout CPSTA %h (ERR, not BUSY, not DONE)", sta); errors = errors + 1; end else n_tmo = n_tmo + 1;
   rd16(R_CSR * 4, x16); if (x16[4] !== 1'b1) begin $display("FAIL: no CPINT after the timeout"); errors = errors + 1; end
   cp_clear;
   mem_dead = 0;
   load_block(0); w0 = n_wr; fill_mem(a22 - 8, 128 * 2 + 16); first_wr = 1;
   cp_setup(a22, 128); cp_go(0); cp_wait(sta);                           // the engine works again
   if (sta[14:13] !== 2'b10 || n_wr - w0 !== 256) begin $display("FAIL: no copy after a timeout: CPSTA %h", sta); errors = errors + 1; end
   check_mem(a22, 128, 0, "case 7 recovery");
   cp_clear;
   // a CPU that holds the bus for 600 clocks: the grant is withdrawn, the counter must not run
   load_block(0); fill_mem(a22 - 8, 128 * 2 + 16); first_wr = 1;
   cpu_hold = 1; cp_setup(a22, 128); cp_go(0);
   repeat (600) @(posedge clk);
   cpu_hold = 0;
   cp_wait(sta);
   if (sta[14:13] !== 2'b10) begin $display("FAIL: a long wait for the bus ended with CPSTA %h (no ERR expected)", sta); errors = errors + 1; end
   check_mem(a22, 128, 0, "case 7 long wait");
   cp_clear;

   //_____ 8. INIT (RESET of the CPU) during a copy, at many offsets
   ff;
   $display("case 8: INIT during the copy");
   for (i = 0; i < 8; i = i + 1) hist[i] = 0;
   mem_wait_max = 3;
   for (m = 0; m < 24; m = m + 1) begin
      load_block(1);
      cp_setup(22'hE000, 128); first_wr = 1; cp_go(0);
      repeat (2 + m * 3) @(posedge clk);
      hist[dut.g_cp.est] = hist[dut.g_cp.est] + 1;
      @(posedge clk); init <= 1; @(posedge clk); init <= 0;
      repeat (3) @(posedge clk);
      w0 = n_wr;
      repeat (80) begin @(posedge clk); if (cp_cyc) begin $display("FAIL: a bus cycle of the engine after INIT"); errors = errors + 1; end end
      if (n_wr !== w0) begin $display("FAIL: a write after INIT"); errors = errors + 1; end
      rd16(R_CPCTL * 4 + 2, sta);
      if (sta !== 16'h0000) begin $display("FAIL: CPSTA %h after INIT", sta); errors = errors + 1; end
      n_init = n_init + 1;
      // the next copy is correct (the FIFO pointer is reset by a command)
      load_block(1); fill_mem(22'hE000 - 8, 128 * 2 + 16); first_wr = 1; w0 = n_wr;
      cp_setup(22'hE000, 128); cp_go(0); cp_wait(sta);
      if (sta[14:13] !== 2'b10 || n_wr - w0 !== 256) begin $display("FAIL: copy after INIT (offset %0d): CPSTA %h", m, sta); errors = errors + 1; end
      check_mem(22'hE000, 128, 1, "case 8");
      cp_clear;
   end
   mem_wait_max = 0;
   $display("  INIT hit the states: REQ %0d RD %0d WT %0d M0 %0d M1 %0d IDLE %0d", hist[1], hist[2], hist[3], hist[4], hist[5], hist[0]);
   if (hist[2] == 0 || hist[3] == 0 || hist[4] == 0 || hist[5] == 0) begin $display("FAIL: INIT did not hit every state of the engine: the test is vacuous"); errors = errors + 1; end

   //_____ 9. the request pulse is never lost: clear writes of CPINT / INT run through the end of the copy
   ff;
   $display("case 9: CPINT and the clearing writes");
   // the write that clears CPINT starts exactly d clocks after the last acknowledge of the copy (d = 0: the clear is processed in the clock of the event: the event must win)
   for (m = 0; m < 12; m = m + 1) begin
      load_block(0); fill_mem(22'h10000 - 8, 128 * 2 + 16); first_wr = 1;
      wr16(R_CSR * 4, 16'h0080, 2'b01);                                  // INT of the CMD17 cleared, IE = 0
      wr16(R_CSR * 4, 16'h0040, 2'b01);                                  // IE
      repeat (6) @(posedge clk);
      irq0 = irqs;
      cp_setup(22'h10000, 2 + m % 3); cp_go(0);
      @(negedge clk);
      while (!dut.g_cp.fin) @(negedge clk);                              // the last write of the copy is acknowledged at the next edge
      repeat (m % 4) @(posedge clk);
      wr16(R_CSR * 4, 16'h00D0, 2'b01);                                  // write 1 to INT and CPINT, IE stays 1
      repeat (8) @(posedge clk);
      if (irqs - irq0 !== 1) begin $display("FAIL: case 9 (%0d, d = %0d): %0d request pulses for one copy", m, m % 4, irqs - irq0); errors = errors + 1; end
      cp_wait(sta); cp_clear;
   end

   //_____ 10. random copies: block, count, address, wait states, a busy CPU, CPU traffic
   ff;
   $display("case 10: random");
   wr16(R_CSR * 4, 16'h0000, 2'b01);
   for (iter = 0; iter < 150; iter = iter + 1) begin
      m = rnd(3);
      if (loaded != m) load_block(m); else wr32(R_CMD, 32'h80);
      cnt = 1 + rnd(128);
      a22 = 22'h12000 + 2 * rnd(2000);
      mem_wait_max = (rnd(3) == 0) ? 0 : rnd(40);
      fill_mem(a22 - 8, 2 * cnt + 16); w0 = n_wr; first_wr = 1;
      cp_setup(a22, cnt); cp_go(0);
      while (dut.g_cp.est != 0) begin
         case (rnd(6))
         0: begin cpu_hold = 1; repeat (1 + rnd(8)) @(posedge clk); cpu_hold = 0; end
         1: rd16(R_CSR * 4, x16);
         2: rd16(R_CPCTL * 4 + 2, sta);
         3: rd16(R_PHY * 4, x16);
         default: repeat (rnd(5)) @(posedge clk);
         endcase
      end
      cpu_hold = 0;
      cp_wait(sta);
      if (sta[14:13] !== 2'b10) begin $display("FAIL: random %0d: CPSTA %h", iter, sta); errors = errors + 1; end
      if (n_wr - w0 !== 2 * cnt) begin $display("FAIL: random %0d: %0d writes, expected %0d", iter, n_wr - w0, 2 * cnt); errors = errors + 1; end
      check_mem(a22, cnt, m, "random");
      n_rand = n_rand + 1;
      cp_clear;
      wr32(R_CMD, 32'h80);
      loaded = m;                                                         // the FIFO still holds the block; the pointer is reset at the top of the loop
   end
   mem_wait_max = 0;

   ff;
   $display("counters: %0d memory writes (%0d beyond 128 KB), %0d clocks of grant, %0d protocol errors, %0d program-error cases seen, %0d I/O page cases, %0d timeouts, %0d INIT cases, %0d random copies",
            n_wr, n_wr_hi, n_gnt_clk, bad_proto, n_viol, n_ioerr, n_tmo, n_init, n_rand);
   if (bad_proto != 0) errors = errors + 1;
   if (n_viol < 6 || n_ioerr < 2 || n_tmo < 1 || n_init < 20 || n_rand < 100) begin $display("FAIL: the counters show that a case did not run"); errors = errors + 1; end
   $display("%0d bridge accesses, %0d errors", accesses, errors);
   if (errors == 0) $display("PASS"); else $display("FAIL");
   $finish;
end

initial begin
   #2000000000;
   $display("FAIL: simulation timeout");
   $finish;
end

endmodule
