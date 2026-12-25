// Which physical cells the clock path uses. The layout tools must keep these
// gates exactly as written, so they are instantiated by name in chip synthesis.
// Simulation, formal proofs and FPGA builds (define FPGA) use plain Verilog.
`ifdef SYNTHESIS
`ifndef FPGA
`define USE_PDK_CELLS
`endif
`endif
