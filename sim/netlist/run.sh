#!/bin/zsh
# Gowin netlist check (docs/STATES.md 11.1a): synthesize the machine alone
# (A2601top) with Gowin, simulate the netlist with Icarus Verilog and Gowin's
# primitive library, simulate the VHDL source with GHDL, same cartridge and
# inputs, and compare every clock (ROM address, colour, syncs, blanks, both
# sound channels; X in the source simulation matches anything). It caught
# Gowin's VHDL front end binding defaulted ports wrongly, which GHDL alone
# cannot see.
#   zsh sim/netlist/run.sh [NCYC]   (default 400000 clocks, ~1 min)
set -e
D=${0:A:h}; R=${D:h:h}; U=$R/upstream/a2600nano
IDE=${GOWIN_EDA:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA}/IDE
G=${GHDL:-$HOME/ghdl/ghdl-llvm-6.0.0-macos15-aarch64/bin/ghdl}
NCYC=${1:-400000}
W=$D/work; rm -rf $W; mkdir -p $W; cd $W
python3 $R/tools/testcart/a26test.py test.a26 > /dev/null
python3 -c "import sys; d=open(sys.argv[1],'rb').read(); open(sys.argv[2],'w').write('\n'.join('%02x'%b for b in d))" test.a26 test.hex
F=(t65/T65_Pack.vhd t65/T65_ALU.vhd t65/T65_MCode.vhd t65/T65.vhd TIA/Common.vhd TIA/NTSCLookups.vhd TIA/VGAColorTable.vhd
   TIA/audio_argh2600.vhd TIA/TIA.vhd A6507.vhd A6532.vhd A2601Core.vhd A2601top.vhd)
# Gowin: the machine alone
{
	echo "set_device GW2AR-LV18QN88C8/I7 -name GW2AR-18 -device_version C"
	echo "add_file -type verilog $R/src/ramx8_mem.v"
	for f in $F; do echo "add_file -type vhdl $U/$f"; done
	echo "set_option -synthesis_tool gowinsynthesis"
	echo "set_option -top_module A2601top"
	echo "set_option -vhdl_std vhd2008"
	echo "set_option -output_base_name m"
	echo "run syn"
} > m.tcl
DYLD_LIBRARY_PATH=$IDE/lib DYLD_FRAMEWORK_PATH=$IDE/lib $IDE/bin/gw_sh m.tcl > syn.log 2>&1 || true
[[ -f impl/gwsynthesis/m.vg ]] || { grep -a "^ERROR" syn.log; echo "FAIL: Gowin synthesis"; exit 1; }
if ! iverilog -g2012 -s tbn -DNCYC=$NCYC -o tb_net.vvp $D/tb_net.v impl/gwsynthesis/m.vg $IDE/simlib/gw2a/prim_sim.v > iv.log 2>&1; then
	grep -v -i "warning\|sorry" iv.log; echo "FAIL: Icarus compile"; exit 1; fi
vvp -n tb_net.vvp > vvp.log 2>&1 || { tail -5 vvp.log; echo "FAIL: netlist simulation"; exit 1; }
# GHDL: the source
O=(--std=08 -frelaxed -fsynopsys --workdir=$W)
if ! $G -a $O $R/sim/ramx8_mem.vhd ${F/#/$U/} $D/tb_rtl.vhd > a.log 2>&1; then grep -v -i warning a.log; echo "FAIL: analysis"; exit 1; fi
if ! $G -e $O tbr > e.log 2>&1; then grep -v -i warning e.log; echo "FAIL: elaboration"; exit 1; fi
$G -r $O tbr -gNCYC=$NCYC > r.log 2>&1 || { tail -5 r.log; echo "FAIL: source simulation"; exit 1; }
# every clock: field 2 ROM address, 3 colour, 4 syncs/blanks, 5-6 sound
paste -d'|' rtl.trc net.trc | awk -F'|' -v want=$NCYC '
	function eq(x, y,   i, c) { if (length(x) != length(y)) return 0
		for (i = 1; i <= length(x); i++) { c = substr(x, i, 1); if (c != "X" && c != substr(y, i, 1)) return 0 }
		return 1 }
	{ split(toupper($1), a, " "); split(toupper($2), b, " ")
	  for (k = 2; k <= 6; k++) if (!eq(a[k], b[k])) { print "FAIL: clock " NR ": source " $1 ", netlist " $2; bad = 1; exit 1 } }
	END { if (bad) exit 1; if (NR != want) { print "FAIL: " NR " clocks compared"; exit 1 }
	      print "PASS: " NR " clocks, netlist = source" }'
