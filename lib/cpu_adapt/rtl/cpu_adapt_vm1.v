// SPDX-License-Identifier: MIT
//
// cpu_adapt_vm1 - adapts the cpu11 vm1 Wishbone master (vm1_wb) to the
// internal bus of the library (22-bit flat address, 16-bit data, vector
// interrupts of wb_vic). Port list is common to all cpu_adapt_* modules.
//
// start_i -> register 177716 (CPU number / start options); boot_i is not used
//
// The CPU has a register block at 17777700..17777717 (CSR, error register, VE timer, 177714,
// 177716) reached through the slave port wbs_*, which wb_soc maps with CPU_REGS = 1.
// halt_i is the radial interrupt 1, evnt_i the radial interrupt 2 (timer).
//
module cpu_adapt_vm1 #(
   parameter ADDR_W       = 22,
   parameter REG_USES_RAM = 1,         // VM1_CORE_REG_USES_RAM: register file in block RAM
   parameter MULG_VERSION = 0          // VM1_CORE_MULG_VERSION: 0 - VM1A microcode, 1 - VM1G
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
   output [15:0]        rom_start_o,   // start_i that makes the CPU start from 0173000 (the boot ROM): register 177716: the start address is the high byte, 0xF6 = 0173000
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
wire [15:0] adr;

assign wbm_adr_o = ios ? {{(ADDR_W-13){1'b1}}, adr[12:0]}
                       : {{(ADDR_W-16){1'b0}}, adr[15:0]};

// radial interrupts: 1 - halt (HALT), 2 - timer (EVNT), 3 - not used
wire [3:1]  irq = {1'b0, evnt_i, halt_i};

vm1_wb #(
   .VM1_CORE_REG_USES_RAM(REG_USES_RAM),
   .VM1_CORE_MULG_VERSION(MULG_VERSION)
) cpu
(
   .vm_clk_p(clk_p_i),
   .vm_clk_n(clk_n_i),
   .vm_clk_slow(clk_slow_i),
   .vm_clk_ena(clk_ena_i),
   .vm_clk_tve(1'b1),                  // VE-timer clock enable
   .vm_clk_sp(1'b0),                   // external pin SP clock

   .vm_pa(2'b00),                      // processor number
   .vm_init_in(1'b0),
   .vm_init_out(init_o),
   .vm_dclo(dclo_i),
   .vm_aclo(aclo_i),
   .vm_irq(irq),
   .vm_virq(irq_i[7] | irq_i[5]),   // one request line: the levels 7 and 5 of wb_vic (the SD card is BR5) are the same request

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

   .wbs_adr_i(wbs_adr_i),
   .wbs_dat_i(wbs_dat_i),
   .wbs_dat_o(wbs_dat_o),
   .wbs_cyc_i(wbs_cyc_i),
   .wbs_we_i(wbs_we_i),
   .wbs_stb_i(wbs_stb_i),
   .wbs_ack_o(wbs_ack_o),

   .vm_reg14(16'o000000),              // register 177714 data input
   .vm_reg16(start_i),                 // register 177716 data input
   .vm_sel()
);

assign wbi_una_o = 1'b0;               // the vm1 has no unaddressed read

assign rom_start_o = 16'hF600;
assign rom_boot_o  = 2'b00;

endmodule
