#!/bin/zsh
# Pause test for nes_video (tb_genlock.sv), several seeds.
set -e
HERE=${0:A:h}; ROOT=${HERE:h:h}
mkdir -p $HERE/build_genlock && cd $HERE/build_genlock
verilator --binary --timing -Wno-fatal -Wno-WIDTH -Wno-CASEINCOMPLETE --top-module tb \
	$HERE/tb_genlock.sv $ROOT/jsj/rtl/nes_video.sv $HERE/dvi_stub.v -o tb > verilate.log 2>&1 \
	|| { tail -30 verilate.log; exit 1; }
rc=0
for s in 1 5 8; do
	echo "== seed $s"; ./obj_dir/tb +seed=$s > out_$s.txt; grep -E "PASS|FAIL" out_$s.txt || rc=1
	grep -q PASS out_$s.txt || rc=1
done
exit $rc
