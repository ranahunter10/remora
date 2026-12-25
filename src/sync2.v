// ============================================================================
// Module      : sync2
// File        : src/sync2.v
// Project     : Remora (Jane Street protocol emulator ASIC entry)
// Language    : Verilog-2005 (synthesizable subset, Yosys)
//
// Purpose     : Two-flop synchroniser for one signal that changes at any time.
//
// Contract    :
//   Latency    : 1 to 2 rising edges of clk_i
//   Reset      : q_o = RESET_VALUE
//   Use        : one independent signal per instance, never a multi-bit value
// ============================================================================
`default_nettype none

module sync2 #(
    parameter RESET_VALUE = 1'b0
) (
    input  wire clk_i,
    input  wire rst_ni,
    input  wire d_i,
    output wire q_o
);

    reg [1:0] sync_q;

    // p_sync: the first flop may go metastable, the second gives it a cycle to settle
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            sync_q <= {2{RESET_VALUE}};
        end else begin
            sync_q <= {sync_q[0], d_i};
        end
    end

    assign q_o = sync_q[1];

endmodule

`default_nettype wire
