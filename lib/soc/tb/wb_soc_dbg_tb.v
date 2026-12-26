// SPDX-License-Identifier: MIT
//
// Testbench of wb_soc with the debug module (DEBUG = 1) on the vm2: a host that speaks the frames of docs/wb-dbg.md drives the module
// while the test program (lib/soc/tst/dbg_vm2.mem) runs: enable, wait for the BPT, registers, memory, step, resume to the next BPT.
//
`timescale 1ns / 100ps

`ifndef WB_SOC_START
`define WB_SOC_START 0               // the start word / BSEL of the CPU (t11: 5 = start at 0)
`endif

`define DBG_START_PSW 16'o000340       // every CPU starts with priority 7 (the vm1 as well)

module wb_soc_dbg_tb();

reg         clk;
wire        sys_us, sys_ms, sys_rst, pwr_rst;
wire        uart_txd, uart_rts;
wire        tty_end, tty_stb;
wire  [7:0] tty_dat;
wire  [7:0] seg_hex0, seg_hex1, seg_hex2, seg_hex3, leds;

reg   [7:0] dbg_rx_data;
reg         dbg_rx_valid;
wire        dbg_rx_ready;
wire  [7:0] dbg_tx_data;
wire        dbg_tx_valid;

initial
begin
   #100;
   dut.reset.count_db = 4;
   dut.reset.key_down = 0;
end

initial
begin
   clk = 0;
   forever #5 clk = ~clk;
end

defparam dut.g_dbg.dbg.IDLE_CLKS = 2000;          // 20 us instead of 4 ms

initial
begin
   #20000000;
   $display("FAIL: time limit");
   $finish;
end

wb_soc #(
`ifdef WB_SOC_VM1
   .CPU_REGS(1),
`endif
`ifdef WB_SOC_T11
   .CPU_REGS(2),
   .ACK_UNMAPPED(1),
`endif
`ifdef WB_SOC_MEM32
   .MEM_AW(14),
`endif
`ifdef WB_SOC_GPIO14
   .GPIO_ADDR(22'o17777714),
   .GPIO_AMASK(22'o17777774),
`endif
`ifdef WB_SOC_GPIO_SEL1
   .GPIO_SEL(1),
`endif
   .DEBOUNCE_MS(5),
   .DCLO_WIDTH(2),
   .BAUD_RATE(921600),
   .DEBUG(1)
) dut
(
   .osc_clk(clk), .sys_clk_p(clk), .sys_clk_n(~clk), .sys_plock(1'b1),
   .sys_us(sys_us), .sys_ms(sys_ms), .sys_rst(sys_rst), .pwr_rst(pwr_rst),
   .ext_reset(1'b1), .ext_ready(1'b1), .sup_rst(1'b0), .sup_pwr(1'b0),
   .ext_una(`WB_SOC_START), .ext_boot(2'b11), .ext_halt(1'b0), .ena_timer(1'b1), .ena_slow(1'b0),
   .uart_rxd(1'b1), .uart_txd(uart_txd), .uart_cts(1'b0), .uart_rts(uart_rts),
   .ch1_rx_ready_i(1'b1), .ch1_tx_data_i(8'h00), .ch1_tx_valid_i(1'b0),
   .ch2_rx_ready_i(1'b1), .ch2_tx_data_i(8'h00), .ch2_tx_valid_i(1'b0),
   .dbg_rx_data_i(dbg_rx_data), .dbg_rx_valid_i(dbg_rx_valid), .dbg_rx_ready_o(dbg_rx_ready),
   .dbg_tx_data_o(dbg_tx_data), .dbg_tx_valid_o(dbg_tx_valid), .dbg_tx_ready_i(1'b1),
   .tty_end(tty_end), .tty_stb(tty_stb), .tty_dat(tty_dat),
   .seg_hex0(seg_hex0), .seg_hex1(seg_hex1), .seg_hex2(seg_hex2), .seg_hex3(seg_hex3), .leds(leds)
);

// +mon: the state of the module (cs, rs, run)
always @(dut.g_dbg.dbg.cs or dut.g_dbg.dbg.rs or dut.g_dbg.dbg.run_active)
   if ($test$plusargs("mon"))
      $display("%0t cs=%0d rs=%0d run=%0d pc=%o prev=%o rtt=%0d hit=%b", $time, dut.g_dbg.dbg.cs, dut.g_dbg.dbg.rs, dut.g_dbg.dbg.run_active,
               dut.g_dbg.dbg.pc_reg, dut.g_dbg.dbg.prev_pc, dut.g_dbg.dbg.rtt_go, dut.g_dbg.dbg.exec_hit);

// +trace: the bus cycles of the CPU (before the debug module) with the state of the module
always @(posedge clk)
if (dut.c_cyc && dut.c_stb && dut.c_ack && $test$plusargs("trace"))
   $display("%0t %s %06o %s %06o  cs=%0d en=%0d", $time, dut.c_we ? "W" : "R", dut.c_adr, dut.c_we ? "<-" : "->", dut.c_we ? dut.c_out : dut.c_mux, dut.g_dbg.dbg.cs, dut.g_dbg.dbg.enable);

//______________________________________________________________________________
//
// The host: frames out, frames in
//
reg  [7:0] pb [0:63];                 // payload of the request
reg  [7:0] rb [0:79];                 // the response: status, length, payload
reg        got;
integer    rn, rlen;
reg  [7:0] rsum;
integer    errors = 0;
integer    checks = 0;

always @(posedge clk)
if (dbg_tx_valid)
begin
   if (rn == 0)
      begin if (dbg_tx_data == 8'h02) begin rn = 1; rsum = 0; end end
   else
   begin
      if (rn - 1 < 80)
         rb[rn - 1] = dbg_tx_data;
      rsum = rsum + dbg_tx_data;
      if (rn == 2)
         rlen = dbg_tx_data;
      rn = rn + 1;
      if (rn == rlen + 4)
      begin
         if (rsum == 8'd0)
            got = 1;
         else
            $display("FAIL: bad checksum of a response");
         rn = 0;
      end
   end
end

task send_byte(input [7:0] b);
begin
   @(negedge clk);
   dbg_rx_data = b;
   dbg_rx_valid = 1'b1;
   @(negedge clk);
   dbg_rx_valid = 1'b0;
end
endtask

task xfer(input [7:0] cmd, input [7:0] len);
   integer i, t;
   reg [7:0] s;
begin
   got = 1'b0;
   s = cmd + len;
   send_byte(8'h02); send_byte(cmd); send_byte(len);
   for (i = 0; i < len; i = i + 1)
   begin
      send_byte(pb[i]);
      s = s + pb[i];
   end
   send_byte(8'd0 - s);
   t = 0;
   while (!got && t < 200000)
   begin
      @(posedge clk);
      t = t + 1;
   end
   if (got && $test$plusargs("dbg"))
      $display("%0t cmd %0h reg %0h -> status %0h  %0h %0h %0h %0h", $time, cmd, pb[0], rb[0], rb[2], rb[3], rb[4], rb[5]);
   if (!got)
   begin
      $display("FAIL: no response to command %0h", cmd);
      errors = errors + 1;
      rb[0] = 8'hFF;
   end
end
endtask

task check(input [255:0] name, input [31:0] got_v, input [31:0] exp_v);
begin
   checks = checks + 1;
   if (got_v !== exp_v)
   begin
      $display("FAIL: %0s: got %0o, expected %0o", name, got_v, exp_v);
      errors = errors + 1;
   end
end
endtask

reg [31:0] v;
task rd_reg(input [7:0] r);
begin
   pb[0] = r;
   xfer(8'h01, 8'd1);
   v = {rb[5], rb[4], rb[3], rb[2]};
end
endtask

task wr_reg(input [7:0] r, input [31:0] val);
begin
   pb[0] = r; pb[1] = val[7:0]; pb[2] = val[15:8]; pb[3] = val[23:16]; pb[4] = val[31:24];
   xfer(8'h02, 8'd5);
end
endtask

task rd_mem(input [21:0] a, input [7:0] n);
begin
   pb[0] = a[7:0]; pb[1] = a[15:8]; pb[2] = {2'b00, a[21:16]}; pb[3] = n;
   xfer(8'h03, 8'd4);
end
endtask

task wr_mem1(input [21:0] a, input [7:0] b0, input [7:0] b1, input [7:0] b2);
begin
   pb[0] = a[7:0]; pb[1] = a[15:8]; pb[2] = {2'b00, a[21:16]}; pb[3] = b0; pb[4] = b1; pb[5] = b2;
   xfer(8'h04, 8'd6);
end
endtask

task wait_parked;                      // poll STATUS until PARKED
   integer n;
begin
   v = 0;
   n = 0;
   while (!v[0] && n < 400)
   begin
      #5000;
      rd_reg(8'h02);
      n = n + 1;
   end
   if (!v[0])
   begin
      $display("FAIL: the CPU did not park");
      errors = errors + 1;
   end
end
endtask

integer j;
initial
begin
   rn = 0; rlen = 0; got = 0; dbg_rx_valid = 0; dbg_rx_data = 0;
   #2000;                                        // the CPU has not started yet; the delay loop of the test program gives time to enable the module

   // the ID, the unknown command, a damaged frame
   xfer(8'h7F, 8'd0);
   check("ID status", rb[0], 0); check("ID len", rb[1], 8);
   check("ID: four comparators", rb[7], 4);
   check("ID magic", {rb[2], rb[3], rb[4], rb[5]}, 32'h44424731);
   xfer(8'h55, 8'd0);
   check("bad command", rb[0], 1);
   pb[0] = 8'h00; got = 0;
   send_byte(8'h02); send_byte(8'h01); send_byte(8'h01); send_byte(8'h00); send_byte(8'h77);        // wrong checksum
   #20000;
   check("bad frame not answered", got, 0);
   rd_reg(8'h00);
   check("ID register", v, 32'h44424731);

   // not enabled: the CPU is not parked, the registers are busy
   rd_reg(8'h03);
   check("PC while running", rb[0], 2);
   wr_reg(8'h01, 32'd1);                          // CTRL.ENABLE
   check("enable", rb[0], 0);

   // a frame that stops in the middle is forgotten after the idle time; a length over 64 is dropped at once
   send_byte(8'h02); send_byte(8'h01); send_byte(8'h01);
   #40000;
   xfer(8'h7F, 8'd0);
   check("answered after an incomplete frame", rb[0], 0);
   check("ID len after an incomplete frame", rb[1], 8);
   send_byte(8'h02); send_byte(8'h01); send_byte(8'd65);
   xfer(8'h7F, 8'd0);
   check("answered after a frame of 65 bytes", rb[1], 8);

   wait_parked;
   rd_reg(8'h02);
   check("status reason BPT", (v >> 2) & 7, 3);
   rd_reg(8'h03); check("PC at the BPT (its own address)", v, 16'o1040);
   rd_reg(8'h04); check("PSW", v, `DBG_START_PSW);
   rd_reg(8'h05); check("SP", v, 16'o2000);
   rd_reg(8'h21); check("raw PSW of the frame", v, `DBG_START_PSW);
   rd_reg(8'h22); check("raw SP", v, 16'o1774);
   rd_reg(8'h08); check("R0", v, 1);
   rd_reg(8'h09); check("R1", v, 2);
   rd_reg(8'h0A); check("R2", v, 3);
   rd_reg(8'h0B); check("R3", v, 5);
   rd_reg(8'h0C); check("R4", v, 0);
   rd_reg(8'h0D); check("R5", v, 4);
   rd_reg(8'h0E); check("bad register", rb[0], 5);
   rd_reg(8'h23); check("register 23 does not exist", rb[0], 5);
   wr_reg(8'h02, 32'd0); check("STATUS is read only", rb[0], 5);
   wr_reg(8'h01, 32'd33);                           // ENABLE | CLEAR
   rd_reg(8'h02); check("CLEAR forgets the reason", (v >> 2) & 7, 0);
   rd_reg(8'h01); check("CTRL reads ENABLE", v, 1);
   rd_mem(22'o1042, 8'd0); check("read of 0 bytes", rb[0], 1);
   rd_mem(22'o1042, 8'd65); check("read of 65 bytes", rb[0], 1);
   rd_mem(22'o1042, 8'd64); check("read of 64 bytes", rb[1], 64);

   // write the registers and read them back (every read is another injection, the slots rotate)
   wr_reg(8'h09, 32'o123456); check("write R1", rb[0], 0);
   wr_reg(8'h0D, 32'o177777); check("write R5", rb[0], 0);
   wr_reg(8'h0A, 32'o52525);
   for (j = 0; j < 10; j = j + 1)
      rd_reg(8'h09);
   check("R1 after ten reads", v, 16'o123456);
   rd_reg(8'h0D); check("R5", v, 16'o177777);
   rd_reg(8'h0A); check("R2", v, 16'o52525);
   rd_reg(8'h08); check("R0 untouched", v, 1);

   // memory
   rd_mem(22'o1042, 8'd4);
   check("mem len", rb[1], 4);
   check("mem word 1", {rb[3], rb[2]}, 16'o005200); check("mem word 2", {rb[5], rb[4]}, 16'o005200);
   rd_mem(22'o1043, 8'd3);
   check("mem odd start", {rb[4], rb[3], rb[2]}, 24'h0A800A);
   wr_mem1(22'o3000, 8'h11, 8'h22, 8'h33);
   check("write mem", rb[0], 0);
   rd_mem(22'o3000, 8'd4);
   check("write/read mem", {rb[4], rb[3], rb[2]}, 24'h332211);
   wr_mem1(22'o3101, 8'hAA, 8'hBB, 8'hCC);       // odd start: byte lanes
   rd_mem(22'o3100, 8'd4);
   check("odd write", {rb[5], rb[4], rb[3]}, 24'hCCBBAA);
`ifndef WB_SOC_T11                                     // the T-11 has no bus timeout: the SoC acknowledges every address
   rd_mem(22'o7000000, 8'd2);
   check("bus error", rb[0], 3);
   rd_reg(8'h02);
   check("timeout flag", v[31], 1);
`endif
   rd_mem(22'o1042, 8'd2);
   check("works after a bus error", rb[0], 0);

   // step (the PC is moved past the BPT first)
   wr_reg(8'h03, 32'o1042);
   wr_reg(8'h01, 32'd9);                          // ENABLE | STEP
   wait_parked;
   rd_reg(8'h02); check("reason step", (v >> 2) & 7, 2);
   rd_reg(8'h03); check("PC after a step", v, 16'o1044);
   rd_reg(8'h08); check("R0 after INC", v, 2);
   rd_reg(8'h04); check("PSW has no T", v, `DBG_START_PSW);
   wr_reg(8'h01, 32'd9);
   wait_parked;
   rd_reg(8'h03); check("PC after step 2", v, 16'o1046);
   rd_reg(8'h08); check("R0 after INC 2", v, 3);
   rd_reg(8'h09); check("R1 survived", v, 16'o123456);

   // change the registers and run to the BPT
   wr_reg(8'h08, 32'o100);
   wr_reg(8'h05, 32'o3000);                       // SP
   wr_reg(8'h01, 32'd5);                          // ENABLE | RESUME
   rd_reg(8'h02);
   check("not parked right after a resume", v[0], 0);
   wr_reg(8'h01, 32'd9);                          // a STEP while the program runs is ignored
   check("step while running is accepted as a write", rb[0], 0);
   wait_parked;
   rd_reg(8'h02); check("reason BPT again", (v >> 2) & 7, 3);
   rd_reg(8'h03); check("PC at the second BPT", v, 16'o1052);
   rd_reg(8'h05); check("SP written", v, 16'o3000);
   rd_reg(8'h08); check("R0 = 100", v, 16'o100);
   rd_mem(22'o3000, 8'd2);
   check("the program wrote R0", {rb[3], rb[2]}, 16'o100);
   rd_reg(8'h0D); check("R5 kept", v, 16'o177777);

   // the host moves the PC: the program continues at the BPT again
   wr_reg(8'h03, 32'o1046);
   wr_reg(8'h08, 32'o200);
   wr_reg(8'h01, 32'd5);
   wait_parked;
   rd_reg(8'h03); check("PC again", v, 16'o1052);
   rd_mem(22'o3000, 8'd2);
   check("second run wrote R0", {rb[3], rb[2]}, 16'o200);

   // ---- RUN (step and compare) ----
   // an execution comparator; the MOV #3,R3 before the stop has an operand 000003, which must not be taken for a BPT
   wr_reg(8'h03, 32'o1100);
   wr_reg(8'h10, 32'o1124); wr_reg(8'h11, 32'h11);           // comparator 0: execution at 1124, 2 bytes
   wr_reg(8'h01, 32'd17);                                    // ENABLE | RUN
   rd_reg(8'h02); check("RUN is not parked", v[0], 0);
   wait_parked;
   rd_reg(8'h02); check("RUN stops at the breakpoint", (v >> 2) & 7, 4);
   check("RUN: comparator index", (v >> 8) & 255, 0);
   rd_reg(8'h03); check("RUN: PC", v, 16'o1124);
   rd_reg(8'h20); check("RUN: HIT_ADDR", v, 16'o1124);
   rd_reg(8'h0B); check("RUN: R3 = 3 was executed", v, 3);
   rd_reg(8'h08 + 2); check("RUN: R2 counted 5 loops", v, 5);
   rd_mem(22'o3010, 8'd2); check("RUN: the loop wrote", {rb[3], rb[2]}, 5);
   rd_reg(8'h04); check("RUN: no T in the PSW", v, `DBG_START_PSW);
   rd_reg(8'h10); check("comparator 0 reads back", v, 16'o1124);
   rd_reg(8'h11); check("comparator 0 control reads back", v, 32'h11);

   // a BPT of the program stops a RUN at its own address
   wr_reg(8'h11, 32'h0);                                     // comparators off
   wr_reg(8'h01, 32'd17);
   wait_parked;
   rd_reg(8'h02); check("RUN stops at the BPT", (v >> 2) & 7, 3);
   rd_reg(8'h03); check("RUN: PC of the BPT", v, 16'o1126);

   // another comparator index, a breakpoint in the loop: the first hit
   wr_reg(8'h14, 32'o1116); wr_reg(8'h15, 32'h11);           // comparator 2: execution at 1116
   wr_reg(8'h03, 32'o1100);
   wr_reg(8'h01, 32'd17);
   wait_parked;
   rd_reg(8'h02); check("loop breakpoint reason", (v >> 2) & 7, 4); check("loop breakpoint index", (v >> 8) & 255, 2);
   rd_reg(8'h03); check("loop breakpoint PC", v, 16'o1116);
   rd_reg(8'h09); check("R1 at the first BNE", v, 4);
   wr_reg(8'h15, 32'h0);

   // data comparators: a write watch on 3010
   wr_reg(8'h10, 32'o3010); wr_reg(8'h11, 32'h13);           // comparator 0: write, 2 bytes
   wr_reg(8'h03, 32'o1100);
   wr_reg(8'h01, 32'd17);
   wait_parked;
   rd_reg(8'h02); check("watch reason", (v >> 2) & 7, 5); check("watch index", (v >> 8) & 255, 0);
   rd_reg(8'h20); check("watch HIT_ADDR", v, 16'o3010);
   rd_reg(8'h03); check("watch PC after the write", v, 16'o1114);
   rd_reg(8'h0A); check("watch R2", v, 1);
   wr_reg(8'h01, 32'd17);                                    // continue: the second loop
   wait_parked;
   rd_reg(8'h0A); check("second watch hit R2", v, 2);
   rd_mem(22'o3010, 8'd2); check("the watched word", {rb[3], rb[2]}, 2);

   // the comparator address is aligned to its length: 3012 with 4 bytes covers 3010
   wr_reg(8'h10, 32'o3012); wr_reg(8'h11, 32'h23);
   wr_reg(8'h03, 32'o1100);
   wr_reg(8'h01, 32'd17);
   wait_parked;
   rd_reg(8'h02); check("aligned region: reason", (v >> 2) & 7, 5);
   rd_reg(8'h20); check("aligned region: the address of the cycle", v, 16'o3010);
   // an access comparator fires on a write as well
   wr_reg(8'h10, 32'o3010); wr_reg(8'h11, 32'h17);
   wr_reg(8'h03, 32'o1100);
   wr_reg(8'h01, 32'd17);
   wait_parked;
   rd_reg(8'h02); check("access comparator: reason", (v >> 2) & 7, 5);
   // a write comparator does not fire on reads, a read comparator not on writes
   wr_reg(8'h10, 32'o3010); wr_reg(8'h11, 32'h15);           // read, at 3010: the loop never reads it
   wr_reg(8'h12, 32'o1124); wr_reg(8'h13, 32'h11);
   wr_reg(8'h03, 32'o1100);
   wr_reg(8'h01, 32'd17);
   wait_parked;
   rd_reg(8'h02);
`ifdef WB_SOC_T11                                      // the T-11 reads the destination of a MOV before it writes it: a read comparator sees that read
   check("a read comparator sees the read of the T-11 destination: reason", (v >> 2) & 7, 5);
`else
   check("a read comparator ignores writes: reason", (v >> 2) & 7, 4);
`endif
   wr_reg(8'h13, 32'h0);

   // a read watch (the fetch of the instruction counts, there is no fetch indicator)
   wr_reg(8'h11, 32'h0);
   wr_reg(8'h12, 32'o1106); wr_reg(8'h13, 32'h15);           // comparator 1: read, 2 bytes at 1106
   wr_reg(8'h03, 32'o1100);
   wr_reg(8'h01, 32'd17);
   wait_parked;
   rd_reg(8'h02); check("read watch reason", (v >> 2) & 7, 5); check("read watch index", (v >> 8) & 255, 1);
   rd_reg(8'h20); check("read watch address", v, 16'o1106);
   wr_reg(8'h13, 32'h0);

   // a write watch on the stack frame of the trace traps must not fire: only the breakpoint at 1124 stops the run
   wr_reg(8'h10, 32'o2774); wr_reg(8'h11, 32'h23);           // write, 4 bytes at 2774..2777 (SP is 3000)
   wr_reg(8'h12, 32'o1124); wr_reg(8'h13, 32'h11);
   wr_reg(8'h03, 32'o1100);
   wr_reg(8'h01, 32'd17);
   wait_parked;
   rd_reg(8'h02); check("no hit on the frame pushes: reason", (v >> 2) & 7, 4); check("... index", (v >> 8) & 255, 1);
   wr_reg(8'h11, 32'h0); wr_reg(8'h13, 32'h0);

   // a read comparator on the stack does not fire on the pops of the RTT or the vector reads (local cycles of the module)
   wr_reg(8'h10, 32'o2774); wr_reg(8'h11, 32'h25);           // read, 4 bytes at 2774..2777
   wr_reg(8'h12, 32'o1124); wr_reg(8'h13, 32'h11);
   wr_reg(8'h03, 32'o1100);
   wr_reg(8'h01, 32'd17);
   wait_parked;
   rd_reg(8'h02); check("local cycles are no hits: reason", (v >> 2) & 7, 4); check("... index", (v >> 8) & 255, 1);
   wr_reg(8'h11, 32'h0); wr_reg(8'h13, 32'h0);

   // a BPT after a two word instruction is found as well: the PC of the last stop must have moved on
   wr_reg(8'h03, 32'o1120);
   wr_reg(8'h01, 32'd17);
   wait_parked;
   rd_reg(8'h02); check("BPT after a two word instruction: reason", (v >> 2) & 7, 3);
   rd_reg(8'h03); check("BPT after a two word instruction: PC", v, 16'o1126);

   // HALT stops a RUN
   wr_reg(8'h03, 32'o1140);
   wr_reg(8'h01, 32'd17);
   #20000;
   rd_reg(8'h02); check("the RUN of the spin loop is running", v[0], 0);
   wr_reg(8'h01, 32'd3);                                     // ENABLE | HALT
   wait_parked;
   rd_reg(8'h02); check("HALT reason", (v >> 2) & 7, 1);
   rd_reg(8'h03); check("HALT PC", v, 16'o1140);

   // HALT of a free running program: the debug interrupt (taken below priority 7: the host resumes with PSW 0 in the spin loop at 1204)
   wr_reg(8'h04, 32'd0);
   wr_reg(8'h03, 32'o1204);
   wr_reg(8'h01, 32'd5);                                     // ENABLE | RESUME
   #30000;
   rd_reg(8'h02); check("free run is running", v[0], 0);
   wr_reg(8'h01, 32'd3);                                     // ENABLE | HALT
   wait_parked;
   rd_reg(8'h02); check("debug interrupt: reason HALT", (v >> 2) & 7, 1);
   rd_reg(8'h03); check("debug interrupt: PC", v, 16'o1204);
   rd_reg(8'h04); check("debug interrupt: PSW", v, 0);
   rd_reg(8'h05); check("debug interrupt: SP", v, 16'o3000);
   rd_reg(8'h08); check("debug interrupt: R0 survives", v, 16'o200);
   wr_reg(8'h01, 32'd5);                                     // again
   #30000;
   wr_reg(8'h01, 32'd3);
   wait_parked;
   rd_reg(8'h02); check("second debug interrupt: reason", (v >> 2) & 7, 1);
   rd_reg(8'h03); check("second debug interrupt: PC", v, 16'o1204);
   wr_reg(8'h01, 32'd9);                                     // a step of the spin loop
   wait_parked;
   rd_reg(8'h02); check("step after a debug interrupt", (v >> 2) & 7, 2);
   rd_reg(8'h03); check("step after a debug interrupt: PC", v, 16'o1204);

   // ---- watchpoints in free run: a hit raises the debug interrupt (priority 0 program) ----
   wr_reg(8'h10, 32'o3010); wr_reg(8'h11, 32'h13);           // comparator 0: write at 3010
   wr_reg(8'h04, 32'd0);                                    // PSW 0: the debug interrupt is taken
   wr_reg(8'h03, 32'o1100);
   wr_reg(8'h01, 32'd5);                                    // ENABLE | RESUME: free run, no stepping
   wait_parked;
   rd_reg(8'h02); check("free run watch: reason", (v >> 2) & 7, 5); check("free run watch: index", (v >> 8) & 255, 0);
   rd_reg(8'h20); check("free run watch: HIT_ADDR", v, 16'o3010);
   // the CPU takes the debug interrupt at its own instruction boundary: right after the write (vm1: 1114), one instruction later (1116: vm2, t11, f11,
   // am4, lsi) or two later (1106, after DEC and the loop branch: vm3); never before the write
   rd_reg(8'h03); check("free run watch: PC is after the write, within two instructions", (v == 16'o1114) || (v == 16'o1116) || (v == 16'o1106), 1);
   rd_reg(8'h0A); check("free run watch: R2", v, 1);
   wr_reg(8'h01, 32'd5);                                    // continue: the second loop
   wait_parked;
   rd_reg(8'h02); check("second free run watch: reason", (v >> 2) & 7, 5);
   rd_reg(8'h0A); check("second free run watch: R2", v, 2);
   rd_mem(22'o3010, 8'd2); check("free run: the watched word", {rb[3], rb[2]}, 2);
   // a read comparator on an instruction fetch (there is no fetch indicator)
   wr_reg(8'h11, 32'h0);
   wr_reg(8'h12, 32'o1106); wr_reg(8'h13, 32'h15);          // comparator 1: read at 1106
   wr_reg(8'h04, 32'd0);
   wr_reg(8'h03, 32'o1100);
   wr_reg(8'h01, 32'd5);
   wait_parked;
   rd_reg(8'h02); check("free run read watch: reason", (v >> 2) & 7, 5); check("free run read watch: index", (v >> 8) & 255, 1);
   rd_reg(8'h20); check("free run read watch: address", v, 16'o1106);
   wr_reg(8'h13, 32'h0);
   // the pushes of the debug interrupt itself are not hits: a write watch on the frame, a HALT must stop with HALT
   rd_reg(8'h05);
   wr_reg(8'h10, (v & 32'hFFFC) - 32'd4); wr_reg(8'h11, 32'h23);   // write, 4 bytes at SP-4 (the frame of the next interrupt)
   wr_reg(8'h04, 32'd0);
   wr_reg(8'h03, 32'o1204);                                 // the spin loop
   wr_reg(8'h01, 32'd5);
   #30000;
   wr_reg(8'h01, 32'd3);                                    // ENABLE | HALT
   wait_parked;
   rd_reg(8'h02); check("a watch on the interrupt frame: the stop is a HALT", (v >> 2) & 7, 1);
   wr_reg(8'h11, 32'h0);

   if (errors == 0)
      $display("PASS: %0d checks", checks);
   else
      $display("FAIL: %0d errors in %0d checks", errors, checks);
   $finish;
end

endmodule
