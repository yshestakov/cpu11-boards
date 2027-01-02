// SPDX-License-Identifier: MIT
// sdspi_bridge_tb.v — verify the 16→32-bit sdspi bridge in qc4_top.v
//
// The bridge wraps ZipCPU sdspi (32-bit WB) behind a 16-bit PDP-11 bus:
//   +000/+004  CTRL  (32-bit): x_adr[4:3]=2'b00
//   +008/+00C  DATA  (32-bit): x_adr[4:3]=2'b01
//   +010/+014  FIFO_A(32-bit): x_adr[4:3]=2'b10
//   +018/+01C  FIFO_B(32-bit): x_adr[4:3]=2'b11
//
// x_adr[2]=0 → low half; x_adr[2]=1 → high half (cached, no new sdspi txn)
//
// BUG: BR_IDLE fires a new sdspi access if x_stb is still held on the cycle
//      after x_ack is registered, causing double-fire and skipping every
//      even FIFO entry.
// FIX: guard BR_IDLE with !x_ack.
//
// Run:
//   iverilog -g2005 -DFIXED=0 -o sdspi_bridge_tb_bug sdspi_bridge_tb.v && vvp sdspi_bridge_tb_bug
//   iverilog -g2005 -DFIXED=1 -o sdspi_bridge_tb_fix sdspi_bridge_tb.v && vvp sdspi_bridge_tb_fix

`timescale 1ns/1ps

`ifndef FIXED
  `define FIXED 1
`endif

module sdspi_bridge_tb;

// ----------------------------------------------------------------
// Clock and reset
// ----------------------------------------------------------------
reg clk = 0;
reg rst = 1;
always #5 clk = ~clk;   // 100 MHz (10 ns period)
initial begin
    #12 rst = 0;
end

// ----------------------------------------------------------------
// 16-bit PDP-11-like master signals (x_* bus)
// ----------------------------------------------------------------
reg  [4:0]  x_adr;    // bits [4:3]=sdspi reg, [2]=hi/lo
reg  [15:0] x_dat_w;
reg  [15:0] x_dat_r;
reg         x_cyc, x_stb, x_we;
reg         x_ack;

// ----------------------------------------------------------------
// 32-bit sdspi WB signals (sp_*)
// ----------------------------------------------------------------
reg         sp_cyc, sp_stb, sp_we;
reg  [1:0]  sp_addr;
reg  [31:0] sp_wdat;
reg  [31:0] sp_rdat;
reg         sp_ack;

// ----------------------------------------------------------------
// Bridge state machine under test
// ----------------------------------------------------------------
reg [15:0]  br_lo;
reg  [1:0]  br_reg;
reg [15:0]  br_hi;
reg  [1:0]  br_state;

localparam BR_IDLE  = 2'd0;
localparam BR_WR_LO = 2'd1;
localparam BR_WAIT  = 2'd2;

always @(posedge clk) begin
    if (rst) begin
        br_state <= BR_IDLE;
        x_ack    <= 1'b0;
        sp_stb   <= 1'b0;
        sp_cyc   <= 1'b0;
        sp_we    <= 1'b0;
        sp_addr  <= 2'd0;
        sp_wdat  <= 32'd0;
        br_lo    <= 16'd0;
        br_reg   <= 2'd0;
        br_hi    <= 16'd0;
        x_dat_r  <= 16'd0;
    end else begin
        x_ack  <= 1'b0;
        sp_stb <= 1'b0;
        case (br_state)
        BR_IDLE: begin
            // FIXED: also require !x_ack so we don't re-fire on the cycle the
            //        CPU master still holds stb after sampling ack.
            if (x_cyc && x_stb && (`FIXED ? !x_ack : 1'b1)) begin
                if (x_we) begin
                    if (!x_adr[2]) begin
                        br_lo     <= x_dat_w;
                        br_reg    <= x_adr[4:3];
                        x_ack     <= 1'b1;
                        br_state  <= BR_WR_LO;
                    end else begin
                        sp_cyc    <= 1'b1;
                        sp_stb    <= 1'b1;
                        sp_we     <= 1'b1;
                        sp_addr   <= br_reg;
                        sp_wdat   <= {x_dat_w, br_lo};
                        br_state  <= BR_WAIT;
                    end
                end else begin
                    if (!x_adr[2]) begin
                        sp_cyc    <= 1'b1;
                        sp_stb    <= 1'b1;
                        sp_we     <= 1'b0;
                        sp_addr   <= x_adr[4:3];
                        sp_wdat   <= 32'd0;
                        br_state  <= BR_WAIT;
                    end else begin
                        x_dat_r   <= br_hi;
                        x_ack     <= 1'b1;
                    end
                end
            end
        end
        BR_WR_LO: begin
            if (x_cyc && x_stb && x_we && x_adr[2]) begin
                sp_cyc    <= 1'b1;
                sp_stb    <= 1'b1;
                sp_we     <= 1'b1;
                sp_addr   <= br_reg;
                sp_wdat   <= {x_dat_w, br_lo};
                br_state  <= BR_WAIT;
            end
        end
        BR_WAIT: begin
            if (sp_ack) begin
                x_ack <= 1'b1;
                if (!sp_we) begin
                    x_dat_r <= sp_rdat[15:0];
                    br_hi   <= sp_rdat[31:16];
                end
                sp_cyc    <= 1'b0;
                br_state  <= BR_IDLE;
            end
        end
        endcase
    end
end

// ----------------------------------------------------------------
// Mock sdspi: records fifo_wb_addr, acks in 1 cycle.
// FIFO_A[k] bits[15:0]  = 16'hA000 | k  (lo half = what CPU reads first)
// FIFO_A[k] bits[31:16] = 16'hF000 | k  (hi half = what CPU reads second)
// FIFO_A[127] bits[15:0] = 16'h55AA (signature)
// ----------------------------------------------------------------
reg [6:0] fifo_wb_addr;
integer   sdspi_txn_count;

always @(posedge clk) begin
    sp_ack  <= 1'b0;
    sp_rdat <= 32'd0;
    if (sp_stb) begin
        sdspi_txn_count <= sdspi_txn_count + 1;
        sp_ack <= 1'b1;
        if (!sp_we) begin
            if (sp_addr[1]) begin
                // FIFO_A or FIFO_B read
                if (fifo_wb_addr == 7'd127)
                    sp_rdat <= 32'hDEAD55AA;
                else
                    sp_rdat <= {16'hF000 | {8'd0, fifo_wb_addr}, 16'hA000 | {8'd0, fifo_wb_addr}};
                fifo_wb_addr <= fifo_wb_addr + 1'b1;
            end
        end
        if (sp_we && sp_addr == 2'b00)
            fifo_wb_addr <= 7'd0;
    end
end

// ----------------------------------------------------------------
// PDP-11-like bus master: holds stb ONE extra cycle after sampling ack.
// Issues 128 FIFO_A_LO / FIFO_A_HI read pairs.
// ----------------------------------------------------------------
// FIFO_A_LO: x_adr[4:3]=2'b10, x_adr[2]=0 → 5'b10000 = 5'h10
// FIFO_A_HI: x_adr[4:3]=2'b10, x_adr[2]=1 → 5'b10100 = 5'h14
localparam FIFO_A_LO_ADR = 5'h10;
localparam FIFO_A_HI_ADR = 5'h14;

integer i, errors;
reg [15:0] got_lo [0:127];
reg [15:0] got_hi [0:127];
reg [15:0] tmp_lo, tmp_hi;

task do_read16;
    input  [4:0]  adr;
    output [15:0] dat;
    begin
        // Drive request (negedge for clean setup)
        @(negedge clk);
        x_cyc = 1; x_stb = 1; x_we = 0; x_adr = adr; x_dat_w = 0;
        // Wait for ack (ack is a registered output: arrives one cycle after bridge acts)
        @(posedge clk);
        while (!x_ack) @(posedge clk);
        dat = x_dat_r;
        // Hold stb for ONE extra cycle (PDP-11 registered master: deasserts AFTER sampling ack)
        @(posedge clk);
        x_stb = 0; x_cyc = 0;
        @(negedge clk);
    end
endtask

initial begin
    x_cyc = 0; x_stb = 0; x_we = 0; x_adr = 0; x_dat_w = 0;
    fifo_wb_addr = 0; sdspi_txn_count = 0; errors = 0;

    $dumpfile("sdspi_bridge_tb.vcd");
    $dumpvars(0, sdspi_bridge_tb);

    // Wait for reset to clear
    repeat (5) @(posedge clk);
    #1;

    $display("=== sdspi bridge test (FIXED=%0d) ===", `FIXED);
    $display("128 FIFO_A reads (LO+HI pairs)");

    for (i = 0; i < 128; i = i + 1) begin
        do_read16(FIFO_A_LO_ADR, tmp_lo);
        do_read16(FIFO_A_HI_ADR, tmp_hi);
        got_lo[i] = tmp_lo;
        got_hi[i] = tmp_hi;
    end

    $display("sdspi transactions issued: %0d  (expected 128)", sdspi_txn_count);

    for (i = 0; i < 128; i = i + 1) begin
        if (i == 127) begin
            if (got_lo[i] !== 16'h55AA) begin
                $display("FAIL entry[127] LO: got %04h, expected 55AA", got_lo[i]);
                errors = errors + 1;
            end
        end else begin
            if (got_lo[i] !== (16'hA000 | i[7:0])) begin
                $display("FAIL entry[%0d] LO: got %04h, expected %04h",
                         i, got_lo[i], 16'hA000 | i[7:0]);
                errors = errors + 1;
            end
            if (got_hi[i] !== (16'hF000 | i[7:0])) begin
                $display("FAIL entry[%0d] HI: got %04h, expected %04h",
                         i, got_hi[i], 16'hF000 | i[7:0]);
                errors = errors + 1;
            end
        end
    end

    if (errors == 0)
        $display("PASS: all 128 entries correct");
    else
        $display("FAIL: %0d errors", errors);

    #20 $finish;
end

// Safety timeout
initial begin
    #200000 $display("TIMEOUT"); $finish;
end

endmodule
