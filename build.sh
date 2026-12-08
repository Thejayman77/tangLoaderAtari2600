#!/bin/zsh
# Build the core: zsh build.sh  ->  build/impl/pnr/a2600.fs
#   TANGLOADER=dir (default ../tangLoader), BUILD=dir (default build)
set -e
ROOT=${0:A:h}
IDE=${GOWIN_EDA:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA}/IDE
BUILD=${BUILD:-$ROOT/build}
TL=${TANGLOADER:-$ROOT/../tangLoader}
[[ -f $TL/fabric/shell/tl_shell.v ]] || { echo "tangLoader fabric not found at $TL"; exit 1; }
TL=${TL:A}
python3 $ROOT/tools/gen_tables.py > /dev/null
rm -rf $BUILD && mkdir -p $BUILD
printf '`define TL_FONT_HEX "%s"\n`define A26_PALETTE_HEX "%s"\n`define A26_MSG_HEX "%s"\n`define A26_TYPES_HEX "%s"\n' \
	$TL/fabric/osd/font8x16.hex $ROOT/src/a26_palette.hex $ROOT/src/a26_msg.hex $ROOT/src/a26_types.hex > $BUILD/defines.v
export DYLD_LIBRARY_PATH=$IDE/lib DYLD_FRAMEWORK_PATH=$IDE/lib
cd $BUILD
$IDE/bin/gw_sh $ROOT/src/a2600.tcl $ROOT $BUILD $TL > gw_sh.log 2>&1 || true
grep -E '^ERROR' gw_sh.log || true
[[ -f $BUILD/impl/pnr/a2600.fs ]] && echo "built $BUILD/impl/pnr/a2600.fs" || { echo "no bitstream (see $BUILD/gw_sh.log)"; exit 1; }
grep -E '^\s*(Logic|Register|BSRAM|SSRAM|CLS)\b' $BUILD/impl/pnr/a2600.rpt.txt 2>/dev/null || true
