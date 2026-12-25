![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg)

# Remora

A programmable protocol emulator for Tiny Tapeout (IHP CMOS5L, 8x4 tiles), and an entry to the Jane Street protocol emulator ASIC competition. Work in progress: the current design is a test article with one engine.

- [Datasheet](docs/info.md)
- Built with Claude (Anthropic) as the RTL and verification author, and Ashish Rana as the owner and reviewer.

## Run the checks

| What | How |
| --- | --- |
| Chip tests through the pins | `cd test && make` |
| Do the tests notice a broken chip? | `python3 tools/break_it.py` |
| Clock switch proofs | `sby -f formal/engine_clock.sby` |
| Python model of the engine | `python3 -I model/engine_model.py --break-it` |
| Size and timing before layout | `tools/prelayout.sh slow` |
| Clock crossings, judged by Vivado | `vivado -mode batch -source fpga/check_crossings.tcl` (not run yet) |
| Layout | GitHub, `gds` workflow: by hand, on `main`, or on a `layout-*` tag |

`tools/setup_workspace.sh` installs the tools. `src/pdn_cfg.tcl`, `odb_stripes.py`, `librelane_plugin_sram_pdn.py` and `src/sram_bb.v` come from Tiny Tapeout's CMOS5L SRAM example, and `test/sram_model/` from IHP's open PDK (all Apache-2.0).
