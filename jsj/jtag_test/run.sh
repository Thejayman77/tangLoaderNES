#!/bin/zsh
# GW_JTAG user-register test. Output: jsj/jtag_test/build/impl/pnr/jtag_test.fs
set -e
ROOT=${0:A:h:h:h}
IDE=${GOWIN_EDA:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA}/IDE
BUILD=$ROOT/jsj/jtag_test/build
rm -rf $BUILD && mkdir -p $BUILD
cd $BUILD
echo 'create_clock -name clk_27 -period 37.037 [get_ports {clk_27}]' > jtag_test.sdc
export DYLD_LIBRARY_PATH=$IDE/lib DYLD_FRAMEWORK_PATH=$IDE/lib
$IDE/bin/gw_sh $ROOT/jsj/jtag_test/jtag_test.tcl $ROOT $BUILD > gw_sh.log 2>&1 || true
grep -E '^(ERROR|WARN)' gw_sh.log || true
FS=$BUILD/impl/pnr/jtag_test.fs
[[ -f $FS ]] || { echo "no bitstream: $FS"; exit 1; }
echo "built $FS"
