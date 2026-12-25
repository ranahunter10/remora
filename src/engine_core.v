// ============================================================================
// Module      : engine_core
// File        : src/engine_core.v
// Project     : Remora (Jane Street protocol emulator ASIC entry)
// Language    : Verilog-2005 (synthesizable subset, Yosys)
// Spec        : claude/spikes/k3_dry_run.py (the Python model; same names)
//
// Purpose     : Spike S3/S7 engine. One 32-bit instruction per clock edge.
//               A test article, not the final instruction set.
//
// Contract    :
//   Period     : an instruction owns one clock period. Outputs change on the
//                falling edge in the middle, inputs are taken on the rising edge
//                at the end.
//   Fetch      : the next address goes to the program memory on the same edge, so
//                there is one instruction per clock, with no exceptions
//   First      : after clear_ni has been low, the first edge runs cfg_entry_i. No
//                edge is needed while clear_ni is low.
//   Parked     : exec_i = 0 holds all state. The memories belong to the loader.
//   Reset      : output off, nothing pending
//
// Clocking    : clk_i is the engine's clock (chip clock or a pin). Pins are taken
//               without synchronisers: on a pin clock they are synchronous to it.
//               exec_i and cfg_* change only while the engine is parked or stopped.
//               ld_* is stable while its request toggle is unanswered.
// ============================================================================
`default_nettype none

module engine_core #(
    parameter integer PTR_W = 12               // data pointer, in bytes (10..12)
) (
    input  wire             clk_i,
    input  wire             rst_ni,
    input  wire             exec_i,
    input  wire             clear_ni,          // asynchronous: low between frames
    // pins
    input  wire [1:0]       data_i,
    input  wire             ctl_i,             // TMS, or "receive data valid"
    output wire             tx_o,
    output wire             oe_o,
    // settings
    input  wire [31:0]      cfg_entry_i,
    input  wire [7:0]       cfg_k0_i,
    input  wire [PTR_W-1:0] cfg_k1_i,
    input  wire             cfg_two_bit_i,     // two data bits per edge
    input  wire             cfg_msb_i,         // most significant bit first
    input  wire             cfg_word_i,        // output register loads 32 bits, not 8
    input  wire             cfg_chain_i,       // the data pin refills the output register
    input  wire             cfg_pin_ctl_i,     // "pin" test looks at ctl_i, not data_i[0]
    input  wire [5:0]       cfg_match_a_i,     // {mask[2:0], value[2:0]} over {ctl, data}
    input  wire [5:0]       cfg_match_b_i,
    input  wire [31:0]      cfg_poly_i,        // CRC polynomial, reflected
    input  wire [31:0]      cfg_residue_i,     // CRC register after a good frame
    // loader (stable data, toggle request, toggle answer)
    input  wire             ld_req_i,
    input  wire [1:0]       ld_op_i,           // 1: write program, 2: write data, 3: read data
    input  wire [7:0]       ld_addr_i,
    input  wire [31:0]      ld_data_i,
    output wire             ld_ack_o,
    output wire [31:0]      ld_rdata_o,
    // end-of-frame report: stable from one toggle to the next
    output wire             done_o,
    output wire [PTR_W-1:0] done_ptr_o,
    output wire [4:0]       done_part_o,
    output wire             done_ok_o,
    // program memory
    output wire             pm_en_o,
    output wire             pm_we_o,
    output wire [7:0]       pm_addr_o,
    output wire [31:0]      pm_wdata_o,
    input  wire [31:0]      pm_rdata_i,
    // data memory
    output reg              dm_en_o,
    output reg              dm_we_o,
    output reg  [7:0]       dm_addr_o,
    output reg  [31:0]      dm_wdata_o,
    input  wire [31:0]      dm_rdata_i
);

    localparam [2:0] COND_PIN  = 3'd1, COND_CNT0 = 3'd2, COND_MA = 3'd3, COND_MB = 3'd4;
    localparam [1:0] OUT_SHIFT = 2'd1, OUT_LOAD  = 2'd2, OUT_FIRST = 2'd3;
    localparam [1:0] MEM_ISR   = 2'd1, MEM_PTR   = 2'd2, MEM_PUSH  = 2'd3;
    localparam [1:0] PTR_INC   = 2'd1, PTR_K1    = 2'd2, PTR_ISR   = 2'd3;
    localparam [1:0] CNT_DEC   = 2'd1, CNT_K0    = 2'd2, CNT_IMM   = 2'd3;
    localparam [1:0] LD_PROG   = 2'd1, LD_DATA   = 2'd2, LD_READ   = 2'd3;

    // ------------------------------------------------------------------------
    // The instruction: saved entry for the first edge, then the program memory
    // ------------------------------------------------------------------------
    reg         started_q;
    wire [31:0] ir       = started_q ? pm_rdata_i : cfg_entry_i;
    wire [7:0]  ir_a     = ir[31:24];
    wire [7:0]  ir_b     = ir[23:16];
    wire [2:0]  ir_cond  = ir[15:13];
    wire [1:0]  ir_out   = ir[12:11];
    wire [1:0]  ir_mem   = ir[10:9];
    wire [1:0]  ir_ptr   = ir[8:7];
    wire [1:0]  ir_cnt   = ir[6:5];
    wire        ir_shift = ir[4];
    wire        ir_drive = ir[3];
    wire        ir_crc   = ir[2];
    wire [1:0]  ir_flag  = ir[1:0];

    // ------------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------------
    reg  [31:0]      isr_q, isr_d;
    reg  [31:0]      osr_q, osr_d;
    reg  [31:0]      crc_q, crc_d;
    reg  [7:0]       cnt_q, cnt_d;
    reg  [PTR_W-1:0] ptr_q, ptr_d;
    reg  [4:0]       isr_n_q, isr_n_d;         // input bits (or pairs) since the last word
    reg  [2:0]       osr_n_q, osr_n_d;         // bits already sent of this byte
    reg  [2:0]       crc_n_q, crc_n_d;         // bits (or pairs) since the last whole byte
    reg              crc_byte_q, crc_byte_d;   // crc_q holds a whole number of bytes, not yet judged
    reg              crc_ok_q, crc_ok_d;
    reg              done_q;
    reg  [PTR_W-1:0] done_ptr_q;
    reg  [4:0]       done_part_q;
    reg              done_ok_q;

    // ------------------------------------------------------------------------
    // Next address
    // ------------------------------------------------------------------------
    wire [2:0] pins    = {ctl_i, data_i};
    wire       pin     = cfg_pin_ctl_i ? ctl_i : data_i[0];
    wire       match_a = ((pins ^ cfg_match_a_i[2:0]) & cfg_match_a_i[5:3]) == 3'd0;
    wire       match_b = ((pins ^ cfg_match_b_i[2:0]) & cfg_match_b_i[5:3]) == 3'd0;
    reg        take_a;

    // p_cond: which way does this instruction branch
    always @(*) begin
        take_a = 1'b1;
        case (ir_cond)
            COND_PIN:  take_a = pin;
            COND_CNT0: take_a = (cnt_q == 8'd0);
            COND_MA:   take_a = match_a;
            COND_MB:   take_a = match_b;
            default:   take_a = 1'b1;
        endcase
    end

    wire [7:0] pc_next = take_a ? ir_a : ir_b;

    // ------------------------------------------------------------------------
    // Input register, output register, pointer, counter
    // ------------------------------------------------------------------------
    reg  [31:0] taken;                         // input register after this edge's bits
    reg         word_full;
    wire [7:0]  byte_ptr   = dm_rdata_i[{ptr_q[1:0], 3'b000} +: 8];
    wire [7:0]  byte_first = dm_rdata_i[{isr_q[0], data_i[0], 3'b000} +: 8];
    wire        reload     = (ir_out == OUT_SHIFT) && !cfg_word_i && (osr_n_q == 3'd7);
    wire        fill       = cfg_chain_i & data_i[0];

    // p_shift: everything that moves bits
    always @(*) begin
        taken = isr_q;
        if (ir_shift) begin
            case ({cfg_two_bit_i, cfg_msb_i})
                2'b00:   taken = {data_i[0], isr_q[31:1]};
                2'b01:   taken = {isr_q[30:0], data_i[0]};
                2'b10:   taken = {data_i, isr_q[31:2]};
                default: taken = {isr_q[29:0], data_i};
            endcase
        end
        isr_d     = taken;
        isr_n_d   = 5'd0;
        word_full = 1'b0;
        if (ir_mem == MEM_PUSH) begin
            word_full = cfg_two_bit_i ? (isr_n_q[3:0] == 4'd15) : (isr_n_q == 5'd31);
            isr_n_d   = word_full ? 5'd0 : isr_n_q + 5'd1;
        end

        ptr_d = ptr_q;
        if (word_full) begin
            ptr_d = ptr_q + {{(PTR_W-3){1'b0}}, 3'd4};
        end
        case (ir_ptr)
            PTR_INC: ptr_d = ptr_q + {{(PTR_W-1){1'b0}}, 1'b1};
            PTR_K1:  ptr_d = cfg_k1_i;
            PTR_ISR: ptr_d = isr_q[PTR_W-1:0];
            default: ;
        endcase

        osr_d   = osr_q;
        osr_n_d = osr_n_q;
        if (ir_out == OUT_FIRST) begin
            osr_d   = cfg_word_i ? dm_rdata_i : {24'd0, byte_first};
            osr_n_d = 3'd0;
            ptr_d   = {isr_q[PTR_W-2:0], data_i[0]};
        end else if (ir_out == OUT_LOAD || reload) begin
            osr_d   = cfg_word_i ? dm_rdata_i : {24'd0, byte_ptr};
            osr_n_d = 3'd0;
            ptr_d   = ptr_q + (cfg_word_i ? {{(PTR_W-3){1'b0}}, 3'd4} : {{(PTR_W-1){1'b0}}, 1'b1});
        end else if (ir_out == OUT_SHIFT) begin
            osr_d   = cfg_msb_i ? {osr_q[30:0], fill} : {fill, osr_q[31:1]};
            osr_n_d = osr_n_q + 3'd1;
        end

        cnt_d = cnt_q;
        case (ir_cnt)
            CNT_DEC: cnt_d = cnt_q - 8'd1;
            CNT_K0:  cnt_d = cfg_k0_i;
            CNT_IMM: cnt_d = ir_b;
            default: ;
        endcase
    end

    // ------------------------------------------------------------------------
    // CRC: one or two bits per edge, any reflected polynomial up to 32 bits
    // ------------------------------------------------------------------------
    wire [31:0] crc_1 = {1'b0, crc_q[31:1]} ^ (cfg_poly_i & {32{crc_q[0] ^ data_i[0]}});
    wire [31:0] crc_2 = {1'b0, crc_1[31:1]} ^ (cfg_poly_i & {32{crc_1[0] ^ data_i[1]}});

    // p_crc: judged only when a whole byte has arrived, and one edge later. The path from
    // the pins through two CRC steps and a 32-bit compare is too long for one 50 MHz clock.
    // So the report at the end of a frame must come at least 2 edges after its last bit.
    always @(*) begin
        crc_d      = 32'hFFFF_FFFF;
        crc_n_d    = 3'd0;
        crc_byte_d = 1'b0;
        crc_ok_d   = crc_byte_q ? (crc_q == cfg_residue_i) : crc_ok_q;
        if (ir_crc) begin
            crc_d   = cfg_two_bit_i ? crc_2 : crc_1;
            crc_n_d = crc_n_q + 3'd1;
            if (cfg_two_bit_i ? (crc_n_q[1:0] == 2'd3) : (crc_n_q == 3'd7)) begin
                crc_n_d    = 3'd0;
                crc_byte_d = 1'b1;
            end
        end
    end

    // ------------------------------------------------------------------------
    // Loader: works while parked. A request crosses as one toggling bit; its
    // address and data are already stable.
    // ------------------------------------------------------------------------
    wire       ld_req_x, ld_req_sync;
    reg        ld_seen_q;
    reg        ld_read_q;
    reg        ld_ack_q;
    reg [31:0] ld_rdata_q;
    wire       ld_go = (ld_req_sync != ld_seen_q) && !exec_i && !ld_read_q;

    cdc_wire u_cdc_ld_req (.d_i(ld_req_i), .q_o(ld_req_x));
    sync2 u_ld_req_sync (.clk_i(clk_i), .rst_ni(rst_ni), .d_i(ld_req_x), .q_o(ld_req_sync));

    // ------------------------------------------------------------------------
    // Memory ports
    // ------------------------------------------------------------------------
    assign pm_en_o    = exec_i | (ld_go && ld_op_i == LD_PROG);
    assign pm_we_o    = !exec_i;
    assign pm_addr_o  = exec_i ? pc_next : ld_addr_i;
    assign pm_wdata_o = ld_data_i;

    // p_dmem: one access per edge
    always @(*) begin
        dm_en_o    = 1'b0;
        dm_we_o    = 1'b0;
        dm_addr_o  = ptr_q[9:2];
        dm_wdata_o = taken;
        if (exec_i) begin
            case (ir_mem)
                MEM_ISR: begin
                    dm_en_o   = 1'b1;
                    dm_addr_o = isr_q[7:0];
                end
                MEM_PTR: dm_en_o = 1'b1;
                MEM_PUSH: begin
                    dm_en_o = word_full;
                    dm_we_o = 1'b1;
                end
                default: begin
                    if (ir_flag == 2'd1) begin         // frame over: keep the part-filled word
                        dm_en_o    = 1'b1;
                        dm_we_o    = 1'b1;
                        dm_wdata_o = isr_q;
                    end
                end
            endcase
        end else begin
            dm_en_o    = ld_go && (ld_op_i == LD_DATA || ld_op_i == LD_READ);
            dm_we_o    = (ld_op_i == LD_DATA);
            dm_addr_o  = ld_addr_i;
            dm_wdata_o = ld_data_i;
        end
    end

    // ------------------------------------------------------------------------
    // Registers
    // ------------------------------------------------------------------------
    // p_state: taken on the edge that ends the instruction
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            isr_q       <= 32'd0;
            osr_q       <= 32'd0;
            crc_q       <= 32'd0;
            cnt_q       <= 8'd0;
            ptr_q       <= {PTR_W{1'b0}};
            isr_n_q     <= 5'd0;
            osr_n_q     <= 3'd0;
            crc_n_q     <= 3'd0;
            crc_byte_q  <= 1'b0;
            crc_ok_q    <= 1'b0;
            done_q      <= 1'b0;
            done_ptr_q  <= {PTR_W{1'b0}};
            done_part_q <= 5'd0;
            done_ok_q   <= 1'b0;
        end else if (exec_i) begin
            isr_q       <= isr_d;
            osr_q       <= osr_d;
            crc_q       <= crc_d;
            cnt_q       <= cnt_d;
            ptr_q       <= ptr_d;
            isr_n_q     <= isr_n_d;
            osr_n_q     <= osr_n_d;
            crc_n_q     <= crc_n_d;
            crc_byte_q  <= crc_byte_d;
            crc_ok_q    <= crc_ok_d;
            if (ir_flag == 2'd1) begin
                done_q      <= !done_q;
                done_ptr_q  <= ptr_q;
                done_part_q <= isr_n_q;
                done_ok_q   <= crc_ok_q;
            end
        end
    end

    // p_started: cleared with no clock edge between frames, set by the first edge
    always @(posedge clk_i or negedge clear_ni) begin
        if (!clear_ni) begin
            started_q <= 1'b0;
        end else begin
            started_q <= 1'b1;
        end
    end

    // p_loader: answer one request at a time
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            ld_seen_q  <= 1'b0;
            ld_read_q  <= 1'b0;
            ld_ack_q   <= 1'b0;
            ld_rdata_q <= 32'd0;
        end else if (!exec_i) begin
            ld_read_q <= ld_go;
            if (ld_go) begin
                ld_seen_q <= ld_req_sync;
            end
            if (ld_read_q) begin                       // the memory's data is out now
                ld_ack_q <= ld_seen_q;
                if (ld_op_i == LD_READ) begin
                    ld_rdata_q <= dm_rdata_i;
                end
            end
        end
    end

    // p_launch: outputs change in the middle of the instruction, on the falling edge
    reg tx_q;
    reg oe_q;
    always @(negedge clk_i or negedge clear_ni) begin
        if (!clear_ni) begin
            tx_q <= 1'b0;
            oe_q <= 1'b0;
        end else begin
            tx_q <= cfg_msb_i ? (cfg_word_i ? osr_q[31] : osr_q[7]) : osr_q[0];
            oe_q <= ir_drive;
        end
    end

    assign tx_o        = tx_q;
    assign oe_o        = oe_q;
    assign ld_ack_o    = ld_ack_q;
    assign ld_rdata_o  = ld_rdata_q;
    assign done_o      = done_q;
    assign done_ptr_o  = done_ptr_q;
    assign done_part_o = done_part_q;
    assign done_ok_o   = done_ok_q;

endmodule

`default_nettype wire
