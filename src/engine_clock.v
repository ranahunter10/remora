// ============================================================================
// Module      : engine_clock
// File        : src/engine_clock.v
// Project     : Remora (Jane Street protocol emulator ASIC entry)
// Language    : Verilog-2005 (synthesizable subset, Yosys)
// Spec        : claude/angle-decision.md (ADR-001), kill tests K2 and K4
//
// Purpose     : Gives an engine its clock: the chip clock, or a pin.
//
// How it works:
//   Each source has its own gate (a latch open while that clock is low, then an
//   AND). Only one gate is ever open, and an OR joins them.
//
//   chip clock --[latch + AND]--+
//                               OR--> eng_clk_o
//   pin ^ invert --[latch + AND]+
//
//   Every change of mode follows the same path, driven by the chip clock:
//   close the open gate, wait until it is seen closed, change the mode while the
//   engine has no clock at all, wait again, then open the new gate. So the mode
//   signals need no synchroniser: nothing samples them while they move.
//
//   The pin's gate may only move when the pin cannot give an edge:
//     framed_i = 1  while idle_i is high (chip select is inactive). No clock edge
//                   is needed, so the first frame after the change is complete.
//     framed_i = 0  just after a falling edge of the pin's clock, through two
//                   flops. For clocks that run freely. Costs two edges.
//
// Contract    :
//   Invariant  : outside reset and force, no high or low phase of eng_clk_o is
//                shorter than the shortest phase of the two source clocks
//   Force      : force_i closes the pin's gate even if the pin's clock has stopped.
//                The engine goes into reset first, and stays there until force_i is
//                low again and it runs on the chip clock.
//   Ready      : exec_o is 1 only while the engine is out of reset, or being forced
//   Reset      : chip clock selected, engine parked (exec_o = 0)
//
// Clocking    : clk_i runs the control. pin_clk_i has no relation to it.
// Parameters  : PIN_CLOCK (1): 0 removes the pin's gate, for a one-clock chip
// ============================================================================
`default_nettype none

module engine_clock #(
    parameter integer PIN_CLOCK = 1
) (
    input  wire clk_i,
    input  wire rst_ni,          // released synchronously to clk_i
    // the pin, straight from the pad
    input  wire pin_clk_i,
    input  wire idle_i,          // framed buses only: 1 while chip select is inactive
    // settings: change only while the engine is parked on the chip clock
    input  wire invert_i,        // 1: the engine works on the pin's falling edge
    input  wire framed_i,
    // wanted mode (chip clock domain)
    input  wire want_pin_i,
    input  wire want_exec_i,
    input  wire force_i,         // leave the pin's clock now, whatever it is doing
    // actual mode
    output wire on_pin_o,
    output wire exec_o,          // moves only while eng_clk_o is stopped
    output wire busy_o,
    output wire eng_clk_o,
`ifdef FORMAL
    output wire f_chip_gate_o,   // for the proofs only
    output wire f_pin_gate_o,
    output wire f_pin_open_o,
    output wire f_forced_o,
`endif
    output wire eng_rst_no       // released only while on the chip clock
);

    localparam [1:0] ST_BOOT  = 2'd0;    // chip clock on; lets the engine's reset finish
    localparam [1:0] ST_RUN   = 2'd3;    // one gate open (or the pin's gate about to open)
    localparam [1:0] ST_CLOSE = 2'd1;    // both gates told to close
    localparam [1:0] ST_OPEN  = 2'd2;    // new mode set, both gates still closed

    reg  [1:0] state_q, state_d;
    reg  [2:0] wait_q, wait_d;
    reg        on_pin_q, on_pin_d;
    reg        exec_q, exec_d;
    reg        chip_en_q, chip_en_d;
    reg        pin_en_q, pin_en_d;
    reg        forced_q, forced_d;       // remembers force_i until the engine is safe again
    reg        kill_q, kill_d;
    wire       pin_open;                 // the pin's gate, as it really is
    wire       pin_busy;                 // open, or a request still on its way to it
    wire       pin_busy_sync;
    wire       want_pin;
    wire       want_exec;
    wire       change;

    assign want_pin  = want_pin_i & !forced_q & (PIN_CLOCK != 0);
    assign want_exec = want_exec_i & !forced_q;
    assign change    = (want_pin != on_pin_q) || (want_exec != exec_q) || forced_q;

    // p_next: close, wait, switch, wait, open
    always @(*) begin
        state_d   = state_q;
        wait_d    = wait_q;
        on_pin_d  = on_pin_q;
        exec_d    = exec_q;
        chip_en_d = chip_en_q;
        pin_en_d  = pin_en_q;
        forced_d  = forced_q | force_i;
        kill_d    = 1'b0;
        case (state_q)
            ST_BOOT: begin
                wait_d = wait_q + 3'd1;
                if (force_i) begin
                    wait_d = 3'd0;
                end else if (wait_q == 3'd2) begin
                    forced_d = 1'b0;                  // the engine's reset may now end
                end else if (wait_q == 3'd7) begin
                    state_d = ST_RUN;
                end
            end
            ST_RUN: begin
                if (change) begin
                    chip_en_d = 1'b0;
                    pin_en_d  = 1'b0;
                    wait_d    = 3'd0;
                    state_d   = ST_CLOSE;
                end
            end
            ST_CLOSE: begin
                // seven quiet clocks in a row: longer than the synchroniser, and a
                // glitch on pin_busy as its two flops change cannot fake that
                kill_d = forced_q;
                if (pin_busy_sync) begin
                    wait_d = 3'd0;
                end else if (wait_q != 3'd7) begin
                    wait_d = wait_q + 3'd1;
                end else begin
                    on_pin_d = want_pin;
                    exec_d   = want_exec;
                    wait_d   = 3'd0;
                    state_d  = ST_OPEN;
                end
            end
            ST_OPEN: begin
                wait_d = wait_q + 3'd1;
                if (forced_q && (on_pin_q || exec_q)) begin
                    wait_d  = 3'd0;                   // forced just now: undo this mode first
                    state_d = ST_CLOSE;
                end else if (wait_q == 3'd3) begin
                    wait_d    = 3'd0;
                    chip_en_d = !on_pin_q;
                    pin_en_d  = on_pin_q;
                    state_d   = forced_q ? ST_BOOT : ST_RUN;
                end
            end
            default: begin
                state_d = ST_CLOSE;
            end
        endcase
    end

    // p_reg: control state, on the chip clock
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            state_q   <= ST_BOOT;
            wait_q    <= 3'd0;
            on_pin_q  <= 1'b0;
            exec_q    <= 1'b0;
            chip_en_q <= 1'b1;
            pin_en_q  <= 1'b0;
            forced_q  <= 1'b0;
            kill_q    <= 1'b0;
        end else begin
            state_q   <= state_d;
            wait_q    <= wait_d;
            on_pin_q  <= on_pin_d;
            exec_q    <= exec_d;
            chip_en_q <= chip_en_d;
            pin_en_q  <= pin_en_d;
            forced_q  <= forced_d;
            kill_q    <= kill_d;
        end
    end

    // ------------------------------------------------------------------------
    // Chip clock gate
    // ------------------------------------------------------------------------
    wire chip_gate;
    wire chip_clk_gated;

    cell_latch_low u_chip_latch (.d_i(chip_en_q), .gate_ni(clk_i), .rst_ni(rst_ni), .q_o(chip_gate));
    cell_and2      u_chip_and   (.a_i(clk_i), .b_i(chip_gate), .y_o(chip_clk_gated));

    // ------------------------------------------------------------------------
    // Pin clock gate
    // ------------------------------------------------------------------------
    generate
        if (PIN_CLOCK != 0) begin : g_pin
            wire      pin_clk;
            wire      kill_n;
            wire      framed_open;
            reg [1:0] free_q;
            wire      pin_gate;
            wire      pin_clk_gated;
            wire      pin_en_x;

            assign kill_n = rst_ni & !kill_q;

            cdc_wire u_cdc_pin_en (.d_i(pin_en_q), .q_o(pin_en_x));

            cell_xor2 u_pin_xor (.a_i(pin_clk_i), .b_i(invert_i), .y_o(pin_clk));

            // framed buses: follow the request only while chip select is inactive
            cell_latch_high u_framed (
                .d_i    (pin_en_x),
                .gate_i (idle_i),
                .rst_ni (kill_n),
                .q_o    (framed_open)
            );

            // p_free: free-running clocks. Two flops, on the edge after which the pin is low
            always @(negedge pin_clk or negedge kill_n) begin
                if (!kill_n) begin
                    free_q <= 2'b00;
                end else begin
                    free_q <= {free_q[0], pin_en_x};
                end
            end

            assign pin_open = framed_i ? framed_open : free_q[1];
            assign pin_busy = framed_i ? framed_open : (free_q != 2'b00);

            // opens when the pin's clock is low, closes as soon as pin_open falls
            cell_latch_low u_pin_latch (
                .d_i     (1'b1),
                .gate_ni (pin_clk),
                .rst_ni  (pin_open),
                .q_o     (pin_gate)
            );
            cell_and2 u_pin_and (.a_i(pin_clk), .b_i(pin_gate), .y_o(pin_clk_gated));
            cell_or2  u_or      (.a_i(chip_clk_gated), .b_i(pin_clk_gated), .y_o(eng_clk_o));
`ifdef FORMAL
            assign f_pin_gate_o = pin_gate;
`endif
        end else begin : g_no_pin
            wire _unused = &{pin_clk_i, idle_i, invert_i, framed_i, pin_en_q, kill_q, 1'b0};
            assign pin_open  = 1'b0;
            assign pin_busy  = 1'b0;
            assign eng_clk_o = chip_clk_gated;
        end
    endgenerate

    wire pin_busy_x;
    cdc_wire u_cdc_busy  (.d_i(pin_busy), .q_o(pin_busy_x));
    sync2    u_busy_sync (.clk_i(clk_i), .rst_ni(rst_ni), .d_i(pin_busy_x), .q_o(pin_busy_sync));

    // ------------------------------------------------------------------------
    // Engine reset: at once on reset or force, released only on the chip clock
    // ------------------------------------------------------------------------
    reset_sync u_eng_reset (
        .clk_i  (eng_clk_o),
        .rst_ni (rst_ni & !forced_q),
        .rst_no (eng_rst_no)
    );

`ifdef FORMAL
    assign f_chip_gate_o = chip_gate;
    assign f_pin_open_o  = pin_open;
    assign f_forced_o    = forced_q;
`endif

    assign on_pin_o = on_pin_q;
    assign exec_o   = exec_q;
    assign busy_o   = (state_q != ST_RUN) || change;

endmodule

`default_nettype wire
