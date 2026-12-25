// Kill test K4: the engine's clock never gets a short pulse, whatever the two
// source clocks do. Time is a row of small steps. Each source clock may change
// at any step, as long as it has held its level for at least MIN steps.
`default_nettype none

module engine_clock_props (
    input wire clk,
    input wire pin_clk,
    input wire idle
);
    localparam integer MIN = 2;

    (* gclk *)     reg gclk;
    (* anyconst *) reg invert;
    (* anyconst *) reg framed;
    (* anyseq *)   reg want_pin_any;
    (* anyseq *)   reg want_exec_any;
    (* anyseq *)   reg force_any;

    // ---- one reset at the start -------------------------------------------
    reg [2:0] age = 3'd0;
    always @(posedge gclk) if (age != 3'd7) age <= age + 3'd1;
    wire rst_n = (age >= 3'd3);

    wire dut_forced;
    wire on_pin, exec, busy, eng_clk, eng_rst_n, chip_gate, pin_gate, pin_open;

    // ---- history, one step back -------------------------------------------
    reg clk_p = 1'b0, pin_p = 1'b0, idle_p = 1'b1, eng_p = 1'b0, started = 1'b0;
    reg exec_p = 1'b0, on_pin_p = 1'b0;
    always @(posedge gclk) begin
        clk_p <= clk; pin_p <= pin_clk; idle_p <= idle; eng_p <= eng_clk;
        exec_p <= exec; on_pin_p <= on_pin; started <= 1'b1;
    end

    // how long each level has been held, saturating
    reg [2:0] clk_age = 0, pin_age = 0, idle_age = 0, eng_age = 0;
    wire clk_ch  = started && clk != clk_p;
    wire pin_ch  = started && pin_clk != pin_p;
    wire idle_ch = started && idle != idle_p;
    wire eng_ch  = started && eng_clk != eng_p;
    always @(posedge gclk) begin
        clk_age  <= clk_ch  ? 3'd1 : (clk_age  == 3'd7 ? 3'd7 : clk_age  + 3'd1);
        pin_age  <= pin_ch  ? 3'd1 : (pin_age  == 3'd7 ? 3'd7 : pin_age  + 3'd1);
        idle_age <= idle_ch ? 3'd1 : (idle_age == 3'd7 ? 3'd7 : idle_age + 3'd1);
        eng_age  <= eng_ch  ? 3'd1 : (eng_age  == 3'd7 ? 3'd7 : eng_age  + 3'd1);
    end

    // ---- what the outside world promises -----------------------------------
    always @(*) begin
        if (clk_ch) assume (clk_age >= MIN);
        if (pin_ch) assume (pin_age >= MIN);
        if (!started) assume (!clk && idle);
        // a framed bus: clock edges only inside a frame, with room at both ends
        if (framed) begin
            if (pin_ch)  assume (!idle && !idle_p && idle_age >= MIN);
            if (idle_ch) assume (pin_age >= MIN && idle_age >= MIN);
        end
    end

    // requests come from flops on the chip clock
    reg want_pin = 1'b0, want_exec = 1'b0, force_req = 1'b0;
    always @(posedge clk) begin
        want_pin  <= rst_n && want_pin_any;
        want_exec <= rst_n && want_exec_any;
`ifdef WITH_FORCE
        force_req <= rst_n && force_any;
`endif
    end

    engine_clock dut (
        .clk_i(clk), .rst_ni(rst_n), .pin_clk_i(pin_clk), .idle_i(idle),
        .invert_i(invert), .framed_i(framed), .want_pin_i(want_pin),
        .want_exec_i(want_exec), .force_i(force_req), .on_pin_o(on_pin),
        .exec_o(exec), .busy_o(busy), .eng_clk_o(eng_clk), .eng_rst_no(eng_rst_n),
        .f_chip_gate_o(chip_gate), .f_pin_gate_o(pin_gate), .f_pin_open_o(pin_open), .f_forced_o(dut_forced)
    );

    // ---- the claims --------------------------------------------------------
    always @(*) if (started && age == 3'd7) begin
`ifdef WITH_FORCE
        // with force allowed, a short pulse may only happen while the engine is in reset
        if (eng_ch && eng_rst_n) a_no_short_pulse: assert (eng_age >= MIN);
`else
        if (eng_ch) a_no_short_pulse: assert (eng_age >= MIN);
`endif
        // an engine that runs its program is out of reset, unless it was just forced
        if (exec && !dut_forced) a_ready: assert (eng_rst_n);
        a_one_source: assert (!(chip_gate && pin_gate));
        // the mode moves only while the engine's clock is low and both gates are shut
        if (exec != exec_p || on_pin != on_pin_p)
            a_mode_moves_in_silence: assert (!eng_clk && !eng_p && !chip_gate && !pin_gate);
        // on a framed bus, once the gate is open no edge of any frame is lost
        if (framed && pin_open && pin_ch && (pin_clk ^ invert))
            a_no_lost_edge: assert (eng_clk);
    end

    // ---- the good things can happen ----------------------------------------
    reg [2:0] pin_edges = 0;
    reg back = 1'b0;
    always @(posedge gclk) begin
        if (on_pin && eng_ch && eng_clk && pin_edges != 3'd7) pin_edges <= pin_edges + 3'd1;
        if (pin_edges >= 3'd3 && !on_pin && eng_ch && eng_clk) back <= 1'b1;
    end
    always @(*) begin
        c_framed_there_and_back: cover (framed && !invert && back);
        c_inverted_there_and_back: cover (framed && invert && back);
        c_free_there_and_back: cover (!framed && back);
    end
endmodule

`default_nettype wire
