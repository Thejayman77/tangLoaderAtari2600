#!/bin/zsh
# a26_cartsel: per-game Cart type / Cart RAM and the size checks. SIM_DEFS=-DFORCE_FAIL must make it fail.
set -e -o pipefail
cd ${0:A:h}
iverilog -g2012 ${=SIM_DEFS} -o tb.vvp tb_cartsel.v ../../src/a26_cartsel.v
out=$(vvp -n tb.vvp) || { print -r -- "$out"; echo "simulator FAILED"; exit 1 }
print -r -- "$out"
print -r -- "$out" | grep -qx PASS || { echo "no PASS line"; exit 1 }
