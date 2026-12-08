#!/bin/zsh
# Budget build (docs/MEMORY_BUDGET.md): FB_BUFS=0|1|2 ROM_KB=32|64 (0: line buffer only) zsh experiments/budget/run.sh
#   TANGLOADER=dir (default ../tangLoader), BUILD=dir (default experiments/budget/build_<fb>fb_<rom>k)
set -e
ROOT=${0:A:h:h:h}
IDE=${GOWIN_EDA:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA}/IDE
FB=${FB_BUFS:-1}; RK=${ROM_KB:-32}
BUILD=${BUILD:-$ROOT/experiments/budget/build_${FB}fb_${RK}k}
TL=${TANGLOADER:-$ROOT/../tangLoader}
[[ -f $TL/fabric/shell/tl_shell.v ]] || { echo "tangLoader fabric not found at $TL"; exit 1; }
TL=${TL:A}
rm -rf $BUILD && mkdir -p $BUILD
printf '`define FB_BUFS %s\n`define ROM_KB %s\n`define TL_FONT_HEX "%s"\n' $FB $RK $TL/fabric/osd/font8x16.hex > $BUILD/defines.v
[[ $FB == 0 ]] && echo '`define FB_LINES' >> $BUILD/defines.v
export DYLD_LIBRARY_PATH=$IDE/lib DYLD_FRAMEWORK_PATH=$IDE/lib
cd $BUILD
$IDE/bin/gw_sh $ROOT/experiments/budget/budget.tcl $ROOT $BUILD $TL > gw_sh.log 2>&1 || true
grep -E '^ERROR' gw_sh.log || true
[[ -f $BUILD/impl/pnr/budget.fs ]] && echo "built $BUILD" || echo "no bitstream (see $BUILD/gw_sh.log)"
grep -E '^\s*(Logic|Register|BSRAM|SSRAM|CLS)\b' $BUILD/impl/pnr/budget.rpt.txt 2>/dev/null || true
