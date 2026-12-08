#!/bin/zsh
# Display-mode test core: H_TOT=1538 V_TOT=625 zsh experiments/vmode/run.sh
#   -> experiments/vmode/build_<H>x<V>/impl/pnr/vmode.fs
set -e
ROOT=${0:A:h:h:h}
IDE=${GOWIN_EDA:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA}/IDE
H=${H_TOT:-1538}; V=${V_TOT:-625}
BUILD=${BUILD:-$ROOT/experiments/vmode/build_${H}x${V}}
TL=${TANGLOADER:-$ROOT/../tangLoader}; TL=${TL:A}
rm -rf $BUILD && mkdir -p $BUILD
printf '`define H_TOT %s\n`define V_TOT %s\n' $H $V > $BUILD/defines.v
export DYLD_LIBRARY_PATH=$IDE/lib DYLD_FRAMEWORK_PATH=$IDE/lib
cd $BUILD
$IDE/bin/gw_sh $ROOT/experiments/vmode/vmode.tcl $ROOT $BUILD $TL > gw_sh.log 2>&1 || true
grep -E '^ERROR' gw_sh.log || true
[[ -f $BUILD/impl/pnr/vmode.fs ]] && echo "built $BUILD/impl/pnr/vmode.fs" || echo "no bitstream (see $BUILD/gw_sh.log)"
