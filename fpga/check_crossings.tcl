# Ask Vivado to judge our clock crossings. No FPGA board is needed.
#
#   In Vivado: Tools > Run Tcl Script..., and pick this file.
#   Or in a terminal: vivado -mode batch -source fpga/check_crossings.tcl
#
# Results go to fpga/reports/. The one that matters is cdc.txt: every signal that
# passes between the chip clock and the pin's clock, with Vivado's verdict.

set here [file dirname [file normalize [info script]]]
set root [file dirname $here]
set out  [file join $here reports]
file mkdir $out
set part xc7a35tcpg236-1
set top  tt_um_ranahunter10_remora

create_project -in_memory -part $part
foreach f [glob [file join $root src *.v]] {
    if { [file tail $f] ne "sram_bb.v" } { read_verilog $f }
}
synth_design -top $top -part $part -include_dirs [file join $root src] \
    -verilog_define FPGA -flatten_hierarchy none

create_clock -name chip_clk -period 16.6 [get_ports clk]
create_clock -name pin_clk  -period 20.0 [get_ports {ui_in[4]}]
set_clock_groups -asynchronous -group [get_clocks chip_clk] -group [get_clocks pin_clk]

report_cdc -details      -file [file join $out cdc.txt]
report_cdc -summary      -file [file join $out cdc_summary.txt]
report_clock_interaction -file [file join $out clock_interaction.txt]
check_timing -verbose    -file [file join $out check_timing.txt]
report_utilization       -file [file join $out utilisation.txt]
puts "Done. Send Claude the files in $out"
