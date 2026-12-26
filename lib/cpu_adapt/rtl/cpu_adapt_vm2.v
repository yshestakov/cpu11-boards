// SPDX-License-Identifier: MIT
//
// cpu_adapt_vm2 - adapts the 1801BM2 Wishbone master (vm2_wb) to the internal
// bus of the library: 22-bit flat byte address, 16-bit data, vector interrupts
// of wb_vic. The port list is common to all cpu_adapt_* modules.
//
// Address: the vm2_wb address is 16 bits (bit 16 is the halt mode flag, dropped)
// plus the I/O page select wbm_ios_o. The flat address is
//    ios = 1:  {9'b111111111, adr[12:0]}     I/O page, 17760000 .. 17777777
//    ios = 0:  {6'b000000,    adr[15:0]}     memory space, 0 .. 177777
//
// Interrupts: the vm2 takes one vectored request (VIRQ) from irq_i[7] | irq_i[5]: the CPU masks it by the PSW bit 7 only, so the levels 7 and 5 of wb_vic
// (the console and the SD card) are the same request for it, 4 and 6 are not wired. The vector comes from wb_vic through wbi_dat_i, handshaked by
// wbi_stb_o/wbi_ack_i, wbi_una_o marks the unaddressed (start address) read.
//
// start_i / boot_i: start_i: unaddressed-read word, [15:8] start address, [7] FIS control; the CPU gets it through the vector
//   interrupt controller (wb_vic rsel, connected in wb_soc), boot_i unused
//
module cpu_adapt_vm2 #(
   parameter ADDR_W       = 22,
   parameter FIX_PREFETCH = 0          // 1801BM2 prefetch bugfix
)(
   input                clk_p_i,       // processor clock, positive
   input                clk_n_i,       // processor clock, negative
   input                clk_slow_i,    // slow clock simulation mode
   input                clk_ena_i,     // slow clock strobe
                                       //
   output               init_o,        // peripheral reset
   input                dclo_i,        // processor reset
   input                aclo_i,        // power fail
   input                halt_i,        // halt request
   input                evnt_i,        // timer event
   input  [7:4]         irq_i,         // vectored interrupt requests (wb_vic)
   input  [15:0]        start_i,       // start address / configuration word
   input  [1:0]         boot_i,        // boot mode
   output [15:0]        rom_start_o,   // start_i that makes the CPU start from 0173000 (the boot ROM): the unaddressed read word: [15:8] start address, 0xF7 = 0173400, where the ROM has the PC/PSW pair the vm2 reads (it does not execute at its start address)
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
   input                wbi_ack_i,
   output               wbi_stb_o,
   output               wbi_una_o,
                                       //
   input  [3:0]         wbs_adr_i,     // slave port: the CPU's own register block (17777700..17777717)
   input  [15:0]        wbs_dat_i,     //   used by vm1, tied off in the other adapters
   output [15:0]        wbs_dat_o,
   input                wbs_cyc_i,
   input                wbs_we_i,
   input                wbs_stb_i,
   output               wbs_ack_o
);
wire        ios;
wire [16:0] adr;

assign wbm_adr_o = ios ? {{(ADDR_W-13){1'b1}}, adr[12:0]}
                       : {{(ADDR_W-16){1'b0}}, adr[15:0]};

vm2_wb #(.VM2_CORE_FIX_PREFETCH(FIX_PREFETCH)) cpu
(
   .vm_clk_p(clk_p_i),
   .vm_clk_n(clk_n_i),
   .vm_clk_slow(clk_slow_i),
   .vm_clk_ena(clk_ena_i),

   .vm_init(init_o),
   .vm_dclo(dclo_i),
   .vm_aclo(aclo_i),
   .vm_halt(halt_i),
   .vm_evnt(evnt_i),
   .vm_virq(irq_i[7] | irq_i[5]),

   .wbm_gnt_i(bus_gnt_i),
   .wbm_ios_o(ios),
   .wbm_adr_o(adr),
   .wbm_dat_o(wbm_dat_o),
   .wbm_dat_i(wbm_dat_i),
   .wbm_cyc_o(wbm_cyc_o),
   .wbm_we_o(wbm_we_o),
   .wbm_sel_o(wbm_sel_o),
   .wbm_stb_o(wbm_stb_o),
   .wbm_ack_i(wbm_ack_i),

   .wbi_dat_i(wbi_dat_i),
   .wbi_stb_o(wbi_stb_o),
   .wbi_ack_i(wbi_ack_i),
   .wbi_una_o(wbi_una_o)
);
assign wbs_dat_o = 16'h0000;
assign wbs_ack_o = 1'b0;

assign rom_start_o = 16'hF700;
assign rom_boot_o  = 2'b00;

endmodule
