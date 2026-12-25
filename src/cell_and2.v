// ============================================================================
// Module      : cell_and2
// File        : src/cell_and2.v
// Project     : Remora (Jane Street protocol emulator ASIC entry)
// Language    : Verilog-2005 (synthesizable subset, Yosys)
//
// Purpose     : A 2-input AND gate on a clock path, kept as one named cell.
// ============================================================================
`default_nettype none
`include "cells.vh"

module cell_and2 (
    input  wire a_i,
    input  wire b_i,
    output wire y_o
);
`ifdef USE_PDK_CELLS
    (* keep *) sg13cmos5l_and2_2 u_cell (.A(a_i), .B(b_i), .X(y_o));
`else
    assign y_o = a_i & b_i;
`endif
endmodule

`default_nettype wire
