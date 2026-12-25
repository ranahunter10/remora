// ============================================================================
// Module      : cell_latch_high
// File        : src/cell_latch_high.v
// Project     : Remora (Jane Street protocol emulator ASIC entry)
// Language    : Verilog-2005 (synthesizable subset, Yosys)
//
// Purpose     : A latch that is open while its gate is HIGH, with asynchronous reset.
// Notes       : See cell_latch_low.v.
// ============================================================================
`default_nettype none
`include "cells.vh"

module cell_latch_high (
    input  wire d_i,
    input  wire gate_i,      // open while high
    input  wire rst_ni,      // asynchronous, active low
    output wire q_o
);
`ifdef USE_PDK_CELLS
    (* keep *) sg13cmos5l_dlhrq_1 u_cell (.D(d_i), .GATE(gate_i), .RESET_B(rst_ni), .Q(q_o));
`else
    reg q_q;
    /* verilator lint_off LATCH */
    always @(*) begin
        if (!rst_ni) begin
            q_q = 1'b0;
        end else if (gate_i) begin
            q_q = d_i;
        end
    end
    /* verilator lint_on LATCH */
    assign q_o = q_q;
`endif
endmodule

`default_nettype wire
