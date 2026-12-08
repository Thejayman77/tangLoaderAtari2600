#!/bin/zsh
# a26_switches: taps, holds, the hotkey. SIM_DEFS=-DFORCE_FAIL must make it fail.
set -e -o pipefail
cd ${0:A:h}
iverilog -g2012 ${=SIM_DEFS} -o tb.vvp tb_switches.v ../../src/a26_switches.v
out=$(vvp -n tb.vvp) || { print -r -- "$out"; echo "simulator FAILED"; exit 1 }
print -r -- "$out"
print -r -- "$out" | grep -qx PASS || { echo "no PASS line"; exit 1 }
