#!/bin/zsh
# Save-state engine test in GHDL (docs/STATES.md section 11.1): a26_machine
# driven through its core registers as the S3 drives it (tb_eng.vhd).
#   zsh sim/states/run_eng.sh [MAXC [SEED]]   CART=test|f8|e7|dpc|all (default all)
#   MUT=n: a deliberately broken engine that must FAIL:
#     1 commit accepted after a RAM write
#     2 a RAM write does not make the machine invalid
#     3 an invalid machine not held (only the session freezes it)
#     4 a load feeds the buffer's bits one place off
#     5 the machine reads the ROM directly after a load, not the chain's copy
#     6 a save burst also rebuilds presentation (realign)
#     7 a save burst makes a commit possible again after a RAM write
#     8 a launch does not restore the signature
#   GHDL=path/to/ghdl (default ~/ghdl/ghdl-llvm-6.0.0-macos15-aarch64/bin/ghdl)
set -e
D=${0:A:h}; R=${D:h:h}; U=$R/upstream/a2600nano
G=${GHDL:-$HOME/ghdl/ghdl-llvm-6.0.0-macos15-aarch64/bin/ghdl}
MAXC=${1:-300000}; SEED=${2:-1}; CART=${CART:-all}
W=$D/work_eng; rm -rf $W; mkdir -p $W
O=(--std=08 -frelaxed -fsynopsys --workdir=$W)
MUT=${MUT:-0}
M=$W/a26_machine.vhd; cp $R/src/a26_machine.vhd $M
mut() { grep -qF -- "$1" $M || { echo "FAIL: mutation $MUT not applied"; exit 1; }; python3 -c "import sys; p=sys.argv[1]; s=open(p).read(); open(p,'w').write(s.replace(sys.argv[2], sys.argv[3], 1))" $M "$1" "$2"; }
case $MUT in
	1) mut "and sig_ok = '1' and ramw = '0' then" "and sig_ok = '1' then" ;;
	2) mut "ram_we <= '1'; invalid <= '1'; ramw <= '1';" "ram_we <= '1'; ramw <= '1';" ;;
	3) mut "fr <= engaged or invalid;" "fr <= engaged;" ;;
	4) mut "ss_i <= bq(bj mod 8) when" "ss_i <= bq((bj + 1) mod 8) when" ;;
	5) mut "rom_a => rom_a, rom_do => rom_do," "rom_a => rom_a, rom_do => rom_q," ;;
	6) mut "bload <= creg_wdata(1); bj <= 0;" "bload <= creg_wdata(1); realign_r <= '1'; bj <= 0;" ;;
	7) mut "bload <= creg_wdata(1); bj <= 0;" "bload <= creg_wdata(1); ramw <= '0'; bj <= 0;" ;;
	8) mut "if mreset = '1' then sig <= SIGV; end if;" "null;" ;;
esac
python3 $R/tools/testcart/a26test.py $W/test.a26 > /dev/null
python3 -c "import sys; d=open(sys.argv[1],'rb').read(); open(sys.argv[2],'w').write('\n'.join('%02x'%b for b in d))" $W/test.a26 $W/test.hex
python3 $D/carts.py $W > /dev/null
F=(t65/T65_Pack.vhd t65/T65_ALU.vhd t65/T65_MCode.vhd t65/T65.vhd TIA/Common.vhd TIA/NTSCLookups.vhd TIA/VGAColorTable.vhd
   TIA/audio_argh2600.vhd TIA/TIA.vhd A6507.vhd A6532.vhd A2601Core.vhd A2601top.vhd)
cd $W
show() { grep -v -i "warning\|shared variable\|^ *\^\|metavalue\|numeric_std" $1 || true; }
if ! $G -a $O $R/sim/ramx8_mem.vhd ${F/#/$U/} $M $D/tb_pkg.vhd $D/tb_eng.vhd > analyze.log 2>&1; then show analyze.log; echo "FAIL: analysis"; exit 1; fi
if ! $G -e $O tb_eng > elab.log 2>&1; then show elab.log; echo "FAIL: elaboration"; exit 1; fi
typeset -A SZ BS
SZ=(test 4096 f8 8192 e7 16384 dpc 10240); BS=(test 0 f8 0 e7 12 dpc 7)
[[ $CART == all ]] && carts=(test f8 e7 dpc) || carts=($CART)
rc=0
for c in $carts; do
	echo "== $c"
	crc=$(python3 -c "import sys,zlib; b=bytes(int(x,16) for x in open(sys.argv[1]).read().split()); print('%08X' % zlib.crc32(b))" $c.hex)
	st=0
	$G -r $O tb_eng -gHEX=$c.hex -gROMSZ=$SZ[$c] -gBS=$BS[$c] -gMAXC=$MAXC -gSEED=$SEED -gCRC=$crc > $c.log 2>&1 || st=$?
	show $c.log
	if (( st != 0 )); then echo "FAIL: simulator exit status $st"; rc=1
	elif grep -q -E "FAIL|assertion (error|failure)|:error:|error:" $c.log; then rc=1
	elif ! grep -q "^PASS" $c.log; then echo "FAIL: no PASS"; rc=1
	fi
done
exit $rc
