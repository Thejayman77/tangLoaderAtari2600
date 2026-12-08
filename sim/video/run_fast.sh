#!/bin/zsh
# Same video tests as run.sh, using Verilator's timed compiled simulator.
# Requires Verilator and a C++ compiler. Default: all nine cases.
set -e -o pipefail
cd ${0:A:h}
TL=${TANGLOADER:-../../../tangLoader}
VIDEO_SRC=${VIDEO_SRC:-../../src/a26_video.v}
(( $# )) || set -- 1 2 3 4 5 6 7 8 9
DIR=$(mktemp -d)
trap 'rm -rf "$DIR"' EXIT
for t in "$@"; do
 verilator --binary --timing -Wno-fatal --top-module tb -DSIM ${=SIM_DEFS} -DTEST=$t \
  --Mdir "$DIR/test-$t" -o test-video tb_video.v \
  $TL/fabric/sdram/sim/sdram_model.v $TL/fabric/sdram/tl_sdram.v \
  "$VIDEO_SRC" ../../src/a26_clock.v ../../src/a26_blend.v > "$DIR/compile-$t.log" 2>&1 || { cat "$DIR/compile-$t.log"; exit 1; }
 "$DIR/test-$t/test-video" | tee "$DIR/result-$t.log"
 grep -qx PASS "$DIR/result-$t.log" || { echo "test $t: no PASS"; exit 1; }
done
echo 'all compiled video tests passed'
