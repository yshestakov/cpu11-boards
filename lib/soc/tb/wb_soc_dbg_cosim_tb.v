// SPDX-License-Identifier: MIT
//
// wb_soc with the debug module on the vm2, driven from outside (tools/dbg_cosim.py): lines on stdin "<cycles> <nbytes> <b0> <b1> ..." (hex bytes)
// feed the module's receiver, then the simulation runs <cycles> clocks; the bytes the module sends are printed as "TX <hex>", the step ends
// with "DONE". The host software (dbg_link.py, cpu11_gdb.py) thus talks to the real RTL and the real vm2 core.
//
`timescale 1ns / 100ps

`ifndef WB_SOC_START
`define WB_SOC_START 0               // the start word / BSEL of the CPU (t11: 5 = start at 0)
`endif

module wb_soc_dbg_cosim_tb();

reg         clk;
wire        sys_us, sys_ms, sys_rst, pwr_rst;
wire        uart_txd, uart_rts;
wire        tty_end, tty_stb;
wire  [7:0] tty_dat;
wire  [7:0] seg_hex0, seg_hex1, seg_hex2, seg_hex3, leds;

reg   [7:0] dbg_rx_data = 8'h00;
reg         dbg_rx_valid = 1'b0;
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

wb_soc #(
`ifdef WB_SOC_VM1
   .CPU_REGS(1),
`endif
`ifdef WB_SOC_T11
   .CPU_REGS(2),
   .ACK_UNMAPPED(1),
`endif
`ifdef WB_SOC_TICK_US
   .TIMER_TICK(`WB_SOC_TICK_US),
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

always @(posedge clk)
   if (dbg_tx_valid)
      $display("TX %0h", dbg_tx_data);

// +trace: the bus cycles of the CPU (before the debug module)
always @(posedge clk)
if (dut.c_cyc && dut.c_stb && dut.c_ack && $test$plusargs("trace"))
   $display("BUS %0t %s %06o %06o cs=%0d", $time, dut.c_we ? "W" : "R", dut.c_adr, dut.c_we ? dut.c_out : dut.c_mux, dut.g_dbg.dbg.cs);

// +mon: the state of the module (transport, CPU side, injection), printed when it changes
reg [3:0] m_ts = 0; reg [2:0] m_cs = 0; reg [1:0] m_rs = 0;
always @(posedge clk)
if ($test$plusargs("mon") && (m_ts !== dut.g_dbg.dbg.ts || m_cs !== dut.g_dbg.dbg.cs || m_rs !== dut.g_dbg.dbg.rs))
begin
   m_ts = dut.g_dbg.dbg.ts; m_cs = dut.g_dbg.dbg.cs; m_rs = dut.g_dbg.dbg.rs;
   $display("MON %0t ts=%0d cs=%0d rs=%0d run=%0d inj_go=%0d ent=%0d rtt=%0d pc=%o cmd=%0h", $time, m_ts, m_cs, m_rs, dut.g_dbg.dbg.run_active,
            dut.g_dbg.dbg.inj_go, dut.g_dbg.dbg.inj_entered, dut.g_dbg.dbg.rtt_go, dut.g_dbg.dbg.pc_reg, dut.g_dbg.dbg.cmd);
end

integer r, ncyc, nb, i;
reg [7:0] b;
initial
begin
   #1000;
   $display("DONE");
   $fflush();
   forever
   begin
      r = $fscanf(32'h80000000, "%d %d", ncyc, nb);
      if (r != 2)
         $finish;
      for (i = 0; i < nb; i = i + 1)
      begin
         r = $fscanf(32'h80000000, " %h", b);
         @(negedge clk);
         dbg_rx_data = b;
         dbg_rx_valid = 1'b1;
         @(negedge clk);
         dbg_rx_valid = 1'b0;
      end
      repeat (ncyc) @(posedge clk);
      $display("DONE");
      $fflush();
   end
end

endmodule
