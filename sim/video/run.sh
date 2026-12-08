#!/bin/zsh
# Video path simulation (docs/VIDEO.md): zsh sim/video/run.sh [tests...] (default 1-9)
# SIM_DEFS=-DFORCE_FAIL makes every test fail: the runner must then exit nonzero.
set -e -o pipefail
cd ${0:A:h}
TL=${TANGLOADER:-../../../tangLoader}
(( $# )) || set -- 1 2 3 4 5 6 7 8 9
for t in "$@"; do
	iverilog -g2012 -DSIM ${=SIM_DEFS} -DTEST=$t -o tb_$t.vvp tb_video.v $TL/fabric/sdram/sim/sdram_model.v \
		$TL/fabric/sdram/tl_sdram.v ../../src/a26_video.v ../../src/a26_clock.v ../../src/a26_blend.v
	out=$(vvp -n tb_$t.vvp) || { print -r -- "$out" | grep -v '^VCD' | tail -12; echo "test $t: simulator FAILED"; exit 1 }
	print -r -- "$out" | grep -v '^VCD' | tail -12
	print -r -- "$out" | grep -qx PASS || { echo "test $t: no PASS line"; exit 1 }
done
echo "all video tests passed"
