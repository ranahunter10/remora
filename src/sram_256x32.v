// ============================================================================
// Module      : sram_256x32
// File        : src/sram_256x32.v
// Project     : Remora (Jane Street protocol emulator ASIC entry)
// Language    : Verilog-2005 (synthesizable subset, Yosys)
//
// Purpose     : IHP's 256 x 32 single-port memory with its test pins tied off.
//
// Contract    :
//   Read       : address at edge n, data after edge n, held until the next read
//   Write      : whole words. rdata_o keeps its old value.
// Notes       : A_DLY must be 1 (IHP's model checks it). The instance name "u_ram"
//               is used in src/config.json to place and power the macro.
// ============================================================================
`default_nettype none

module sram_256x32 (
    input  wire        clk_i,
    input  wire        en_i,
    input  wire        we_i,
    input  wire [7:0]  addr_i,
    input  wire [31:0] wdata_i,
    output wire [31:0] rdata_o
);

`ifdef FPGA
    // the same behaviour in a block RAM
    reg [31:0] mem_q [0:255];
    reg [31:0] rdata_q;
    always @(posedge clk_i) begin
        if (en_i && we_i) begin
            mem_q[addr_i] <= wdata_i;
        end else if (en_i) begin
            rdata_q <= mem_q[addr_i];
        end
    end
    assign rdata_o = rdata_q;
`else
    RM_IHPSG13_1P_256x32_c2_bm_bist u_ram (
        .A_CLK       (clk_i),
        .A_MEN       (en_i),
        .A_WEN       (we_i),
        .A_REN       (!we_i),
        .A_ADDR      (addr_i),
        .A_DIN       (wdata_i),
        .A_DLY       (1'b1),
        .A_DOUT      (rdata_o),
        .A_BM        (32'hFFFF_FFFF),
        .A_BIST_CLK  (1'b0),
        .A_BIST_EN   (1'b0),
        .A_BIST_MEN  (1'b0),
        .A_BIST_WEN  (1'b0),
        .A_BIST_REN  (1'b0),
        .A_BIST_ADDR (8'd0),
        .A_BIST_DIN  (32'd0),
        .A_BIST_BM   (32'd0)
    );
`endif

endmodule

`default_nettype wire
