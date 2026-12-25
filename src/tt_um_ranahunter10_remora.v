// ============================================================================
// Module      : tt_um_ranahunter10_remora
// File        : src/tt_um_ranahunter10_remora.v
// Project     : Remora (Jane Street protocol emulator ASIC entry)
// Language    : Verilog-2005 (synthesizable subset, Yosys)
//
// Purpose     : Spike S1. A placeholder that proves the layout flow works from
//               this repository. It is not the design.
//
// Contract    :
//   Function   : uo_out = ui_in + uio_in, 8 bits, carry dropped
//   Latency    : 2 clock cycles (inputs are registered, then the sum)
//   Reset      : uo_out = 0. uio pins are always inputs.
//
// Clocking    : single clock domain (clk, 60 MHz)
// ============================================================================
`default_nettype none

module tt_um_ranahunter10_remora (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (1 = output)
    input  wire       ena,      // always 1 while the design is powered
    input  wire       clk,      // clock
    input  wire       rst_n     // reset, active low, asynchronous to clk
);

    wire       rst_sync_n;
    reg  [7:0] a_q;
    reg  [7:0] b_q;
    reg  [7:0] sum_q;

    reset_sync u_reset_sync (
        .clk_i  (clk),
        .rst_ni (rst_n),
        .rst_no (rst_sync_n)
    );

    // p_add: register the inputs, then their sum
    always @(posedge clk or negedge rst_sync_n) begin
        if (!rst_sync_n) begin
            a_q   <= 8'd0;
            b_q   <= 8'd0;
            sum_q <= 8'd0;
        end else begin
            a_q   <= ui_in;
            b_q   <= uio_in;
            sum_q <= a_q + b_q;
        end
    end

    assign uo_out  = sum_q;
    assign uio_out = 8'd0;
    assign uio_oe  = 8'd0;

    wire _unused = &{ena, 1'b0};

endmodule

`default_nettype wire
