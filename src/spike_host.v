// ============================================================================
// Module      : spike_host
// File        : src/spike_host.v
// Project     : Remora (Jane Street protocol emulator ASIC entry)
// Language    : Verilog-2005 (synthesizable subset, Yosys)
//
// Purpose     : Spike S7's host link: an SPI target, sampled by the chip clock.
//               Loads the memories, writes the settings, starts and stops the engine.
//
// Frame (SPI mode 0, 48 bits, most significant bit first, SCK up to clk/8):
//   in  : op[7:0], addr[7:0], data[31:0]. It acts when chip select rises.
//         0x01 write program   0x02 write data   0x03 read data (see "ld_ack")
//         0x04 write setting   addr: 0 entry, 1 {k1, k0}, 2 modes, 3 poly, 4 residue
//         0x05 control         data: [0] pin clock  [1] run  [2] force
//         0x06 show            data: [0] 1: frame report, 0: loader data
//   out : {busy, ld_pending, on_pin, exec, done, done_ok, 10'd0, word[31:0]}, taken
//         when chip select falls. word: loader data, or {part[4:0], ptr[11:0]}
//   A frame of any other length does nothing.
//
// Contract    : settings may be written only while exec is 0 and busy is 0.
//               A loader command may be sent only while ld_pending is 0.
// Clocking    : clk_i. Values from the engine are copied only after a synchronised
//               toggle says that they are stable.
// ============================================================================
`default_nettype none

module spike_host #(
    parameter integer PTR_W = 12
) (
    input  wire             clk_i,
    input  wire             rst_ni,
    input  wire             cs_ni,
    input  wire             sck_i,
    input  wire             mosi_i,
    output wire             miso_o,
    // settings and control
    output wire [31:0]      cfg_entry_o,
    output wire [31:0]      cfg_k_o,
    output wire [31:0]      cfg_mode_o,
    output wire [31:0]      cfg_poly_o,
    output wire [31:0]      cfg_residue_o,
    output wire             want_pin_o,
    output wire             want_exec_o,
    output wire             force_o,
    input  wire             busy_i,
    input  wire             on_pin_i,
    input  wire             exec_i,
    // loader
    output wire             ld_req_o,
    output wire [1:0]       ld_op_o,
    output wire [7:0]       ld_addr_o,
    output wire [31:0]      ld_data_o,
    input  wire             ld_ack_i,           // engine clock
    input  wire [31:0]      ld_rdata_i,         // engine clock, stable once ld_ack_i toggles
    // frame report
    input  wire             done_i,             // engine clock
    input  wire [PTR_W-1:0] done_ptr_i,         // engine clock, stable once done_i toggles
    input  wire [4:0]       done_part_i,
    input  wire             done_ok_i
);

    // ------------------------------------------------------------------------
    // Pins
    // ------------------------------------------------------------------------
    wire cs_n, sck, mosi;
    reg  cs_n_q, sck_q;

    sync2 #(.RESET_VALUE(1'b1)) u_sync_cs   (.clk_i(clk_i), .rst_ni(rst_ni), .d_i(cs_ni),  .q_o(cs_n));
    sync2                       u_sync_sck  (.clk_i(clk_i), .rst_ni(rst_ni), .d_i(sck_i),  .q_o(sck));
    sync2                       u_sync_mosi (.clk_i(clk_i), .rst_ni(rst_ni), .d_i(mosi_i), .q_o(mosi));

    wire cs_fall  = cs_n_q & !cs_n;
    wire cs_rise  = !cs_n_q & cs_n;
    wire sck_rise = !cs_n & !sck_q & sck;
    wire sck_fall = !cs_n & sck_q & !sck;

    // ------------------------------------------------------------------------
    // Answers from the engine's clock
    // ------------------------------------------------------------------------
    wire ld_ack_x, done_x, ld_ack, done;

    cdc_wire u_cdc_ack  (.d_i(ld_ack_i), .q_o(ld_ack_x));
    cdc_wire u_cdc_done (.d_i(done_i),   .q_o(done_x));
    sync2 u_sync_ack  (.clk_i(clk_i), .rst_ni(rst_ni), .d_i(ld_ack_x), .q_o(ld_ack));
    sync2 u_sync_done (.clk_i(clk_i), .rst_ni(rst_ni), .d_i(done_x),   .q_o(done));

    reg             done_seen_q;
    reg [PTR_W-1:0] done_ptr_q;
    reg [4:0]       done_part_q;
    reg             done_ok_q;

    // ------------------------------------------------------------------------
    // Frame in, command out
    // ------------------------------------------------------------------------
    reg [47:0] in_q;
    reg [5:0]  count_q;                          // stops at 63, so a long frame is not 48
    reg [47:0] out_q;
    reg [31:0] entry_q, k_q, mode_q, poly_q, residue_q;
    reg [2:0]  control_q;
    reg        show_q;
    reg        ld_req_q;
    reg [1:0]  ld_op_q;
    reg [7:0]  ld_addr_q;
    reg [31:0] ld_data_q;

    wire        go   = cs_rise && (count_q == 6'd48);
    wire [7:0]  op   = in_q[47:40];
    wire [31:0] word = show_q ? {{(32-5-PTR_W){1'b0}}, done_part_q, done_ptr_q} : ld_rdata_i;

    // p_link: one SPI frame
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            cs_n_q  <= 1'b1;
            sck_q   <= 1'b0;
            in_q    <= 48'd0;
            count_q <= 6'd0;
            out_q   <= 48'd0;
        end else begin
            cs_n_q <= cs_n;
            sck_q  <= sck;
            if (cs_fall) begin
                count_q <= 6'd0;
                out_q   <= {busy_i, ld_req_q != ld_ack, on_pin_i, exec_i, done_seen_q, done_ok_q, 10'd0, word};
            end else if (sck_rise) begin
                in_q    <= {in_q[46:0], mosi};
                count_q <= (count_q == 6'd63) ? 6'd63 : count_q + 6'd1;
            end else if (sck_fall) begin
                out_q <= {out_q[46:0], 1'b0};
            end
        end
    end

    // p_command: act once per complete frame
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            entry_q   <= 32'd0;
            k_q       <= 32'd0;
            mode_q    <= 32'd0;
            poly_q    <= 32'd0;
            residue_q <= 32'd0;
            control_q <= 3'b000;
            show_q    <= 1'b0;
            ld_req_q  <= 1'b0;
            ld_op_q   <= 2'd0;
            ld_addr_q <= 8'd0;
            ld_data_q <= 32'd0;
        end else if (go) begin
            case (op)
                8'h01, 8'h02, 8'h03: begin
                    ld_op_q   <= op[1:0];
                    ld_addr_q <= in_q[39:32];
                    ld_data_q <= in_q[31:0];
                    ld_req_q  <= !ld_req_q;
                end
                8'h04: begin
                    case (in_q[34:32])
                        3'd0: entry_q   <= in_q[31:0];
                        3'd1: k_q       <= in_q[31:0];
                        3'd2: mode_q    <= in_q[31:0];
                        3'd3: poly_q    <= in_q[31:0];
                        3'd4: residue_q <= in_q[31:0];
                        default: ;
                    endcase
                end
                8'h05: control_q <= in_q[2:0];
                8'h06: show_q    <= in_q[0];
                default: ;
            endcase
        end
    end

    // p_report: copy the engine's frame report once its toggle has arrived
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            done_seen_q <= 1'b0;
            done_ptr_q  <= {PTR_W{1'b0}};
            done_part_q <= 5'd0;
            done_ok_q   <= 1'b0;
        end else if (done != done_seen_q) begin
            done_seen_q <= done;
            done_ptr_q  <= done_ptr_i;
            done_part_q <= done_part_i;
            done_ok_q   <= done_ok_i;
        end
    end

    assign miso_o        = out_q[47];
    assign cfg_entry_o   = entry_q;
    assign cfg_k_o       = k_q;
    assign cfg_mode_o    = mode_q;
    assign cfg_poly_o    = poly_q;
    assign cfg_residue_o = residue_q;
    assign want_pin_o    = control_q[0];
    assign want_exec_o   = control_q[1];
    assign force_o       = control_q[2];
    assign ld_req_o      = ld_req_q;
    assign ld_op_o       = ld_op_q;
    assign ld_addr_o     = ld_addr_q;
    assign ld_data_o     = ld_data_q;

endmodule

`default_nettype wire
