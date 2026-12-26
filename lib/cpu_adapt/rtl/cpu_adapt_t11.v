// SPDX-License-Identifier: MIT
//
// cpu_adapt_t11 - adapts the T-11 (1807BM1 style, DEC DC310) Wishbone master (t11_wb, a wrapper of the
// pin-level t11 core) to the internal bus of the library: 22-bit flat byte address, 16-bit data,
// vector interrupts of wb_vic. The port list is common to all cpu_adapt_* modules.
//
// The T-11 is a standalone CPU chip, so this adapter does more than the others:
//
//  - Address: 16 bits, the I/O page (160000..177777) is wbm_ios_o. The flat address is
//       ios = 1:  {9'b111111111, adr[12:0]}     I/O page, 17760000 .. 17777777
//       ios = 0:  {6'b000000,    adr[15:0]}     memory space, 0 .. 157777
//  - No bus timeout: the T-11 does not trap to 4 on a nonexistent address, it waits for READY forever.
//    wb_soc has to acknowledge the unmapped addresses (parameter ACK_UNMAPPED = 1).
//  - Interrupts are requested by the coded priority pins CP3-CP0 and VEC. The vectored levels irq_i[7:4]
//    (wb_vic) become CP = 1111 / 1011 / 0111 / 0011 (priority 7 / 6 / 5 / 4) with VEC asserted: the
//    vector is read from the bus in the interrupt acknowledge cycle (wbi_dat_i, wbi_stb_o).
//  - There is no timer in the chip. evnt_i (the tick of wb_rst) is turned into a request of priority 6
//    with the INTERNAL vector 100 (CP = 1011, VEC negated), set by the rising edge of evnt_i and cleared when
//    the CPU fetches the vector (a read of 000100), as a KW11-L line clock without CSR.
//  - Test registers of the T-11 test program, the CPU register block (parameter CPU_REGS = 2 of wb_soc,
//    17777700..17777707, slave port wbs_*, write only, reads give zero):
//        177700 IREQ  [6] HLT, [5] PF, [4] VEC, [3:0] CP3-CP0 pin levels, drive the pins directly
//        177702 IVEC  the vector, used when VEC is requested through IREQ
//    When any of IREQ[4:0] is set the pins follow IREQ, otherwise the request selection above works.
//
// start_i[2:0] are the BSEL pins, sampled at reset: 000 140000, 001 100000, 010 040000, 011 020000,
// 100 010000, 101 000000, 110 173000, 111 172000. boot_i is not used.
//
module cpu_adapt_t11 #(
   parameter ADDR_W = 22
)(
   input                clk_p_i,       // processor clock, positive
   input                clk_n_i,       // processor clock, negative
   input                clk_slow_i,    // slow clock simulation mode (not used)
   input                clk_ena_i,     // slow clock strobe (not used)
                                       //
   output               init_o,        // peripheral reset
   input                dclo_i,        // processor reset
   input                aclo_i,        // power fail (not used, the PF pin is IREQ[5])
   input                halt_i,        // halt request
   input                evnt_i,        // timer event
   input  [7:4]         irq_i,         // vectored interrupt requests (wb_vic)
   input  [15:0]        start_i,       // start address / configuration word
   input  [1:0]         boot_i,        // boot mode (not used)
   output [15:0]        rom_start_o,   // start_i that makes the CPU start from 0173000 (the boot ROM): BSEL pins 110: start from 173000
   output [1:0]         rom_boot_o,    // boot_i that does it
                                       //
   output [ADDR_W-1:0]  wbm_adr_o,
   output [15:0]        wbm_dat_o,
   input  [15:0]        wbm_dat_i,
   output               wbm_cyc_o,
   output               wbm_we_o,
   output [1:0]         wbm_sel_o,
   output               wbm_stb_o,
   input                wbm_ack_i,
   input                bus_gnt_i,     // 0: the bus timer of the CPU stands still (the RAM is slow: wb_sdram); 1 normally. Not used by the t11, which has no bus timer
                                       //
   input  [15:0]        wbi_dat_i,     // interrupt vector (wb_vic)
   input                wbi_ack_i,     // (not used, the T-11 acknowledge cycle cannot be stalled)
   output               wbi_stb_o,
   output               wbi_una_o,
                                       //
   input  [3:0]         wbs_adr_i,     // slave port: the CPU's own register block (IREQ, IVEC)
   input  [15:0]        wbs_dat_i,
   output [15:0]        wbs_dat_o,
   input                wbs_cyc_i,
   input                wbs_we_i,
   input                wbs_stb_i,
   output               wbs_ack_o
);
wire        ios;
wire [15:0] adr;
wire        wb_cyc, wb_stb, wb_we;
wire        init;

reg  [6:0]  ti_req;                    // test interrupt requests (IREQ)
reg  [7:0]  ti_vec;                    // test interrupt vector (IVEC)
reg  [3:0]  cp;                        // coded priority to the CPU
reg         vec;                       // external vector flag to the CPU
reg         tm_irq, tm_pre;            // system timer request and its edge detector

assign init_o    = init;
assign wbm_cyc_o = wb_cyc;
assign wbm_stb_o = wb_stb;
assign wbm_we_o  = wb_we;
assign wbm_adr_o = ios ? {{(ADDR_W-13){1'b1}}, adr[12:0]} : {{(ADDR_W-16){1'b0}}, adr[15:0]};
assign wbi_una_o = 1'b0;

//______________________________________________________________________________
//
// Interrupt request selection, the highest priority wins:
//  - the test register IREQ, if any request is set there, drives the pins as it is
//  - the vectored requests of wb_vic, the priority level converted to the coded priority
//  - the system timer, internal vector, priority 6 (VEC negated)
//
always @(*)
begin
   if (|ti_req[4:0])
   begin
      cp  = ti_req[3:0];
      vec = ti_req[4];
   end
   else
   if (irq_i[7])
   begin
      cp  = 4'b1111;                   // priority 7
      vec = 1'b1;
   end
   else
   if (irq_i[6])
   begin
      cp  = 4'b1011;                   // priority 6
      vec = 1'b1;
   end
   else
   if (tm_irq)
   begin
      cp  = 4'b1011;                   // priority 6, internal vector 100
      vec = 1'b0;
   end
   else
   if (irq_i[5])
   begin
      cp  = 4'b0111;                   // priority 5
      vec = 1'b1;
   end
   else
   if (irq_i[4])
   begin
      cp  = 4'b0011;                   // priority 4
      vec = 1'b1;
   end
   else
   begin
      cp  = 4'b0000;
      vec = 1'b0;
   end
end

//
// System timer request: set by the rising edge of the tick, cleared by the vector (000100) fetch
//
wire tm_ack = wb_stb & wb_cyc & wbm_ack_i & ~wb_we & (adr == 16'o000100);

always @(posedge clk_p_i)
begin
   tm_pre <= evnt_i;
   if (init)
      tm_irq <= 1'b0;
   else
      if (tm_ack)
         tm_irq <= 1'b0;
      else
         if (evnt_i & ~tm_pre)
            tm_irq <= 1'b1;
end

//
// Test registers IREQ (177700) and IVEC (177702): write only, acknowledged at once, reads give zero
//
always @(posedge clk_p_i)
begin
   if (init)
   begin
      ti_req <= 7'o000;
      ti_vec <= 8'o000;
   end
   else
      if (wbs_stb_i & wbs_we_i & ~wbs_adr_i[0])
      begin
         if (~wbs_adr_i[1]) ti_req <= wbs_dat_i[6:0];
         else               ti_vec <= wbs_dat_i[7:0];
      end
end

assign wbs_dat_o = 16'h0000;
assign wbs_ack_o = wbs_stb_i;

//______________________________________________________________________________
//
t11_wb cpu
(
   .vm_clk_p(clk_p_i),
   .vm_clk_n(clk_n_i),

   .vm_init(init),
   .vm_dclo(dclo_i),

   .t11_halt(halt_i | ti_req[6]),
   .t11_pf(ti_req[5]),
   .t11_virq(vec),
   .t11_cp(cp),
   .t11_bsel(start_i[2:0]),

   .wbm_ios_o(ios),
   .wbm_adr_o(adr),
   .wbm_dat_o(wbm_dat_o),
   .wbm_dat_i(wbm_dat_i),
   .wbm_cyc_o(wb_cyc),
   .wbm_we_o(wb_we),
   .wbm_sel_o(wbm_sel_o),
   .wbm_stb_o(wb_stb),
   .wbm_ack_i(wbm_ack_i),

   .wbi_dat_i(ti_req[4] ? {8'o000, ti_vec} : wbi_dat_i),
   .wbi_stb_o(wbi_stb_o)
);


assign rom_start_o = 16'h0006;
assign rom_boot_o  = 2'b00;

endmodule
