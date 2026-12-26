// SPDX-License-Identifier: MIT
//
// cpu_adapt_lsi - adapts the LSI-11 Wishbone master (lsi_wb) to the internal bus of the library:
// 22-bit flat byte address, 16-bit data, vector interrupts of wb_vic. The port list is common to
// all cpu_adapt_* modules.
//
// Address: the lsi_wb address is 16 bits plus the I/O page select wbm_ios_o. The flat address is
//    ios = 1:  {9'b111111111, adr[12:0]}     I/O page, 17760000 .. 17777777
//    ios = 0:  {6'b000000,    adr[15:0]}     memory space, 0 .. 177777
//
// Interrupts: one vectored request (VIRQ) from irq_i[7] | irq_i[5] (the PSW bit 7 masks it: the levels 7 and 5 of wb_vic are the same request, 4 and 6 are not wired), the halt request halt_i and the timer
// event evnt_i go straight to the CPU.
//
// start_i is not used. boot_i is the boot mode selector of the CPU (vm_bsel): 00/01 start from
// 173000, 10 break into ODT, 11 load the vector 24 (PC from 24, PSW from 26). wb_soc uses 11.
//
// The microcode ROM is read by the CPU model (mcp1631) from the file named by the define
// LSI11_FILE_MICROM (for example "all_22b.rom"), the consumer has to set it.
//
module cpu_adapt_lsi #(
   parameter ADDR_W            = 22,
   parameter ORIGINAL_MICROM   = 1     // LSI11_ORIGINAL_MICROM: the original DEC microcode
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
   output [15:0]        rom_start_o,   // start_i that makes the CPU start from 0173000 (the boot ROM): boot mode 01: start from 173000 (00 does not start)
   output [1:0]         rom_boot_o,    // boot_i that does it (mode 01 starts from 173000 in simulation; 00 does not start the lsi, am4 and f11)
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
wire [15:0] adr;

assign wbm_adr_o = ios ? {{(ADDR_W-13){1'b1}}, adr[12:0]}
                       : {{(ADDR_W-16){1'b0}}, adr[15:0]};

lsi_wb #(.LSI11_ORIGINAL_MICROM(ORIGINAL_MICROM)) cpu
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
   .vm_bsel(boot_i),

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
