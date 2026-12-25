// ============================================================================
// Module      : cell_latch_low
// File        : src/cell_latch_low.v
// Project     : Remora (Jane Street protocol emulator ASIC entry)
// Language    : Verilog-2005 (synthesizable subset, Yosys)
//
// Purpose     : A latch that is open while its gate is LOW, with asynchronous reset.
// Notes       : Latches are forbidden elsewhere (standards B.5). The clock switch
//               needs one per clock, as any clock gate does.
// ============================================================================
`default_nettype none
`include "cells.vh"

module cell_latch_low (
    input  wire d_i,
    input  wire gate_ni,     // open while low
    input  wire rst_ni,      // asynchronous, active low
    output wire q_o
);
`ifdef USE_PDK_CELLS
    (* keep *) sg13cmos5l_dllrq_1 u_cell (.D(d_i), .GATE_N(gate_ni), .RESET_B(rst_ni), .Q(q_o));
`else
    reg q_q;
    /* verilator lint_off LATCH */
    always @(*) begin
        if (!rst_ni) begin
            q_q = 1'b0;
        end else if (!gate_ni) begin
            q_q = d_i;
        end
    end
    /* verilator lint_on LATCH */
    assign q_o = q_q;
`endif
endmodule

`default_nettype wire
