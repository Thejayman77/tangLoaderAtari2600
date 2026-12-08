#!/bin/zsh
# Extract the production output timing; check frame totals, sync and machine ratio.
set -e -o pipefail
ROOT=${0:A:h:h:h}
DIR=$(mktemp -d)
trap 'rm -rf "$DIR"' EXIT
python3 - "${TIMING_TOP:-$ROOT/src/a2600_top.v}" "$DIR/timing.vh" <<'PY'
import pathlib,sys
s=pathlib.Path(sys.argv[1]).read_text()
constants=s[s.index('\tlocalparam H_TOT'):s.index('\n',s.index('\tlocalparam H_TOT'))]
a=s.index('\talways @(posedge pclk) begin',s.index('// ---- screen timing:'))
z=s.index('\n\n\t// ---- picture path',a)
x=s.index('\treg [7:0] de_d');y=s.index('\n\twire [23:0] dim',x)
pathlib.Path(sys.argv[2]).write_text(constants+'\n'+s[a:z]+'\n'+s[x:y]+'\n')
PY
iverilog -g2012 -I "$DIR" -o "$DIR/tb.vvp" "$ROOT/sim/output/tb.v" "$ROOT/src/a26_clock.v"
vvp -n "$DIR/tb.vvp"
