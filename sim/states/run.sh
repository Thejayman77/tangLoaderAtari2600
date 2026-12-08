#!/bin/zsh
# Save-state proof in GHDL (docs/STATES.md section 7): a machine saved and
# loaded at random points must match an unstopped reference cycle for cycle,
# and end in the same state.
#   zsh sim/states/run.sh [MAXC [SEED]]
#   CART=test|f8|e7|dpc|all (default all): the tangLoader test cartridge
#     (4 KB, a26test.py) and the synthetic ones (carts.py): F8 bank switching,
#     E7 with its RAM, DPC
#   MUT=n: a deliberately broken build that must FAIL (the test of the test):
#     1 the CPU's asynchronous resets not held off during a burst
#     2 the TIA's colour output register left off the chain
#     3 the RAMs' machine-side writes not held off during a burst
#     4 one RIOT RAM byte not written back on a load
#     5 the cartridge bank register's low bit loaded wrong
#     6 DPC music fetchers stepped on a read with music on, not off (the
#       upstream bug; CART=dpc, caught by the fetcher 5-7 checks)
#   GHDL=path/to/ghdl (default ~/ghdl/ghdl-llvm-6.0.0-macos15-aarch64/bin/ghdl)
set -e
D=${0:A:h}; R=${D:h:h}; U=$R/upstream/a2600nano
G=${GHDL:-$HOME/ghdl/ghdl-llvm-6.0.0-macos15-aarch64/bin/ghdl}
MAXC=${1:-600000}; SEED=${2:-1}; CART=${CART:-all}
W=$D/work; rm -rf $W; mkdir -p $W
MUT=${MUT:-0}; NEXP=1042
cp -R $U $W/src; U=$W/src
case $MUT in
	1) sed -i '' "s/if Res_n_i = '0' and ss_en = '0' then/if Res_n_i = '0' then/" $U/t65/T65.vhd ;;
	2) sed -i '' -e 's/int_colu <= t5 \& int_colu(6 downto 1);/int_colu <= int_colu;/' -e 's/t6 <= int_colu(0);/t6 <= t5;/' $U/TIA/TIA.vhd; NEXP=1035 ;;
	3) sed -i '' "s/    cea <= not ss_en;/    cea <= '1';/" $U/A6532.vhd ;;
	6) sed -i '' "s/DpcMusicModes(w_index_v - 5)(4) = '0'/DpcMusicModes(w_index_v - 5)(4) = '1'/" $U/A2601top.vhd
	   grep -q "DpcMusicModes(w_index_v - 5)(4) = '1'" $U/A2601top.vhd || { echo "FAIL: mutation 6 not applied"; exit 1; } ;;
esac
O=(--std=08 -frelaxed -fsynopsys --workdir=$W)
python3 $R/tools/testcart/a26test.py $W/test.a26 > /dev/null
python3 -c "import sys; d=open(sys.argv[1],'rb').read(); open(sys.argv[2],'w').write('\n'.join('%02x'%b for b in d))" $W/test.a26 $W/test.hex
python3 $D/carts.py $W > /dev/null
F=(t65/T65_Pack.vhd t65/T65_ALU.vhd t65/T65_MCode.vhd t65/T65.vhd TIA/Common.vhd TIA/NTSCLookups.vhd TIA/VGAColorTable.vhd
   TIA/audio_argh2600.vhd TIA/TIA.vhd A6507.vhd A6532.vhd A2601Core.vhd A2601top.vhd)
cd $W
# each step must succeed on its own; the logs are kept whole for the verdict
# (only the display drops GHDL's warnings)
show() { grep -v -i "warning\|shared variable\|^ *\^\|metavalue\|numeric_std" $1 || true; }
if ! $G -a $O $R/sim/ramx8_mem.vhd ${F/#/$U/} $D/tb_pkg.vhd $D/tb_mach.vhd $D/tb_ss.vhd > analyze.log 2>&1; then show analyze.log; echo "FAIL: analysis"; exit 1; fi
if ! $G -e $O tb_ss > elab.log 2>&1; then show elab.log; echo "FAIL: elaboration"; exit 1; fi
# name, file, size, forced bank-switching type (0 = from the size)
typeset -A SZ BS
SZ=(test 4096 f8 8192 e7 16384 dpc 10240); BS=(test 0 f8 0 e7 12 dpc 7)
[[ $CART == all ]] && carts=(test f8 e7 dpc) || carts=($CART)
rc=0
for c in $carts; do
	echo "== $c"
	st=0
	$G -r $O tb_ss -gHEX=$c.hex -gROMSZ=$SZ[$c] -gBS=$BS[$c] -gMAXC=$MAXC -gSEED=$SEED -gNEXP=$NEXP -gMUT=$MUT > $c.log 2>&1 || st=$?
	show $c.log
	if (( st != 0 )); then echo "FAIL: simulator exit status $st"; rc=1
	elif grep -q -E "FAIL|assertion (error|failure)|:error:|error:" $c.log; then rc=1
	elif ! grep -q "^PASS" $c.log; then echo "FAIL: no PASS"; rc=1
	fi
done
exit $rc
