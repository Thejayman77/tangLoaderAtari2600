#!/bin/zsh
set -e -o pipefail
cd ${0:A:h}
TL=${TANGLOADER:-../../../tangLoader}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
iverilog -g2012 -DSIM -s tb -o "$TMP/test" tb.v ../../src/a26_video.v "$TL/fabric/sdram/tl_sdram.v"
vvp "$TMP/test"
