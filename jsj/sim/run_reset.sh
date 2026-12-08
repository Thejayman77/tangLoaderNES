#!/bin/zsh
set -e -o pipefail
HERE=${0:A:h}; ROOT=${HERE:h:h}; TL=${TANGLOADER:-$ROOT/../tangLoader}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
python3 - "$ROOT/jsj/tl_nes/tl_nes_top.sv" "$TMP/reset_under_test.vh" <<'PY'
import sys,pathlib
s=pathlib.Path(sys.argv[1]).read_text()
a=s.index('wire nlock, clocks_ready;');b=s.index('`ifndef VERILATOR',a)
pathlib.Path(sys.argv[2]).write_text(s[a:b])
PY
iverilog -g2012 -I "$TMP" -s tb -o "$TMP/test" "$HERE/tb_reset.sv" "$TL/fabric/reset/tl_reset.v"
vvp "$TMP/test"
