#!/bin/bash
# Synthesise for CMOS5L and time the result before layout (ideal clocks, no wires).
# Usage: tools/prelayout.sh [slow|typ|fast]   Needs: yosys, OpenSTA as "sta", IHP_PDK
set -e
corner=${1:-slow}; root=$(cd "$(dirname "$0")/.." && pwd); out=${OUT:-/tmp/remora_prelayout}; mkdir -p "$out"
IHP_PDK=${IHP_PDK:-/home/claude/ext/ihppdk}
case $corner in slow) c=slow_1p08V_125C; s=slow_1p08V_125C;; typ) c=typ_1p20V_25C; s=$c;; fast) c=fast_1p32V_m40C; s=fast_1p32V_m55C;; esac
std=$IHP_PDK/ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/lib
ram=$IHP_PDK/ihp-sg13g2/libs.ref/sg13g2_sram/lib/RM_IHPSG13_1P_256x32_c2_bm_bist
top=tt_um_ranahunter10_remora
if [ "$corner" = slow ] || [ ! -e "$out/net.v" ]; then
src=$(ls "$root"/src/*.v | tr "\n" " ")
yosys -q -l "$out/yosys.log" -p "
read_liberty -lib $std/sg13cmos5l_stdcell_typ_1p20V_25C.lib
read_verilog -I$root/src $src
synth -top $top -flatten
dfflibmap -liberty $std/sg13cmos5l_stdcell_typ_1p20V_25C.lib
abc -liberty $std/sg13cmos5l_stdcell_typ_1p20V_25C.lib -D 16600
hilomap -hicell sg13cmos5l_tiehi L_HI -locell sg13cmos5l_tielo L_LO
clean
tee -o $out/stat.txt stat -liberty $std/sg13cmos5l_stdcell_typ_1p20V_25C.lib
check
write_verilog -noattr -noexpr $out/net.v"
fi
cat > "$out/sta.tcl" <<T
set ::env(CLOCK_PERIOD) 16.6
array set ::env {IO_DELAY_CONSTRAINT 20 MAX_FANOUT_CONSTRAINT 10 SYNTH_DRIVING_CELL sg13cmos5l_buf_4/X OUTPUT_CAP_LOAD 6.0
CLOCK_UNCERTAINTY_CONSTRAINT 0.25 CLOCK_TRANSITION_CONSTRAINT 0.15 TIME_DERATING_CONSTRAINT 5 OPENLANE_SDC_IDEAL_CLOCKS 1}
read_liberty $std/sg13cmos5l_stdcell_$c.lib
read_liberty ${ram}_$s.lib
read_verilog $out/net.v
link_design $top
source $root/src/project.sdc
foreach g {chip_clk pin_clk} { puts "== \$g setup"; report_checks -path_delay max -to [get_clocks \$g] -format summary -group_path_count 4 -unique_paths_to_endpoint; puts "== \$g hold"; report_checks -path_delay min -to [get_clocks \$g] -format summary -group_path_count 3 -unique_paths_to_endpoint }
puts "== checks"; check_setup -verbose
source $out/extra.tcl
exit
T
touch "$out/extra.tcl"
sta -no_splash -exit "$out/sta.tcl"
