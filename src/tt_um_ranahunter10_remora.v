// ============================================================================
// Module      : tt_um_ranahunter10_remora
// File        : src/tt_um_ranahunter10_remora.v
// Project     : Remora (Jane Street protocol emulator ASIC entry)
// Language    : Verilog-2005 (synthesizable subset, Yosys)
//
// Purpose     : Spike S7. One engine that can run on a pin's clock, with two
//               memory macros and a host link. A test article, not the design.
//
// Pins        :
//   ui_in[0..2]  host chip select (active low), clock, data in     uo_out[3] data out
//   ui_in[4]     the pin clock: SCK, TCK or REF_CLK
//   ui_in[5]     chip select (active low), TMS, or receive data valid
//   ui_in[7:6]   data in: bit 0 is ui_in[6]
//   uio[0]       data out (MISO, TDO), driven only when the program says so
//   uo_out[2:0]  frame report toggle, running, on the pin clock
//
// Clocking    : clk (60 MHz) and ui_in[4] (up to 50 MHz), unrelated. See
//               src/project.sdc and src/engine_clock.v.
// Parameters  : PIN_CLOCK (1): 0 builds the same chip on one clock (option C)
// ============================================================================
`default_nettype none

module tt_um_ranahunter10_remora #(
    parameter integer PIN_CLOCK = 1
) (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (1 = output)
    input  wire       ena,      // always 1 while the design is powered
    input  wire       clk,      // clock
    input  wire       rst_n     // reset, active low, asynchronous to clk
);

    localparam integer PTR_W = 12;

    wire             rst_chip_n;
    wire             eng_clk, eng_rst_n;
    wire             exec, on_pin, busy;
    wire             want_pin, want_exec, force_chip;
    wire             host_miso;
    wire [31:0]      cfg_entry, cfg_k, cfg_mode, cfg_poly, cfg_residue;
    wire             ld_req, ld_ack;
    wire [1:0]       ld_op;
    wire [7:0]       ld_addr;
    wire [31:0]      ld_data, ld_rdata;
    wire             done, done_ok;
    wire [PTR_W-1:0] done_ptr;
    wire [4:0]       done_part;
    wire             pm_en, pm_we, dm_en, dm_we;
    wire [7:0]       pm_addr, dm_addr;
    wire [31:0]      pm_wdata, pm_rdata, dm_wdata, dm_rdata;
    wire             eng_tx, eng_oe;

    // mode setting: bits 0 to 5 shape the data, 6 and 7 the clock, 8 to 19 the matches
    wire             cfg_framed = cfg_mode[6];
    wire             cfg_invert = cfg_mode[7];
    wire             bus_idle   = ui_in[5];            // chip select, active low
    wire             clear_n    = eng_rst_n & exec & !(cfg_framed & bus_idle);

    reset_sync u_reset (.clk_i(clk), .rst_ni(rst_n), .rst_no(rst_chip_n));

    engine_clock #(.PIN_CLOCK(PIN_CLOCK)) u_clock (
        .clk_i        (clk),
        .rst_ni       (rst_chip_n),
        .pin_clk_i    (ui_in[4]),
        .idle_i       (bus_idle),
        .invert_i     (cfg_invert),
        .framed_i     (cfg_framed),
        .want_pin_i   (want_pin),
        .want_exec_i  (want_exec),
        .force_i      (force_chip),
        .on_pin_o     (on_pin),
        .exec_o       (exec),
        .busy_o       (busy),
        .eng_clk_o    (eng_clk),
        .eng_rst_no   (eng_rst_n)
    );

    spike_host #(.PTR_W(PTR_W)) u_host (
        .clk_i         (clk),
        .rst_ni        (rst_chip_n),
        .cs_ni         (ui_in[0]),
        .sck_i         (ui_in[1]),
        .mosi_i        (ui_in[2]),
        .miso_o        (host_miso),
        .cfg_entry_o   (cfg_entry),
        .cfg_k_o       (cfg_k),
        .cfg_mode_o    (cfg_mode),
        .cfg_poly_o    (cfg_poly),
        .cfg_residue_o (cfg_residue),
        .want_pin_o    (want_pin),
        .want_exec_o   (want_exec),
        .force_o       (force_chip),
        .busy_i        (busy),
        .on_pin_i      (on_pin),
        .exec_i        (exec),
        .ld_req_o      (ld_req),
        .ld_op_o       (ld_op),
        .ld_addr_o     (ld_addr),
        .ld_data_o     (ld_data),
        .ld_ack_i      (ld_ack),
        .ld_rdata_i    (ld_rdata),
        .done_i        (done),
        .done_ptr_i    (done_ptr),
        .done_part_i   (done_part),
        .done_ok_i     (done_ok)
    );

    engine_core #(.PTR_W(PTR_W)) u_engine (
        .clk_i         (eng_clk),
        .rst_ni        (eng_rst_n),
        .exec_i        (exec),
        .clear_ni      (clear_n),
        .data_i        (ui_in[7:6]),
        .ctl_i         (ui_in[5]),
        .tx_o          (eng_tx),
        .oe_o          (eng_oe),
        .cfg_entry_i   (cfg_entry),
        .cfg_k0_i      (cfg_k[7:0]),
        .cfg_k1_i      (cfg_k[8 +: PTR_W]),
        .cfg_two_bit_i (cfg_mode[0]),
        .cfg_msb_i     (cfg_mode[1]),
        .cfg_word_i    (cfg_mode[2]),
        .cfg_chain_i   (cfg_mode[3]),
        .cfg_pin_ctl_i (cfg_mode[4]),
        .cfg_match_a_i (cfg_mode[13:8]),
        .cfg_match_b_i (cfg_mode[19:14]),
        .cfg_poly_i    (cfg_poly),
        .cfg_residue_i (cfg_residue),
        .ld_req_i      (ld_req),
        .ld_op_i       (ld_op),
        .ld_addr_i     (ld_addr),
        .ld_data_i     (ld_data),
        .ld_ack_o      (ld_ack),
        .ld_rdata_o    (ld_rdata),
        .done_o        (done),
        .done_ptr_o    (done_ptr),
        .done_part_o   (done_part),
        .done_ok_o     (done_ok),
        .pm_en_o       (pm_en),
        .pm_we_o       (pm_we),
        .pm_addr_o     (pm_addr),
        .pm_wdata_o    (pm_wdata),
        .pm_rdata_i    (pm_rdata),
        .dm_en_o       (dm_en),
        .dm_we_o       (dm_we),
        .dm_addr_o     (dm_addr),
        .dm_wdata_o    (dm_wdata),
        .dm_rdata_i    (dm_rdata)
    );

    sram_256x32 u_prog (
        .clk_i(eng_clk), .en_i(pm_en), .we_i(pm_we), .addr_i(pm_addr), .wdata_i(pm_wdata), .rdata_o(pm_rdata)
    );
    sram_256x32 u_data (
        .clk_i(eng_clk), .en_i(dm_en), .we_i(dm_we), .addr_i(dm_addr), .wdata_i(dm_wdata), .rdata_o(dm_rdata)
    );

    assign uo_out  = {4'b0000, host_miso, on_pin, exec, done};
    assign uio_out = {7'd0, eng_tx};
    assign uio_oe  = {7'd0, eng_oe};

    wire _unused = &{ena, uio_in, ui_in[3], cfg_k[31:20], cfg_mode[31:20], cfg_mode[5], 1'b0};

endmodule

`default_nettype wire
