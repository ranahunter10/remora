# Timing constraints for a chip with two unrelated clocks.
#
# Based on LibreLane's scripts/base.sdc (Apache-2.0), which constrains only the
# first clock in CLOCK_PORT and prints a warning about the others. This file is
# used for placement and routing (PNR_SDC_FILE) and for sign-off (SIGNOFF_SDC_FILE).
#
#   chip_clk  clk        60 MHz   control, host link, and engines in chip-clock mode
#   pin_clk   ui_in[4]   50 MHz   engines in pin-clock mode (the fastest: RMII)
#
# Both clocks reach the engine through src/engine_clock.v, so every engine path is
# timed twice, once against each clock.

set chip_period $::env(CLOCK_PERIOD)
set pin_period  20.0

set clk_port     [get_ports clk]
set pin_clk_port [get_ports {ui_in[4]}]
create_clock $clk_port     -name chip_clk -period $chip_period
create_clock $pin_clk_port -name pin_clk  -period $pin_period

# Nothing is timed from one clock to the other. Every such signal goes through a
# cdc_wire cell and a synchroniser, or stands still while it is used.
set_clock_groups -asynchronous -group {chip_clk} -group {pin_clk}

# The "invert" setting never moves while the pin's clock is in use. Without this line
# the tools mix both polarities and report paths that cannot exist. The two cases are
# mirror images (both halves of the period are equal), so timing one covers both.
set invert_pin [get_pins {u_clock.g_pin.u_pin_xor.u_cell/B}]
if { [llength $invert_pin] != 1 } { error "project.sdc: cannot find the invert input of the pin clock" }
set_case_analysis 0 $invert_pin

# ---- inputs ------------------------------------------------------------------
set clock_ports [list clk {ui_in[4]}]
set data_inputs [list]
foreach port [all_inputs -no_clocks] {
    if { [lsearch -exact $clock_ports [get_property $port full_name]] < 0 } {
        lappend data_inputs $port
    }
}
set io_delay [expr { $chip_period * $::env(IO_DELAY_CONSTRAINT) / 100.0 }]
set_input_delay $io_delay -clock chip_clk $data_inputs

# The engine's data pins also belong to the pin clock.
#   latest: 14 ns after the rising edge. An RMII chip's data (LAN8720 figure, from
#           memory, to be checked), and also SPI data that changes on the falling
#           edge at 10 ns and arrives up to 4 ns later than the clock.
#   earliest: 3 ns after the rising edge (same source).
set bus_inputs [get_ports {ui_in[5] ui_in[6] ui_in[7]}]
set_input_delay -max 14.0 -clock pin_clk -add_delay $bus_inputs
set_input_delay -min  3.0 -clock pin_clk -add_delay $bus_inputs

# As a chip select, ui_in[5] clears a few flops without a clock. The rule outside is
# that it falls at least 5 ns before the first clock edge, so it is not clocked data.
# tools/prelayout.sh reports how long that path really is.
set_false_path -from [get_ports {ui_in[5]}] -to [all_registers -async_pins]

# ---- outputs -----------------------------------------------------------------
set_output_delay $io_delay -clock chip_clk [all_outputs]
# uio[0] changes on the falling edge. At 50 MHz this leaves 5 ns inside the tile.
set bus_outputs [get_ports {uio_out[0] uio_oe[0]}]
set_output_delay -max 5.0 -clock pin_clk -add_delay $bus_outputs
set_output_delay -min 0.0 -clock pin_clk -add_delay $bus_outputs

# ---- electrical limits and margins, as in base.sdc -----------------------------
set_max_fanout $::env(MAX_FANOUT_CONSTRAINT) [current_design]
if { [info exists ::env(MAX_TRANSITION_CONSTRAINT)] } {
    set_max_transition $::env(MAX_TRANSITION_CONSTRAINT) [current_design]
}
if { [info exists ::env(MAX_CAPACITANCE_CONSTRAINT)] } {
    set_max_capacitance $::env(MAX_CAPACITANCE_CONSTRAINT) [current_design]
}
set drive [split $::env(SYNTH_DRIVING_CELL) "/"]
set_driving_cell -lib_cell [lindex $drive 0] -pin [lindex $drive 1] [all_inputs]
set_load [expr { $::env(OUTPUT_CAP_LOAD) / 1000.0 }] [all_outputs]

set_clock_uncertainty $::env(CLOCK_UNCERTAINTY_CONSTRAINT) [all_clocks]
set_clock_transition  $::env(CLOCK_TRANSITION_CONSTRAINT)  [all_clocks]
set_timing_derate -early [expr { 1.0 - $::env(TIME_DERATING_CONSTRAINT) / 100.0 }]
set_timing_derate -late  [expr { 1.0 + $::env(TIME_DERATING_CONSTRAINT) / 100.0 }]

if { [info exists ::env(OPENLANE_SDC_IDEAL_CLOCKS)] && $::env(OPENLANE_SDC_IDEAL_CLOCKS) } {
    unset_propagated_clock [all_clocks]
} else {
    set_propagated_clock [all_clocks]
}
puts "\[INFO] Remora constraints: chip_clk $chip_period ns, pin_clk $pin_period ns, asynchronous."
