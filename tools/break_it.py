"""Does the test bench notice a broken chip?  Break the RTL in one place at a time and
run every test.  "CONTROL" changes nothing and must pass.  Usage: python3 tools/break_it.py
"""
import os
import re
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WORK = "/tmp/remora_break_it"
# (file, text, replacement, what it breaks)
M = [('engine_core.v', '`default_nettype none', '`default_nettype none', 'CONTROL: nothing changed'),
     ('engine_clock.v','gate_i (idle_i)','gate_i (1\'b1)','framed gate ignores chip select'),
     ('engine_clock.v','.rst_ni  (pin_open),','.rst_ni  (1\'b1),','pin gate never closes'),
     ('engine_clock.v','kill_d = forced_q;','kill_d = 1\'b0;','force does nothing to a dead clock'),
     ('engine_core.v','ld_op_i == LD_PROG','ld_op_i == LD_DATA','loader writes the wrong memory'),
     ('engine_core.v','always @(negedge clk_i or negedge clear_ni) begin','always @(posedge clk_i or negedge clear_ni) begin','output changes on the wrong edge'),
     ('engine_core.v','wire [31:0] ir       = started_q ? pm_rdata_i : cfg_entry_i;','wire [31:0] ir       = pm_rdata_i;','no saved first instruction'),
     ('engine_core.v','byte_first = dm_rdata_i[{isr_q[0], data_i[0], 3\'b000} +: 8]','byte_first = dm_rdata_i[{data_i[0], isr_q[0], 3\'b000} +: 8]','last two address bits swapped'),
     ('engine_core.v','(crc_q == cfg_residue_i)','1\'b1','checksum always good'),
     ('tt_um_ranahunter10_remora.v','eng_rst_n & exec & !(cfg_framed & bus_idle)','eng_rst_n & exec','chip select does not restart the program'),
     ('spike_host.v','(count_q == 6\'d48)','(count_q >= 6\'d40)','short host frames accepted'),
     ('engine_core.v','cfg_two_bit_i ? crc_2 : crc_1;','crc_1;','second data bit left out of the checksum')]

for name, old, new, why in M:
    shutil.rmtree(WORK, ignore_errors=True)
    shutil.copytree(ROOT, WORK, ignore=shutil.ignore_patterns(".git", "sim_build", "formal"))
    path = f"{WORK}/src/{name}"
    text = open(path).read()
    assert old in text, (name, old)
    open(path, "w").write(text.replace(old, new, 1))
    out = subprocess.run(["timeout", "180", "make"], cwd=f"{WORK}/test", env=dict(os.environ, PWD=f"{WORK}/test"),
                         capture_output=True, text=True).stdout
    failed = re.findall(r"\*\* test\.(\w+)\s+FAIL", out)
    print("noticed" if failed else "passed " if "TESTS=" in out else "NO RUN ", why, "->", ", ".join(failed))
    sys.stdout.flush()
