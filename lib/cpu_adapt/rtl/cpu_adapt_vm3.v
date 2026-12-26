// SPDX-License-Identifier: MIT
//
// cpu_adapt_vm3 - adapts the 1801BM3 Wishbone master (vm3_wb) to the internal bus of the library:
// 22-bit flat byte address, 16-bit data, vector interrupts of wb_vic. The port list is common to
// all cpu_adapt_* modules.
//
// Address: vm3_wb gives a 22-bit physical address, the halt mode flag in bit 22 (dropped) and the
// I/O bank select wbm_ios_o. The flat address is
//    ios = 1:  {9'b111111111, adr[12:0]}     I/O page, 17760000 .. 17777777
//    ios = 0:  adr[21:0]                     physical memory address (the MMU is in the CPU)
// The vm3 has a memory management unit, so the RAM address space is the physical one: with
// MEM_AW = 14 (32 KB, as on the boards) only 0 .. 077777 is RAM, other addresses do not answer.
//
// Interrupts: irq_i[7:4] are the four vectored request levels of the vm3 (VIRQ[7:4]),
// halt_i the halt request, evnt_i the timer event. vm_umap and vm_hltm are not used.
//
// start_i is not used. boot_i[1] is the boot mode (vm_bsel = ~boot_i[1]): 0 start from 173000,
// 1 load the vector 24 (PC from 24, PSW from 26); boot_i[0] is not used. wb_soc uses 11.
//
module cpu_adapt_vm3 #(
   parameter ADDR_W                       = 22,
   parameter FIX_SR3_RESERVED             = 0,   // VM3_CORE_FIX_SR3_RESERVED: zero the reserved bits of SR3
   parameter FIX_PREFETCH_TIMEOUT         = 1    // VM3_CORE_FIX_PREFETCH_TIMEOUT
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
   input  [15:0]        start_i,       // start address / configuration word (not used)
   input  [1:0]         boot_i,        // boot mode
   output [15:0]        rom_start_o,   // start_i that makes the CPU start from 0173000 (the boot ROM): boot_i[1] = 0: vm_bsel = 1, start from 173000 (00 and 01 both work, 01 as the others)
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
wire [22:0] adr;

assign wbm_adr_o = ios ? {{(ADDR_W-13){1'b1}}, adr[12:0]} : adr[ADDR_W-1:0];

vm3_wb #(
   .VM3_CORE_FIX_SR3_RESERVED(FIX_SR3_RESERVED),
   .VM3_CORE_FIX_PREFETCH_TIMEOUT(FIX_PREFETCH_TIMEOUT)
) cpu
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
   .vm_virq(irq_i),
   .vm_umap(),
   .vm_hltm(),
   .vm_bsel(~boot_i[1]),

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
   .wbi_ack_i(wbi_ack_i)
);

assign wbi_una_o = 1'b0;               // no unaddressed read
assign wbs_dat_o = 16'h0000;           // no register block of its own
assign wbs_ack_o = 1'b0;

assign rom_start_o = 16'h0000;
assign rom_boot_o  = 2'b01;

endmodule
