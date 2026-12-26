// SPDX-License-Identifier: MIT
`timescale 1ns/1ps
// Behavioural models of the Gowin DDR I/O primitives that psram_io_gw uses (the semantics of the library: ODDR takes D0 and D1 at the rising edge of CLK and sends D0 at
// once and D1 half a clock later, TX is registered on the rising edge; IDDR delivers the value of D at the rising edge on Q0 and at the falling edge on Q1).
module ODDR (input CLK, input D0, input D1, input TX, output reg Q0, output reg Q1);
   reg d1;
   initial begin Q0 = 1'b0; Q1 = 1'b1; d1 = 1'b0; end
   always @(posedge CLK) begin Q0 <= D0; d1 <= D1; Q1 <= TX; end      // both inputs are taken at the rising edge
   always @(negedge CLK) Q0 <= d1;
endmodule

// The IDDR of the board shows a longer path than a bare register: a probe design (not in the repository) sees the byte that the FPGA itself drives on DQ
// five clocks after the register that holds it, two or three more than ODDR + IDDR + the register of the wrapper explain. The model adds NPIPE register stages (on the rising
// edge of CLK) to both outputs; psram_hb's RD_OFF = 7 is the board value, it fits NPIPE = 3 here.
module IDDR #(parameter NPIPE = 3) (input CLK, input D, output Q0, output Q1);
   reg r0, r1;
   reg [NPIPE-1:0] p0, p1;
   initial begin r0 = 1'b0; r1 = 1'b0; p0 = 0; p1 = 0; end
   always @(posedge CLK) r0 <= D;
   always @(negedge CLK) r1 <= D;
   always @(posedge CLK) begin p0 <= {p0[NPIPE-2:0], r0}; p1 <= {p1[NPIPE-2:0], r1}; end
   assign Q0 = p0[NPIPE-1];
   assign Q1 = p1[NPIPE-1];
endmodule
