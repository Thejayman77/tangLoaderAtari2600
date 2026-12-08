#!/bin/zsh
# Baseline (docs/STATES.md section 7): the machine from before the save-state
# chain (commit c4bbf71) against the current one, chain held off, every
# machine clock, on the test cartridge and the synthetic ones.
#   zsh sim/states/baseline.sh [MAXC]   CART=test|f8|e7|dpc|all (default all)
# The old machine gets the same power-up values the current one declares for
# its sound generators and the DPC clock divider (zero, as the FPGA starts
# them; see PROVENANCE.md), else it would simulate them as unknown, and the
# same DPC music-mode fix (n - 5, step only with music off; STATES.md
# section 9). DPCFIX=0 leaves the old DPC code as it was, DPCFIX=idx fixes
# only the index (both should fail on the DPC cartridge).
set -e
D=${0:A:h}; R=${D:h:h}
G=${GHDL:-$HOME/ghdl/ghdl-llvm-6.0.0-macos15-aarch64/bin/ghdl}
MAXC=${1:-600000}; CART=${CART:-all}; BASE=c4bbf71; DPCFIX=${DPCFIX:-all}
W=$D/work_base; rm -rf $W; mkdir -p $W/orig
F=(t65/T65_Pack.vhd t65/T65_ALU.vhd t65/T65_MCode.vhd t65/T65.vhd TIA/Common.vhd TIA/NTSCLookups.vhd TIA/VGAColorTable.vhd
   TIA/audio_argh2600.vhd TIA/TIA.vhd A6507.vhd A6532.vhd A2601Core.vhd A2601top.vhd)
for f in $F; do mkdir -p $W/orig/${f:h}; git -C $R show ${BASE}:upstream/a2600nano/$f > $W/orig/$f; done
sed -i '' -e "s/^signal toggled, toggled_next : std_logic;/signal toggled, toggled_next : std_logic := '0';/" \
	$W/orig/TIA/audio_argh2600.vhd
sed -i '' -E "s/^signal (cnt3|lfsr4|lfsr5|lfsr9), ([a-z0-9_]+) : std_logic_vector\(([0-9]) downto 0\);/signal \1, \2 : std_logic_vector(\3 downto 0) := (others => '0');/" \
	$W/orig/TIA/audio_argh2600.vhd
sed -i '' "s/^signal DpcClockDivider : unsigned(9 downto 0);/signal DpcClockDivider : unsigned(9 downto 0) := (others => '0');/" $W/orig/A2601top.vhd
if [[ $DPCFIX != 0 ]]; then
	sed -i '' -e 's/DpcMusicModes(5 - w_index_v)/DpcMusicModes(w_index_v - 5)/' $W/orig/A2601top.vhd
	[[ $(grep -c "DpcMusicModes(w_index_v - 5)" $W/orig/A2601top.vhd) == 2 ]] || { echo "FAIL: DPC index fix not applied"; exit 1; }
fi
if [[ $DPCFIX == all ]]; then
	sed -i '' -e "s/DpcMusicModes(w_index_v - 5)(4) = '1'/DpcMusicModes(w_index_v - 5)(4) = '0'/" $W/orig/A2601top.vhd
	[[ $(grep -c "DpcMusicModes(w_index_v - 5)(4) = '0'" $W/orig/A2601top.vhd) == 1 ]] || { echo "FAIL: DPC step fix not applied"; exit 1; }
fi
[[ $(grep -c "(others => '0');\|std_logic := '0';" $W/orig/TIA/audio_argh2600.vhd) -ge 5 && $(grep -c "DpcClockDivider : unsigned(9 downto 0) := " $W/orig/A2601top.vhd) == 1 ]] ||
	{ echo "FAIL: power-up values not applied to the old machine"; exit 1; }
python3 $R/tools/testcart/a26test.py $W/test.a26 > /dev/null
python3 -c "import sys; d=open(sys.argv[1],'rb').read(); open(sys.argv[2],'w').write('\n'.join('%02x'%b for b in d))" $W/test.a26 $W/test.hex
python3 $D/carts.py $W > /dev/null
cd $W
mkdir -p $W/olib
OO=(--std=08 -frelaxed -fsynopsys --work=orig --workdir=$W/olib)
O=(--std=08 -frelaxed -fsynopsys --workdir=$W -P$W/olib)
show() { grep -v -i "warning\|shared variable\|^ *\^\|metavalue\|numeric_std" $1 || true; }
if ! $G -a $OO ${F/#/orig/} > a_orig.log 2>&1; then show a_orig.log; echo "FAIL: analysis (old)"; exit 1; fi
if ! $G -a $O $R/sim/ramx8_mem.vhd ${F/#/$R/upstream/a2600nano/} $D/tb_pkg.vhd $D/tb_base.vhd > a_new.log 2>&1; then show a_new.log; echo "FAIL: analysis"; exit 1; fi
if ! $G -e $O tb_base > elab.log 2>&1; then show elab.log; echo "FAIL: elaboration"; exit 1; fi
typeset -A SZ BS
SZ=(test 4096 f8 8192 e7 16384 dpc 10240); BS=(test 0 f8 0 e7 12 dpc 7)
[[ $CART == all ]] && carts=(test f8 e7 dpc) || carts=($CART)
rc=0
for c in $carts; do
	echo "== $c"
	st=0
	$G -r $O tb_base -gHEX=$c.hex -gROMSZ=$SZ[$c] -gBS=$BS[$c] -gMAXC=$MAXC > $c.log 2>&1 || st=$?
	show $c.log
	if (( st != 0 )); then echo "FAIL: simulator exit status $st"; rc=1
	elif grep -q -E "FAIL|assertion (error|failure)|:error:|error:" $c.log; then rc=1
	elif ! grep -q "^PASS" $c.log; then echo "FAIL: no PASS"; rc=1
	fi
done
exit $rc
