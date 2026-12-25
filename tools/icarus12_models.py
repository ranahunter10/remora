"""Icarus 12 ignores the delayed_* outputs of $setuphold, so IHP's flop models stay
unknown. This writes a copy of the models with those signals wired straight through.
Only needed for gate-level runs on an older Icarus; GitHub's version handles them.

Usage: icarus12_models.py <sg13cmos5l_stdcell.v> <output.v>
"""
import re
import sys

text = open(sys.argv[1]).read()


def wire(match):
    names = re.findall(r"delayed_\w+", match[0])
    return match[0] + "".join(f"\n\tassign {n} = {n[len('delayed_'):]};" for n in names)


text, count = re.subn(r"wire\s+delayed_\w+(?:\s*,\s*delayed_\w+)*\s*;", wire, text)
open(sys.argv[2], "w").write(text)
print(f"{count} declarations wired through")
