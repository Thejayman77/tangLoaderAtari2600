#!/bin/zsh
# The upstream machine (VHDL) in GHDL, running the generated test cart:
# frames must come out at 262 lines. Base for the save-state tests.
#   GHDL=path/to/ghdl (default ~/ghdl/ghdl-llvm-6.0.0-macos15-aarch64/bin/ghdl)
set -e
D=${0:A:h}; R=${D:h:h}; U=$R/upstream/a2600nano
G=${GHDL:-$HOME/ghdl/ghdl-llvm-6.0.0-macos15-aarch64/bin/ghdl}
W=$D/work; rm -rf $W; mkdir -p $W
O=(--std=08 -frelaxed -fsynopsys --workdir=$W)
python3 $R/tools/testcart/a26test.py $W/test.a26 > /dev/null
python3 -c "import sys; d=open(sys.argv[1],'rb').read(); open(sys.argv[2],'w').write('\n'.join('%02x'%b for b in d))" $W/test.a26 $W/test.hex
F=(t65/T65_Pack.vhd t65/T65_ALU.vhd t65/T65_MCode.vhd t65/T65.vhd TIA/Common.vhd TIA/NTSCLookups.vhd TIA/VGAColorTable.vhd
   TIA/audio_argh2600.vhd TIA/TIA.vhd ../../sim/ramx8_mem.vhd A6507.vhd A6532.vhd A2601Core.vhd A2601top.vhd)
cd $W
show() { grep -v -i "warning\|^ *\^\|metavalue\|numeric_std" $1 || true; }
if ! $G -a $O ${F/#/$U/} $D/tb_machine.vhd > analyze.log 2>&1; then show analyze.log; echo "FAIL: analysis"; exit 1; fi
if ! $G -e $O tb_machine > elab.log 2>&1; then show elab.log; echo "FAIL: elaboration"; exit 1; fi
st=0; $G -r $O tb_machine > run.log 2>&1 || st=$?
grep frame run.log || true
(( st == 0 )) || { show run.log; echo "FAIL: simulator exit status $st"; exit 1; }
! grep -q -E "assertion (error|failure)|error:" run.log || { show run.log; echo "FAIL: simulator error"; exit 1; }
n=$(grep -c "frame [1-5]: 262 lines" run.log || true)
(( n == 5 )) && { echo "PASS: 5 frames of 262 lines"; exit 0; } || { echo "FAIL"; exit 1; }
