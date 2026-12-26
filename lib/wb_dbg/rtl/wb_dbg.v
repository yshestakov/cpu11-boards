// SPDX-License-Identifier: MIT
//______________________________________________________________________________
//
// wb_dbg - debug module of the PDP-11 SoCs, stage 2 (docs/wb-dbg.md, docs/gdb-plan.md)
//
// Sits on the master path between a CPU adapter and wb_intercon. It serves some of the CPU's own bus cycles and owns the bus while the
// CPU is parked:
//
//   - the reads of vector 14 and 16 (BPT / trace trap) are answered by the module (entry into its window, PSW 340), RAM is not read;
//   - the CPU's writes pass through to RAM and the module keeps the last two (address, data): the trap pushes PSW and PC before it
//     reads the vector (measured on the vm2, TRAP_PUSH_FIRST = 1), so they are the frame;
//   - the CPU is parked in a loop (BR .) inside the window; registers are read and written by making it execute injected
//     instructions (MOV Rn,@#capture / MOV #value,Rn), every one at its own slot with a branch back, completion = the next fetch
//     of the parked loop; the fetches of the window never reach the bus;
//   - memory is read and written by the module's own bus master (physical byte addresses, own timeout);
//   - resume = an injected RTT; its two pops (PC, PSW) are answered by sequence: the first and second read outside the window; a step
//     sets T in the PSW of the second pop.
//
// RUN (step-and-compare): the program runs with T = 1; at every trace entry the module compares the PC with the execution comparators and
// the sticky hit of the data comparators (cycles of the program that passed through the module) and either stops, or resumes by itself.
// A BPT in the program is told from a trace entry by the word at the previous PC (read through the master port).
//
// Free run (RESUME): a data comparator hit raises the debug interrupt (priority 7), the CPU stops at the next instruction boundary below priority 7
// with reason WATCH; execution comparators need RUN.
//
// Not in this stage: Without RUN the module starts to debug
// at the first BPT of the program. The transport is a byte stream (frames of docs/wb-dbg.md section 2).
//______________________________________________________________________________
//
module wb_dbg #(
   parameter [21:0] DBG_WIN = 22'o17774000,   // base of the 512 byte window
   parameter [11:0] DBG_VEC = 12'o310,        // vector of the debug interrupt (HALT of a free running program), priority 7 in the VIC
   parameter        MEM_TIMEOUT  = 1024,      // clocks, access timeout of the master port
   parameter        PARK_TIMEOUT = 4096,      // clocks an injected instruction may take
   parameter        IDLE_CLKS    = 400000,    // clocks without a byte that end a frame in progress (4 ms at 100 MHz)
   parameter        TX_GAP       = 0          // clocks between the bytes sent: a multiplexer channel has a FIFO of 64 bytes and drops what does not fit,
                                              // a response of 68 bytes must not be written faster than the link drains it (wb_soc: one link byte time)
)(
   input                clk,
   input                rst,

   // the CPU (adapter) side: this module is a Wishbone slave of the CPU
   input  [21:0]        cpu_adr_i,
   input  [15:0]        cpu_dat_i,
   output [15:0]        cpu_dat_o,
   input                cpu_cyc_i,
   input                cpu_stb_i,
   input                cpu_we_i,
   input  [1:0]         cpu_sel_i,
   output               cpu_ack_o,

   // the bus side: this module is the master of the interconnect
   output [21:0]        bus_adr_o,
   output [15:0]        bus_dat_o,
   input  [15:0]        bus_dat_i,
   output               bus_cyc_o,
   output               bus_stb_o,
   output               bus_we_o,
   output [1:0]         bus_sel_o,
   input                bus_ack_i,

   // the debug interrupt: a request line to the VIC and its acknowledge
   output reg           dbg_irq_o,
   input                dbg_iack_i,

   // the transport: a byte stream to and from the host
   input  [7:0]         rx_data_i,
   input                rx_valid_i,
   output               rx_ready_o,
   output reg [7:0]     tx_data_o,
   output reg           tx_valid_o,
   input                tx_ready_i
);

//______________________________________________________________________________
//
// Constants of the protocol (docs/wb-dbg.md)
//
localparam [7:0] STX = 8'h02;
localparam [7:0] CMD_READ_REG = 8'h01, CMD_WRITE_REG = 8'h02, CMD_READ_MEM = 8'h03, CMD_WRITE_MEM = 8'h04, CMD_ID = 8'h7F;
localparam [7:0] ST_OK = 8'h00, ST_BADCMD = 8'h01, ST_BUSY = 8'h02, ST_BUSERR = 8'h03, ST_NOCPU = 8'h04, ST_BADREG = 8'h05;
localparam [7:0] R_ID = 8'h00, R_CTRL = 8'h01, R_STATUS = 8'h02, R_PC = 8'h03, R_PSW = 8'h04, R_SP = 8'h05, R_R0 = 8'h08, R_R5 = 8'h0D,
                 R_HIT = 8'h20, R_FRAME_PSW = 8'h21, R_FRAME_SP = 8'h22;
localparam [2:0] REASON_NONE = 3'd0, REASON_HALT = 3'd1, REASON_STEP = 3'd2, REASON_BPT = 3'd3, REASON_BREAK = 3'd4, REASON_WATCH = 3'd5;
localparam N_CMP = 4;

localparam [21:0] P_ADR  = DBG_WIN + 22'o400;      // the parked loop
localparam [15:0] P16    = P_ADR[15:0];
localparam [15:0] CAP16  = DBG_WIN[15:0];          // the capture register, as the CPU's 16 bit address

//______________________________________________________________________________
//
// The CPU side: classification of the cycle
//
wire        cpu_req   = cpu_cyc_i & cpu_stb_i;
reg         enable;                                // CTRL.ENABLE
reg  [2:0]  cs;                                    // the CPU side state
localparam [2:0] CS_PASS = 3'd0, CS_VEC = 3'd1, CS_ENTER = 3'd2, CS_PARK = 3'd3, CS_POP1 = 3'd4, CS_POP2 = 3'd5;

wire        win_hit   = enable & (cpu_adr_i[21:9] == DBG_WIN[21:9]);
wire        dbg_v_hit = enable & ~cpu_we_i & (cpu_adr_i == {10'd0, DBG_VEC});          // the vector of the debug interrupt
wire        vec14_hit = (enable & ~cpu_we_i & (cpu_adr_i == 22'o14)) | dbg_v_hit;
wire        vec16_hit = (enable & ~cpu_we_i & (cpu_adr_i == 22'o16)) | (enable & ~cpu_we_i & (cpu_adr_i == {10'd0, DBG_VEC} + 22'd2));
wire        pop_hit   = ((cs == CS_POP1) | (cs == CS_POP2)) & ~win_hit & ~cpu_we_i;
wire        local_hit = win_hit | vec14_hit | vec16_hit | pop_hit;

wire        at_p      = win_hit & (cpu_adr_i[8:0] == 9'o400);
wire        at_cap    = win_hit & (cpu_adr_i[8:0] == 9'o000);
wire        in_slots  = win_hit & (cpu_adr_i[8:7] == 2'b01);              // 0o200 .. 0o377
wire [2:0]  hit_slot  = cpu_adr_i[6:4];
wire [3:0]  hit_word  = cpu_adr_i[3:0];

reg         lack;                                  // acknowledge of a local cycle
reg  [15:0] ldat_q;                                // data of the local cycle
reg         bus_owned;                             // the module masters the bus
wire        ev_local  = cpu_req & local_hit & ~lack;                      // a local cycle starts
wire        pass_ack  = bus_ack_i & ~bus_owned & cpu_req & ~local_hit;
wire        ev_ack    = (lack | pass_ack) & cpu_req;

assign cpu_ack_o = lack | pass_ack;
assign cpu_dat_o = lack ? ldat_q : bus_dat_i;

//
// Pass through to the bus, or the master port of the module
//
reg         m_cyc;
reg  [21:0] m_adr;
reg  [15:0] m_dat;
reg         m_we;
reg  [1:0]  m_sel;
wire        fwd = cpu_req & ~local_hit & ~bus_owned;
assign bus_adr_o = bus_owned ? m_adr : cpu_adr_i;
assign bus_dat_o = bus_owned ? m_dat : cpu_dat_i;
assign bus_cyc_o = bus_owned ? m_cyc : (fwd & cpu_cyc_i);
assign bus_stb_o = bus_owned ? m_cyc : (fwd & cpu_stb_i);
assign bus_we_o  = bus_owned ? m_we  : cpu_we_i;
assign bus_sel_o = bus_owned ? m_sel : cpu_sel_i;

//
// History of the CPU's writes: the last two (address, data)
//
reg [21:0]  h0_adr, h1_adr;
reg [15:0]  h0_dat, h1_dat;

//______________________________________________________________________________
//
// The program's registers and the injection
//
reg [15:0]  pc_reg, psw_reg, sp_raw, frame_psw;
reg [15:0]  r_cap;                                 // captured by the CPU's write to the window
reg         step_flag;                             // the host asked for a step
reg [2:0]   reason;
reg         sp_set_v;                              // the host wrote SP
reg         run_active;                            // RUN: the module resumes by itself until it stops
reg         halt_flag;                             // the host asked to stop a RUN
reg [15:0]  prev_pc;                               // PC the program was resumed at (RUN)
reg         first_entry;                           // RUN: no instruction has run since the resume
reg [15:0]  tent_pc, tent_psw, tent_sp;            // the frame as the last two writes before the vector read (CPUs that push first)
reg         via_dbg;                               // the entry came through the debug interrupt vector
reg [1:0]   vec_writes;                            // writes of the CPU between the vector read and the first fetch of the parked loop (CPUs that read the vector first)
reg [15:0]  step_pc;                               // PC at the start of a STEP
reg [2:0]   pair_cnt;                              // pairs of back to back writes of the program since the resume: a trap or interrupt entry pushes two words in a row
reg         prev_w;                                // the last cycle of the program was a write
reg         step_stall;                            // the trace entry of a STEP came before the instruction (an interrupt returned with T set): retry
reg [1:0]   rs;                                    // RUN state
localparam [1:0] RS_IDLE = 2'd0, RS_EVAL = 2'd1, RS_BPTW = 2'd2, RS_STALL = 2'd3;
reg [7:0]   hit_idx;                               // comparator that stopped the CPU
reg [21:0]  hit_addr;
reg         fr_v;                                  // free run: a data comparator has fired and the debug interrupt is on its way
reg [1:0]   fr_idx;
reg [21:0]  fr_addr;
reg         entering;                              // the debug interrupt has been acknowledged: its own pushes are not the program's cycles
reg [21:0]  cmp_addr [0:N_CMP-1];
reg [7:0]   cmp_ctrl [0:N_CMP-1];                  // bit 0 enable, 2:1 type (0 exec, 1 write, 2 read, 3 access), 7:4 log2 of the length
reg         sticky_v;                              // a data comparator matched a cycle of the program
reg [1:0]   sticky_idx;
reg [21:0]  sticky_a;
reg         wh0_v, wh1_v;                          // hits on the last two writes (they may be the frame of the trap)
reg [1:0]   wh0_idx, wh1_idx;
reg [21:0]  wh0_a, wh1_a;
reg [15:0]  sp_set;

reg         inj_go;                                // serve BR to the slot at the parked loop
reg         inj_entered;                           // the CPU has fetched the slot
reg         inj_done;                              // pulse
reg         inj_start;                             // pulse from the transport
reg         inj_wr;
reg [2:0]   inj_n;
reg [15:0]  inj_val;
reg [2:0]   slot;
reg         rtt_go;                                // serve RTT at the parked loop
reg         resume_req;                            // pulse from the transport

wire [15:0] s16     = CAP16 + 16'o200 + {9'd0, slot, 4'o0};
wire [15:0] slot_w0 = inj_wr ? (16'o012700 | {13'd0, inj_n}) : (16'o010037 | {7'd0, inj_n, 6'd0});
wire [15:0] slot_w1 = inj_wr ? inj_val : CAP16;
wire [15:0] d_back  = P16 - (s16 + 16'd6);                                // BR at the slot back to the parked loop
wire [15:0] slot_w2 = 16'o000400 | {8'd0, d_back[8:1]};
wire [15:0] d_go    = s16 - (P16 + 16'd2);                                // BR from the parked loop to the slot
wire [15:0] p_go    = 16'o000400 | {8'd0, d_go[8:1]};

wire        parked   = (cs == CS_PARK) & ~rtt_go & ~resume_req & ~run_active & ~step_stall;

// the comparators
function [21:0] map16(input [15:0] a);                  // the 16 bit address of the program as a physical one (MMU off)
   map16 = (a >= 16'o160000) ? (22'o17760000 + {6'd0, a} - 22'o160000) : {6'd0, a};
endfunction

reg [N_CMP-1:0] data_hit;                               // the cycle that is being acknowledged matches
reg [N_CMP-1:0] exec_hit;                               // the PC matches an execution comparator
integer ci;
reg [21:0] ba0, ba1;
always @* begin
   ba0 = {cpu_adr_i[21:1], 1'b0};
   ba1 = {cpu_adr_i[21:1], 1'b1};
   for (ci = 0; ci < N_CMP; ci = ci + 1)
   begin
      data_hit[ci] = cmp_ctrl[ci][0] & (cmp_ctrl[ci][2:1] != 2'd0)
                   & ((cmp_ctrl[ci][2:1] == 2'd3) | (cmp_ctrl[ci][2:1] == (cpu_we_i ? 2'd1 : 2'd2)))
                   & ((cpu_sel_i[0] & ((ba0 >> cmp_ctrl[ci][7:4]) == (cmp_addr[ci] >> cmp_ctrl[ci][7:4])))
                    | (cpu_sel_i[1] & ((ba1 >> cmp_ctrl[ci][7:4]) == (cmp_addr[ci] >> cmp_ctrl[ci][7:4]))));
      exec_hit[ci] = cmp_ctrl[ci][0] & (cmp_ctrl[ci][2:1] == 2'd0)
                   & ((map16(pc_reg) >> cmp_ctrl[ci][7:4]) == (cmp_addr[ci] >> cmp_ctrl[ci][7:4]));
   end
end
wire        any_data_hit = |data_hit;
wire [1:0]  data_idx = data_hit[0] ? 2'd0 : data_hit[1] ? 2'd1 : data_hit[2] ? 2'd2 : 2'd3;
wire [1:0]  exec_idx = exec_hit[0] ? 2'd0 : exec_hit[1] ? 2'd1 : exec_hit[2] ? 2'd2 : 2'd3;
wire        prog_cycle = ev_ack & ~local_hit & run_active & (cs == CS_PASS);

reg [15:0]  ldat;
always @* begin
   ldat = 16'o000777;                              // BR . : whatever is not listed
   if (vec14_hit)
      ldat = P16;
   else if (vec16_hit)
      ldat = 16'o000340;
   else if (pop_hit)
      ldat = (cs == CS_POP1) ? pc_reg : (psw_reg | (step_flag ? 16'o000020 : 16'o000000));
   else if (at_p)
      ldat = rtt_go ? 16'o000006 : ((inj_go & ~inj_entered) ? p_go : 16'o000777);
   else if (in_slots & inj_go & (hit_slot == slot))
      case (hit_word[3:1])
      3'd0:    ldat = slot_w0;
      3'd1:    ldat = slot_w1;
      3'd2:    ldat = slot_w2;
      default: ldat = 16'o000777;
      endcase
end

// the frame of a trap: a CPU that pushes first (vm2, vm3, t11) has written it before the vector read, a CPU that reads the vector first (f11)
// writes it after; the module takes the two writes after the read if there were two, the two before it otherwise
wire        f_post = (vec_writes == 2'd2);
wire [15:0] f_pc   = f_post ? h0_dat : tent_pc;
wire [15:0] f_psw  = f_post ? h1_dat : tent_psw;
wire [15:0] f_sp   = f_post ? h0_adr[15:0] : tent_sp;

wire fetch_p    = ev_local & at_p & ~cpu_we_i;
wire fetch_slot = ev_local & in_slots & ~cpu_we_i & inj_go & (hit_slot == slot) & (hit_word == 4'd0);
wire write_cap  = ev_local & at_cap & cpu_we_i;

//______________________________________________________________________________
//
// The transport
//
localparam [3:0] TS_STX = 0, TS_CMD = 1, TS_LEN = 2, TS_PAY = 3, TS_CKS = 4, TS_EXEC = 5, TS_INJW = 6, TS_MEMS = 7, TS_MEMW = 8, TS_TX = 9;
reg [3:0]   ts;
reg [7:0]   cmd, len, sum, pi;
reg [7:0]   rxb [0:63];
reg [7:0]   txb [0:71];
reg [7:0]   tl, ti;                                // length of the payload, index in the frame
reg [7:0]   tsum;
reg [15:0]  gap;
reg [31:0]  idle;
reg [31:0]  tmo;
reg [1:0]   pend;                                  // what to do when the injection is done
localparam [1:0] PEND_READ = 2'd0, PEND_OK = 2'd1, PEND_RESUME = 2'd2;
reg [21:0]  maddr;
reg [7:0]   mcnt, mi;
reg         mgo, mdone, merr;
reg [15:0]  mrd;
reg         mtimeout;
reg         mwait;

wire [7:0]  rreg   = rxb[0];
wire [31:0] wval   = {rxb[4], rxb[3], rxb[2], rxb[1]};
wire        rx_take = rx_valid_i & rx_ready_o;
assign      rx_ready_o = (ts <= TS_CKS);

wire [31:0] status = {mtimeout, 15'd0, hit_idx, 2'd0, (inj_go | rtt_go), reason, ~parked & enable, parked};

reg [31:0]  rv;                                    // value of a register read
reg         rok;
always @* begin
   rv = 32'd0; rok = 1'b1;
   case (rreg)
   R_ID:        rv = 32'h44424731;
   R_CTRL:      rv = {31'd0, enable};
   R_STATUS:    rv = status;
   R_PC:        rv = {16'd0, pc_reg};
   R_PSW:       rv = {16'd0, psw_reg};
   R_SP:        rv = {16'd0, sp_set_v ? sp_set : sp_raw + 16'd4};
   R_HIT:       rv = {10'd0, hit_addr};
   R_FRAME_PSW: rv = {16'd0, frame_psw};
   R_FRAME_SP:  rv = {16'd0, sp_raw};
   default:
   begin
      rok = ((rreg >= R_R0) & (rreg <= R_R5)) | (rreg[7:3] == 5'b00010);        // R0..R5, comparators 0x10..0x17
      if (rreg[7:3] == 5'b00010)
         rv = rreg[0] ? {24'd0, cmp_ctrl[rreg[2:1]]} : {10'd0, cmp_addr[rreg[2:1]]};
   end
   endcase
end

task respond(input [7:0] st, input [7:0] n);
   begin
      txb[0] <= st; txb[1] <= n; tl <= n; ti <= 8'd0; ts <= TS_TX;
   end
endtask

task start_inj(input w, input [2:0] n, input [15:0] v, input [1:0] p);
   begin
      inj_wr <= w; inj_n <= n; inj_val <= v; inj_start <= 1'b1; pend <= p; tmo <= 32'd0; ts <= TS_INJW;
   end
endtask

always @(posedge clk or posedge rst)
begin
   if (rst)
   begin
      lack <= 1'b0; ldat_q <= 16'd0; cs <= CS_PASS; enable <= 1'b0;
      pc_reg <= 16'd0; psw_reg <= 16'd0; sp_raw <= 16'd0; frame_psw <= 16'd0; r_cap <= 16'd0;
      h0_adr <= 22'd0; h1_adr <= 22'd0; h0_dat <= 16'd0; h1_dat <= 16'd0;
      inj_go <= 1'b0; inj_entered <= 1'b0; inj_done <= 1'b0; inj_start <= 1'b0; inj_wr <= 1'b0; inj_n <= 3'd0; inj_val <= 16'd0;
      slot <= 3'd0; rtt_go <= 1'b0; resume_req <= 1'b0; step_flag <= 1'b0; reason <= REASON_NONE; sp_set_v <= 1'b0; sp_set <= 16'd0;
      ts <= TS_STX; cmd <= 8'd0; len <= 8'd0; sum <= 8'd0; pi <= 8'd0; tl <= 8'd0; ti <= 8'd0; tsum <= 8'd0; gap <= 16'd0; idle <= 32'd0; tmo <= 32'd0;
      pend <= PEND_READ; maddr <= 22'd0; mcnt <= 8'd0; mi <= 8'd0; mgo <= 1'b0; mdone <= 1'b0; merr <= 1'b0; mrd <= 16'd0;
      mtimeout <= 1'b0; mwait <= 1'b0; bus_owned <= 1'b0; m_cyc <= 1'b0; m_adr <= 22'd0; m_dat <= 16'd0; m_we <= 1'b0; m_sel <= 2'd0;
      tx_data_o <= 8'd0; tx_valid_o <= 1'b0;
      dbg_irq_o <= 1'b0; run_active <= 1'b0; halt_flag <= 1'b0; prev_pc <= 16'd0; first_entry <= 1'b0; tent_pc <= 16'd0; tent_psw <= 16'd0; tent_sp <= 16'd0; via_dbg <= 1'b0; vec_writes <= 2'd0; step_pc <= 16'd0; pair_cnt <= 3'd0; prev_w <= 1'b0; step_stall <= 1'b0; rs <= RS_IDLE; hit_idx <= 8'd0; hit_addr <= 22'd0; fr_v <= 1'b0; fr_idx <= 2'd0; fr_addr <= 22'd0; entering <= 1'b0;
      sticky_v <= 1'b0; sticky_idx <= 2'd0; sticky_a <= 22'd0; wh0_v <= 1'b0; wh1_v <= 1'b0; wh0_idx <= 2'd0; wh1_idx <= 2'd0;
      wh0_a <= 22'd0; wh1_a <= 22'd0;
      for (ci = 0; ci < N_CMP; ci = ci + 1)
      begin
         cmp_addr[ci] <= 22'd0; cmp_ctrl[ci] <= 8'd0;
      end
   end
   else
   begin
      inj_done <= 1'b0;
      inj_start <= 1'b0;
      resume_req <= 1'b0;
      if (dbg_iack_i | (cs == CS_PARK))
         dbg_irq_o <= 1'b0;
      mgo <= 1'b0;
      mdone <= 1'b0;
      merr <= 1'b0;

      //
      // The CPU side
      //
      lack <= ev_local;
      if (ev_local)
         ldat_q <= ldat;

      if (ev_ack & cpu_we_i & ~local_hit)
      begin
         h1_adr <= h0_adr;  h1_dat <= h0_dat;
         h0_adr <= cpu_adr_i; h0_dat <= cpu_dat_i;
      end
      if (ev_ack & ~local_hit & (cs == CS_PASS))
      begin
         prev_w <= cpu_we_i;
         if (cpu_we_i & prev_w & (pair_cnt != 3'd7))
            pair_cnt <= pair_cnt + 3'd1;                  // the second of two writes in a row: a trap or interrupt entry
      end

      // free run: the first data comparator hit raises the debug interrupt (the instruction ends, the interrupt is taken below priority 7)
      if (dbg_iack_i)
         entering <= 1'b1;
      if (ev_ack & ~local_hit & (cs == CS_PASS) & enable & ~run_active & ~step_flag & ~dbg_irq_o & ~entering & any_data_hit & ~fr_v)
      begin
         fr_v <= 1'b1; fr_idx <= data_idx; fr_addr <= cpu_adr_i;
         dbg_irq_o <= 1'b1;
      end

      // hits of the data comparators: a read is a hit at once, a write only when it is not one of the last two writes of the
      // program (the frame pushed by the trap would be a hit on a watched stack)
      if (prog_cycle & cpu_we_i)
      begin
         wh1_v <= wh0_v; wh1_idx <= wh0_idx; wh1_a <= wh0_a;
         wh0_v <= any_data_hit; wh0_idx <= data_idx; wh0_a <= cpu_adr_i;
         if (wh1_v & ~sticky_v)
         begin
            sticky_v <= 1'b1; sticky_idx <= wh1_idx; sticky_a <= wh1_a;
         end
      end
      else if (prog_cycle & any_data_hit & ~sticky_v)
      begin
         sticky_v <= 1'b1; sticky_idx <= data_idx; sticky_a <= cpu_adr_i;
      end

      if (inj_start)
      begin
         inj_go <= 1'b1;
         slot <= slot + 3'd1;
      end

      case (cs)
      CS_PASS:
         if (ev_local & vec14_hit)
         begin                                     // a trap enters: remember the two writes before the read, count the writes after it
            tent_pc  <= h0_dat;
            tent_psw <= h1_dat;
            tent_sp  <= h0_adr[15:0];
            via_dbg  <= dbg_v_hit;
            vec_writes <= 2'd0;
            cs <= CS_VEC;
         end
      CS_VEC, CS_ENTER:                            // the first fetch at the parked loop ends the entry; the order of the vector reads and of the pushes is the CPU's
      begin
         if (ev_ack & cpu_we_i & ~local_hit & (vec_writes != 2'd3))
            vec_writes <= vec_writes + 2'd1;
         if (fetch_p)
         begin
            cs <= CS_PARK;
            // the pipeline of write hits: a CPU that pushed first has the two pushes in it (they are not the program's: dropped); a CPU that pushes after
            // the vector read has only the program's own writes in it, they are real hits
            wh0_v <= 1'b0; wh1_v <= 1'b0;
            if (f_post & ~sticky_v)
            begin
               if (wh1_v)
               begin
                  sticky_v <= 1'b1; sticky_idx <= wh1_idx; sticky_a <= wh1_a;
               end
               else if (wh0_v)
               begin
                  sticky_v <= 1'b1; sticky_idx <= wh0_idx; sticky_a <= wh0_a;
               end
            end
            sp_raw    <= f_sp;
            frame_psw <= f_psw;
            psw_reg   <= f_psw & 16'o177757;       // the T bit is the debugger's business
            pc_reg    <= f_pc;
            fr_v <= 1'b0; entering <= 1'b0;
            if (via_dbg)
            begin                                  // the debug interrupt: the PC is the one to continue at; a data comparator or the host asked for it
               if (fr_v)
               begin
                  reason <= REASON_WATCH; hit_idx <= {6'd0, fr_idx}; hit_addr <= fr_addr;
               end
               else
               begin
                  reason <= REASON_HALT; hit_idx <= 8'd0;
               end
            end
            else if (~step_flag)
            begin                                  // free run: a BPT, reported at its own address
               reason  <= REASON_BPT;
               pc_reg  <= f_pc - 16'd2;
            end
            else if (~run_active)
               reason  <= REASON_STEP;
            step_stall <= step_flag & ~run_active & ~via_dbg & (pair_cnt >= (f_post ? 3'd1 : 3'd2)) & (f_pc == step_pc);
            if (run_active)
               rs <= RS_EVAL;
            else if (step_flag & ~via_dbg & (pair_cnt >= (f_post ? 3'd1 : 3'd2)) & (f_pc == step_pc))
               rs <= RS_STALL;
         end
      end
      CS_PARK:
      begin
         if (write_cap)
            r_cap <= cpu_dat_i;
         if (fetch_slot)
            inj_entered <= 1'b1;
         if (fetch_p & inj_entered)
         begin                                     // back in the parked loop: the injected instruction has been executed
            inj_entered <= 1'b0;
            inj_go <= 1'b0;
            inj_done <= 1'b1;
         end
         if (fetch_p & rtt_go)
         begin                                     // the RTT is being fetched: its pops follow
            rtt_go <= 1'b0;
            cs <= CS_POP1;
         end
         if (resume_req)
            rtt_go <= 1'b1;
      end
      CS_POP1:                                     // the state changes when the acknowledge cycle ends: until then the cycle is still local
         if (lack & pop_hit)
            cs <= CS_POP2;
      CS_POP2:
         if (lack & pop_hit)
            cs <= CS_PASS;
      default:
         cs <= CS_PASS;
      endcase

      //
      // RUN: at every trace entry compare, then stop or resume
      //
      case (rs)
      RS_EVAL:
      begin
         first_entry <= 1'b0;
         if (halt_flag)
         begin
            reason <= REASON_HALT; hit_idx <= 8'd0; run_active <= 1'b0; halt_flag <= 1'b0; rs <= RS_IDLE;
         end
         else if (first_entry && pc_reg == prev_pc)
         begin                                     // the trace entry came before any instruction (an interrupt returned with T set): not a stop
            first_entry <= 1'b1; resume_req <= 1'b1; rs <= RS_IDLE;
         end
         else if (sticky_v)
         begin
            reason <= REASON_WATCH; hit_idx <= {6'd0, sticky_idx}; hit_addr <= sticky_a; sticky_v <= 1'b0;
            run_active <= 1'b0; rs <= RS_IDLE;
         end
         else if (|exec_hit)
         begin
            reason <= REASON_BREAK; hit_idx <= {6'd0, exec_idx}; hit_addr <= map16(pc_reg);
            run_active <= 1'b0; rs <= RS_IDLE;
         end
         else if (pc_reg == prev_pc + 16'd2)
         begin                                     // a one word instruction: was it a BPT? read the word
            m_adr <= map16(prev_pc); m_we <= 1'b0; m_sel <= 2'b11; mgo <= 1'b1; rs <= RS_BPTW;
         end
         else
         begin
            prev_pc <= pc_reg; resume_req <= 1'b1; rs <= RS_IDLE;
         end
      end
      RS_BPTW:
         if (mdone)
         begin
            if (~merr && mrd == 16'o000003)
            begin
               reason <= REASON_BPT; hit_idx <= 8'd0; pc_reg <= pc_reg - 16'd2; run_active <= 1'b0;
            end
            else
            begin
               prev_pc <= pc_reg; resume_req <= 1'b1;
            end
            rs <= RS_IDLE;
         end
      RS_STALL:
      begin                                        // the instruction has not run: step again (T stays set)
         step_stall <= 1'b0; pair_cnt <= 3'd0; resume_req <= 1'b1; rs <= RS_IDLE;
      end
      RS_IDLE:
         ;                                         // (RS_EVAL is entered by the CPU side above)
      default:
         rs <= RS_IDLE;
      endcase

      //
      // The master port
      //
      if (mgo)
         mwait <= 1'b1;
      if (mwait & ~bus_owned & ~(cpu_req & ~local_hit))
      begin                                        // the bus is free
         bus_owned <= 1'b1; m_cyc <= 1'b1;
         mwait <= 1'b0;
         tmo <= 32'd0;
      end
      if (bus_owned)
      begin
         tmo <= tmo + 32'd1;
         if (bus_ack_i)
         begin
            mrd <= bus_dat_i; m_cyc <= 1'b0; bus_owned <= 1'b0; mdone <= 1'b1; mtimeout <= 1'b0;
         end
         else if (tmo >= MEM_TIMEOUT)
         begin
            m_cyc <= 1'b0; bus_owned <= 1'b0; mdone <= 1'b1; merr <= 1'b1; mtimeout <= 1'b1;
         end
      end

      //
      // The transport
      //
      if (ts >= TS_CMD && ts <= TS_CKS && ~rx_take)
      begin
         idle <= idle + 32'd1;
         if (idle >= IDLE_CLKS)
            ts <= TS_STX;
      end

      case (ts)
      TS_STX:
         if (rx_take && rx_data_i == STX)
         begin
            ts <= TS_CMD; idle <= 32'd0;
         end
      TS_CMD:
         if (rx_take)
         begin
            cmd <= rx_data_i; sum <= rx_data_i; ts <= TS_LEN; idle <= 32'd0;
         end
      TS_LEN:
         if (rx_take)
         begin
            len <= rx_data_i; sum <= sum + rx_data_i; pi <= 8'd0; idle <= 32'd0;
            ts <= (rx_data_i > 8'd64) ? TS_STX : (rx_data_i == 8'd0) ? TS_CKS : TS_PAY;
         end
      TS_PAY:
         if (rx_take)
         begin
            rxb[pi[5:0]] <= rx_data_i; sum <= sum + rx_data_i; pi <= pi + 8'd1; idle <= 32'd0;
            if (pi + 8'd1 == len)
               ts <= TS_CKS;
         end
      TS_CKS:
         if (rx_take)
            ts <= ((sum + rx_data_i) & 8'hFF) == 8'd0 ? TS_EXEC : TS_STX;

      TS_EXEC:
         case (cmd)
         CMD_ID:
         begin
            txb[2] <= "D"; txb[3] <= "B"; txb[4] <= "G"; txb[5] <= "1"; txb[6] <= 8'd1; txb[7] <= N_CMP; txb[8] <= 8'd0; txb[9] <= 8'd0;
            respond(ST_OK, 8'd8);
         end
         CMD_READ_REG:
            if (len != 8'd1)
               respond(ST_BADCMD, 8'd0);
            else if (~rok)
               respond(ST_BADREG, 8'd0);
            else if (rreg >= R_R0 && rreg <= R_R5)
            begin                                  // R0..R5: through the CPU
               if (~parked)
                  respond(ST_BUSY, 8'd0);
               else
                  start_inj(1'b0, rreg[2:0], 16'd0, PEND_READ);
            end
            else if ((rreg == R_PC || rreg == R_PSW || rreg == R_SP) && ~parked)
               respond(ST_BUSY, 8'd0);
            else
            begin
               txb[2] <= rv[7:0]; txb[3] <= rv[15:8]; txb[4] <= rv[23:16]; txb[5] <= rv[31:24];
               respond(ST_OK, 8'd4);
            end
         CMD_WRITE_REG:
            if (len != 8'd5)
               respond(ST_BADCMD, 8'd0);
            else if (rreg == R_CTRL)
            begin
               enable <= wval[0];
               if (wval[5])
               begin
                  reason <= REASON_NONE; halt_flag <= 1'b0;
               end
               if (wval[1] & run_active)
                  halt_flag <= 1'b1;                // stops a RUN at its next trace entry
               else if (wval[1] & (cs == CS_PASS) & ~step_flag & wval[0])
                  dbg_irq_o <= 1'b1;                // free run: the debug interrupt (taken below priority 7)                // stops a RUN at its next trace entry
               if ((wval[2] | wval[3] | wval[4]) & parked)
               begin
                  step_flag <= wval[3] | wval[4];
                  run_active <= wval[4]; halt_flag <= 1'b0; prev_pc <= pc_reg; first_entry <= wval[4]; step_pc <= pc_reg; pair_cnt <= 3'd0; fr_v <= 1'b0;
                  sticky_v <= 1'b0; wh0_v <= 1'b0; wh1_v <= 1'b0;
                  if (sp_set_v)
                  begin
                     sp_set_v <= 1'b0;
                     start_inj(1'b1, 3'd6, sp_set - 16'd4, PEND_RESUME);
                  end
                  else
                  begin
                     resume_req <= 1'b1;
                     respond(ST_OK, 8'd0);
                  end
               end
               else
                  respond(ST_OK, 8'd0);
            end
            else if (rreg[7:3] == 5'b00010)
            begin                                  // comparators
               if (rreg[0])
                  cmp_ctrl[rreg[2:1]] <= wval[7:0];
               else
                  cmp_addr[rreg[2:1]] <= wval[21:0];
               respond(ST_OK, 8'd0);
            end
            else if (rreg != R_PC && rreg != R_PSW && rreg != R_SP && ~(rreg >= R_R0 && rreg <= R_R5))
               respond(ST_BADREG, 8'd0);
            else if (~parked)
               respond(ST_BUSY, 8'd0);
            else if (rreg == R_PC)
            begin
               pc_reg <= wval[15:0]; respond(ST_OK, 8'd0);
            end
            else if (rreg == R_PSW)
            begin
               psw_reg <= wval[15:0]; respond(ST_OK, 8'd0);
            end
            else if (rreg == R_SP)
            begin
               sp_set <= wval[15:0]; sp_set_v <= 1'b1; respond(ST_OK, 8'd0);
            end
            else
               start_inj(1'b1, rreg[2:0], wval[15:0], PEND_OK);
         CMD_READ_MEM:
            if (len != 8'd4 || rxb[3] == 8'd0 || rxb[3] > 8'd64)
               respond(ST_BADCMD, 8'd0);
            else if (~parked)
               respond(ST_BUSY, 8'd0);
            else
            begin
               maddr <= {rxb[2][5:0], rxb[1], rxb[0]}; mcnt <= rxb[3]; mi <= 8'd0; ts <= TS_MEMS;
            end
         CMD_WRITE_MEM:
            if (len < 8'd4)
               respond(ST_BADCMD, 8'd0);
            else if (~parked)
               respond(ST_BUSY, 8'd0);
            else
            begin
               maddr <= {rxb[2][5:0], rxb[1], rxb[0]}; mcnt <= len - 8'd3; mi <= 8'd0; ts <= TS_MEMS;
            end
         default:
            respond(ST_BADCMD, 8'd0);
         endcase

      TS_INJW:
      begin
         tmo <= tmo + 32'd1;
         if (inj_done)
         begin
            case (pend)
            PEND_READ:
            begin
               txb[2] <= r_cap[7:0]; txb[3] <= r_cap[15:8]; txb[4] <= 8'd0; txb[5] <= 8'd0;
               respond(ST_OK, 8'd4);
            end
            PEND_RESUME:
            begin
               resume_req <= 1'b1; respond(ST_OK, 8'd0);
            end
            default:
               respond(ST_OK, 8'd0);
            endcase
         end
         else if (tmo >= PARK_TIMEOUT)
         begin
            inj_go <= 1'b0; inj_entered <= 1'b0;
            respond(ST_NOCPU, 8'd0);
         end
      end

      TS_MEMS:
         if (mi == mcnt)
         begin
            if (cmd == CMD_READ_MEM)
               respond(ST_OK, mcnt);
            else
               respond(ST_OK, 8'd0);
         end
         else
         begin
            m_adr <= (cmd == CMD_READ_MEM) ? ((maddr + {14'd0, mi}) & ~22'd1) : (maddr + {14'd0, mi});
            m_we <= (cmd == CMD_WRITE_MEM);
            m_sel <= (cmd == CMD_READ_MEM) ? 2'b11 : ((maddr[0] ^ mi[0]) ? 2'b10 : 2'b01);
            m_dat <= {rxb[3 + mi[5:0]], rxb[3 + mi[5:0]]};
            mgo <= 1'b1;
            ts <= TS_MEMW;
         end
      TS_MEMW:
         if (mdone)
         begin
            if (merr)
               respond(ST_BUSERR, 8'd0);
            else
            begin
               if (cmd == CMD_READ_MEM)
                  txb[2 + mi[5:0]] <= (maddr[0] ^ mi[0]) ? mrd[15:8] : mrd[7:0];
               mi <= mi + 8'd1;
               ts <= TS_MEMS;
            end
         end

      TS_TX:
      begin
         if (gap != 16'd0)
         begin
            gap <= gap - 16'd1;
            if (tx_valid_o & tx_ready_i)
               tx_valid_o <= 1'b0;
         end
         else if (~tx_valid_o || tx_ready_i)
         begin
            if (ti > tl + 8'd3)
            begin
               tx_valid_o <= 1'b0; ts <= TS_STX;
            end
            else
            begin
               tx_valid_o <= 1'b1;
               gap <= TX_GAP;
               ti <= ti + 8'd1;
               if (ti == 8'd0)
               begin
                  tx_data_o <= STX; tsum <= 8'd0;
               end
               else if (ti == tl + 8'd3)
                  tx_data_o <= (8'd0 - tsum);
               else
               begin
                  tx_data_o <= txb[ti[6:0] - 7'd1]; tsum <= tsum + txb[ti[6:0] - 7'd1];
               end
            end
         end
      end

      default:
         ts <= TS_STX;
      endcase
   end
end

endmodule
