// Which physical cells the clock path uses. The layout tools must keep these
// gates exactly as written, so they are instantiated by name in synthesis and
// replaced by plain Verilog in simulation and formal proofs.
`ifdef SYNTHESIS
`define USE_PDK_CELLS
`endif
