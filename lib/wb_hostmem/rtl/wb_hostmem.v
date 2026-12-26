// SPDX-License-Identifier: MIT
//
// wb_hostmem - the host reads, writes and tests the memory behind a Wishbone slave over a byte stream channel
//
// A Wishbone master (16-bit data, byte address ADDR_W) controlled by commands on a channel of wb_uart_mux, for the bring-up of
// the DDR3 (wb_ddr3) without a CPU. Everything is little endian; every reply ends with 'k' (0x6B).
//
//   'I'                                  info:    ID(2: 'D3' for the DDR3 bridge, 'SD' for wb_sdram) calib(1) ADDR_W(1) hits(4) misses(4) evictions(4) latency_max(2) slow(4) 'k'
//                                        (latency_max: the longest access of the bridge in clocks; slow: accesses over 62 clocks)
//   'W' addr(4) n(2) data(2n)            write n words from the byte address addr                           'k'
//   'R' addr(4) n(2)                     read n words                                                       data(2n) 'k'
//   'T' addr(4) count(4) stride(4) seed(2) flags(1)
//                                        self test: writes count words, then reads them back and compares. The word i is at
//                                        addr + 2*stride*i, its value is a hash of the address xor seed. flags bit 0: skip the
//                                        write phase, bit 1: skip the read phase.
//                                        reply: 'T' errors(4) first_error_addr(4) first_error_value(2) write_clocks(4) read_clocks(4) 'k'
//
// The reply bytes go through a small queue, one byte per TX_GAP clocks: the channel of the multiplexer drops a byte that does not
// fit into its FIFO, so the producer has to be as slow as the link (TX_GAP = clocks per byte on the link, 10 bits).
// The self test is limited by the memory, not by the link: it counts the clocks of each phase.
//
module wb_hostmem #(
   parameter ADDR_W = 28,
   parameter TX_GAP = 1200,
   parameter [15:0] ID = "D3"          // the first two bytes of the reply to 'I'
)(
   input                clk,
   input                rst,

   input  [7:0]         rx_data_i,       // from the host
   input                rx_valid_i,
   output               rx_ready_o,
   output reg [7:0]     tx_data_o,       // to the host
   output reg           tx_valid_o,

   output reg [ADDR_W-1:0] wb_adr_o,
   output reg [15:0]    wb_dat_o,
   input  [15:0]        wb_dat_i,
   output reg           wb_cyc_o,
   output reg           wb_stb_o,
   output reg           wb_we_o,
   output [1:0]         wb_sel_o,
   input                wb_ack_i,

   input                calib_i,
   input  [31:0]        hit_i,
   input  [31:0]        miss_i,
   input  [31:0]        evict_i,
   input  [15:0]        lat_max_i,
   input  [31:0]        slow_i,
   output reg           busy_o
);

assign wb_sel_o = 2'b11;

// ---- reply queue ------------------------------------------------------------------------------------------------------
reg [7:0]  q [0:15];
reg [4:0]  q_wr, q_rd;
wire [4:0] q_cnt   = q_wr - q_rd;
wire       q_full  = q_cnt >= 5'd12;
reg        q_push;
reg [7:0]  q_din;
reg [15:0] gap;

always @(posedge clk)
begin
   tx_valid_o <= 1'b0;
   if (rst)
   begin
      q_wr <= 5'd0; q_rd <= 5'd0; gap <= 16'd0;
   end
   else
   begin
      if (q_push)
      begin
         q[q_wr[3:0]] <= q_din;
         q_wr <= q_wr + 5'd1;
      end
      if (gap != 16'd0)
         gap <= gap - 16'd1;
      else if (q_cnt != 5'd0)
      begin
         tx_data_o  <= q[q_rd[3:0]];
         tx_valid_o <= 1'b1;
         q_rd       <= q_rd + 5'd1;
         gap        <= TX_GAP - 1;
      end
   end
end

// ---- the command interpreter -----------------------------------------------------------------------------------------
localparam [3:0] S_CMD   = 4'd0,    // wait for the command byte
                 S_ARG   = 4'd1,    // collect the arguments
                 S_START = 4'd2,    // set up the command
                 S_WLO   = 4'd3,    // W: low byte of the next word
                 S_WHI   = 4'd4,    // W: high byte, start the bus write
                 S_WBUS  = 4'd5,    // W: wait for the acknowledge
                 S_RREQ  = 4'd6,    // R: start the bus read
                 S_RBUS  = 4'd7,    // R: wait for the acknowledge
                 S_RLO   = 4'd8,    // R: queue the low byte
                 S_RHI   = 4'd9,    // R: queue the high byte
                 S_TREQ  = 4'd10,   // T: start the bus cycle of the phase
                 S_TBUS  = 4'd11,   // T: wait for the acknowledge
                 S_TCMP  = 4'd12,   // T: compare
                 S_RSP   = 4'd13,   // send the reply bytes
                 S_TFIN  = 4'd14;   // T: the counters are final, build the reply

reg [3:0]   st;
reg [7:0]   op;
reg [3:0]   na, ia;               // arguments needed / collected
reg [7:0]   ab [0:14];            // argument bytes
reg [ADDR_W-1:0] adr, adr0;
reg [31:0]  cnt, cnt0, stride;
reg [15:0]  seed;
reg [1:0]   flags;
reg [31:0]  errors, first_adr, wclk, rclk;
reg [15:0]  first_val;
reg [15:0]  lo_byte, rdata;
reg         phase_rd;             // T: the read phase
reg [7:0]   rb [0:23];            // reply bytes
reg [4:0]   rsp_n, rsp_i;

assign rx_ready_o = (st == S_CMD) | (st == S_ARG) | (st == S_WLO) | (st == S_WHI);

// the value of the word at a byte address
function [15:0] hash16;
   input [ADDR_W-1:0] a;
   input [15:0]       sd;
   reg [31:0] x;
   begin
      x = {5'd0, a[ADDR_W-1:1]};
      x = x ^ (x << 13);
      x = x ^ (x >> 17);
      x = x ^ (x << 5);
      hash16 = x[15:0] ^ x[31:16] ^ sd;
   end
endfunction

wire [31:0] stride_b = {stride[30:0], 1'b0};          // byte increment of a step
wire [31:0] ab_adr   = {ab[3], ab[2], ab[1], ab[0]};

task reply_k;                                          // the reply is just 'k'
   begin
      rb[0] <= 8'h6B; rsp_n <= 5'd1; rsp_i <= 5'd0; st <= S_RSP;
   end
endtask

task t_finish;                                         // the reply of T
   begin
      rb[0]  <= "T";
      rb[1]  <= errors[7:0];     rb[2]  <= errors[15:8];     rb[3]  <= errors[23:16];     rb[4]  <= errors[31:24];
      rb[5]  <= first_adr[7:0];  rb[6]  <= first_adr[15:8];  rb[7]  <= first_adr[23:16];  rb[8]  <= first_adr[31:24];
      rb[9]  <= first_val[7:0];  rb[10] <= first_val[15:8];
      rb[11] <= wclk[7:0];       rb[12] <= wclk[15:8];       rb[13] <= wclk[23:16];       rb[14] <= wclk[31:24];
      rb[15] <= rclk[7:0];       rb[16] <= rclk[15:8];       rb[17] <= rclk[23:16];       rb[18] <= rclk[31:24];
      rb[19] <= 8'h6B;
      rsp_n  <= 5'd20; rsp_i <= 5'd0; st <= S_RSP;
   end
endtask

always @(posedge clk)
begin
   q_push <= 1'b0;
   if (rst)
   begin
      st <= S_CMD; busy_o <= 1'b0;
      wb_cyc_o <= 1'b0; wb_stb_o <= 1'b0; wb_we_o <= 1'b0;
      wb_adr_o <= {ADDR_W{1'b0}}; wb_dat_o <= 16'd0;
   end
   else
   begin
      case (st)
      S_CMD:
         if (rx_valid_i)
         begin
            op <= rx_data_i;
            ia <= 4'd0;
            case (rx_data_i)
            "I": begin
                    rb[0] <= ID[15:8]; rb[1] <= ID[7:0]; rb[2] <= {7'd0, calib_i}; rb[3] <= ADDR_W;
                    rb[4]  <= hit_i[7:0];   rb[5]  <= hit_i[15:8];   rb[6]  <= hit_i[23:16];   rb[7]  <= hit_i[31:24];
                    rb[8]  <= miss_i[7:0];  rb[9]  <= miss_i[15:8];  rb[10] <= miss_i[23:16];  rb[11] <= miss_i[31:24];
                    rb[12] <= evict_i[7:0]; rb[13] <= evict_i[15:8]; rb[14] <= evict_i[23:16]; rb[15] <= evict_i[31:24];
                    rb[16] <= lat_max_i[7:0]; rb[17] <= lat_max_i[15:8];
                    rb[18] <= slow_i[7:0]; rb[19] <= slow_i[15:8]; rb[20] <= slow_i[23:16]; rb[21] <= slow_i[31:24];
                    rb[22] <= 8'h6B;
                    rsp_n <= 5'd23; rsp_i <= 5'd0; st <= S_RSP;
                 end
            "W", "R": begin na <= 4'd6;  st <= S_ARG; busy_o <= 1'b1; end
            "T":      begin na <= 4'd15; st <= S_ARG; busy_o <= 1'b1; end
            default: ;                                        // an unknown byte is ignored
            endcase
         end

      S_ARG:
         if (rx_valid_i)
         begin
            ab[ia] <= rx_data_i;
            ia     <= ia + 4'd1;
            if (ia + 4'd1 == na)
               st <= S_START;
         end

      S_START:
         case (op)
         "W": begin
                 adr <= ab_adr[ADDR_W-1:0]; cnt <= {16'd0, ab[5], ab[4]};
                 if ({ab[5], ab[4]} == 16'd0) reply_k; else st <= S_WLO;
              end
         "R": begin
                 adr <= ab_adr[ADDR_W-1:0]; cnt <= {16'd0, ab[5], ab[4]};
                 if ({ab[5], ab[4]} == 16'd0) reply_k; else st <= S_RREQ;
              end
         default: begin                                       // T
                 adr  <= ab_adr[ADDR_W-1:0];  adr0 <= ab_adr[ADDR_W-1:0];
                 cnt  <= {ab[7], ab[6], ab[5], ab[4]};  cnt0 <= {ab[7], ab[6], ab[5], ab[4]};
                 stride <= {ab[11], ab[10], ab[9], ab[8]};
                 seed   <= {ab[13], ab[12]};
                 flags  <= ab[14][1:0];
                 errors <= 32'd0; first_adr <= 32'd0; first_val <= 16'd0; wclk <= 32'd0; rclk <= 32'd0;
                 phase_rd <= ab[14][0];
                 if ({ab[7], ab[6], ab[5], ab[4]} == 32'd0 || (ab[14][0] && ab[14][1])) reply_k; else st <= S_TREQ;
              end
         endcase

      // ---- W
      S_WLO:
         if (rx_valid_i) begin lo_byte <= {8'd0, rx_data_i}; st <= S_WHI; end
      S_WHI:
         if (rx_valid_i)
         begin
            wb_dat_o <= {rx_data_i, lo_byte[7:0]};
            wb_adr_o <= adr; wb_we_o <= 1'b1; wb_cyc_o <= 1'b1; wb_stb_o <= 1'b1;
            st <= S_WBUS;
         end
      S_WBUS:
         if (wb_ack_i)
         begin
            wb_cyc_o <= 1'b0; wb_stb_o <= 1'b0; wb_we_o <= 1'b0;
            adr <= adr + 2; cnt <= cnt - 32'd1;
            if (cnt == 32'd1) reply_k; else st <= S_WLO;
         end

      // ---- R
      S_RREQ:
         begin
            wb_adr_o <= adr; wb_we_o <= 1'b0; wb_cyc_o <= 1'b1; wb_stb_o <= 1'b1;
            st <= S_RBUS;
         end
      S_RBUS:
         if (wb_ack_i)
         begin
            wb_cyc_o <= 1'b0; wb_stb_o <= 1'b0;
            rdata <= wb_dat_i;
            st <= S_RLO;
         end
      S_RLO:
         if (!q_full) begin q_push <= 1'b1; q_din <= rdata[7:0]; st <= S_RHI; end
      S_RHI:
         if (!q_full)
         begin
            q_push <= 1'b1; q_din <= rdata[15:8];
            adr <= adr + 2; cnt <= cnt - 32'd1;
            if (cnt == 32'd1) reply_k; else st <= S_RREQ;
         end

      // ---- T
      S_TREQ:
         begin
            wb_adr_o <= adr; wb_cyc_o <= 1'b1; wb_stb_o <= 1'b1;
            if (!phase_rd) begin wb_we_o <= 1'b1; wb_dat_o <= hash16(adr, seed); wclk <= wclk + 32'd1; end
            else           begin wb_we_o <= 1'b0; rclk <= rclk + 32'd1; end
            st <= S_TBUS;
         end
      S_TBUS:
         begin
            if (!phase_rd) wclk <= wclk + 32'd1; else rclk <= rclk + 32'd1;
            if (wb_ack_i)
            begin
               wb_cyc_o <= 1'b0; wb_stb_o <= 1'b0; wb_we_o <= 1'b0;
               rdata <= wb_dat_i;
               if (phase_rd)
                  st <= S_TCMP;
               else
               begin
                  adr <= adr + stride_b[ADDR_W-1:0]; cnt <= cnt - 32'd1;
                  if (cnt == 32'd1)
                  begin
                     if (flags[1]) st <= S_TFIN;
                     else begin phase_rd <= 1'b1; adr <= adr0; cnt <= cnt0; st <= S_TREQ; end
                  end
                  else st <= S_TREQ;
               end
            end
         end
      S_TCMP:
         begin
            rclk <= rclk + 32'd1;
            if (rdata != hash16(adr, seed))
            begin
               errors <= errors + 32'd1;
               if (errors == 32'd0) begin first_adr <= {{(32-ADDR_W){1'b0}}, adr}; first_val <= rdata; end
            end
            adr <= adr + stride_b[ADDR_W-1:0]; cnt <= cnt - 32'd1;
            if (cnt == 32'd1) st <= S_TFIN; else st <= S_TREQ;
         end
      S_TFIN:
         t_finish;

      // ---- the reply
      S_RSP:
         if (rsp_i == rsp_n) begin st <= S_CMD; busy_o <= 1'b0; end
         else if (!q_full) begin q_push <= 1'b1; q_din <= rb[rsp_i]; rsp_i <= rsp_i + 5'd1; end

      default: st <= S_CMD;
      endcase
   end
end

endmodule
