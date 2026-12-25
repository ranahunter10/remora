// ============================================================================
// Module      : reset_sync
// File        : src/reset_sync.v
// Project     : Remora (Jane Street protocol emulator ASIC entry)
// Language    : Verilog-2005 (synthesizable subset, Yosys)
//
// Purpose     : Reset takes effect at once, and is released on a clock edge.
//
// Contract    :
//   Assert     : rst_no falls as soon as rst_ni falls, even if clk_i is stopped
//   Release    : rst_no rises on the 2nd rising edge of clk_i after rst_ni rises
//   Invariants : rst_no is never high while rst_ni is low
//
// Clocking    : clk_i. Use one instance per clock.
// Notes       : Circuit from Cummings and Mills, SNUG 2002, "Synchronous Resets?
//               Asynchronous Resets?" (known circuit; paper still to be read)
// ============================================================================
`default_nettype none

module reset_sync (
    input  wire clk_i,
    input  wire rst_ni,      // asynchronous, active low
    output wire rst_no       // asynchronous assert, synchronous release
);

    reg [1:0] sync_q;

    // p_sync: shift in a 1 once reset is released
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            sync_q <= 2'b00;
        end else begin
            sync_q <= {sync_q[0], 1'b1};
        end
    end

    assign rst_no = sync_q[1];

endmodule

`default_nettype wire
