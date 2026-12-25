// ============================================================================
// Module      : cdc_wire
// File        : src/cdc_wire.v
// Project     : Remora (Jane Street protocol emulator ASIC entry)
// Language    : Verilog-2005 (synthesizable subset, Yosys)
//
// Purpose     : Marks a signal that crosses from one clock to another. In silicon
//               it is a wire. Every crossing in the chip goes through one, so a
//               script can list them all (requirement VER-11).
//
// Notes       : In formal proofs it arrives up to one time step late, at random.
//               That stands in for metastability: a receiver sampling near the
//               change may see the old or the new value.
// ============================================================================
`default_nettype none

module cdc_wire (
    input  wire d_i,
    output wire q_o
);
`ifdef FORMAL
    (* gclk *) reg gclk;
    (* anyseq *) reg late;
    reg d_q = 1'b0;
    always @(posedge gclk) d_q <= d_i;
    assign q_o = late ? d_q : d_i;
`else
    assign q_o = d_i;
`endif
endmodule

`default_nettype wire
