#!/bin/zsh
# Build the nes_video testbench with Verilator and check every mode (3 aspects x smooth/nearest x overscan shown/hidden)
# against check_video.py. Output in jsj/sim/build/.
set -e
HERE=${0:A:h}; ROOT=${HERE:h:h}
mkdir -p $HERE/build && cd $HERE/build
verilator --binary --timing -Wno-fatal -Wno-WIDTH -Wno-CASEINCOMPLETE --top-module tb \
	$HERE/tb_nes_video.sv $ROOT/jsj/rtl/nes_video.sv $HERE/dvi_stub.v -o tb > verilate.log 2>&1 \
	|| { tail -30 verilate.log; exit 1; }
rc=0
for a in 0 1 2; do for s in 1 0; do for h in 0 1; do
	./obj_dir/tb +aspect=$a +smooth=$s +hide=$h +out=frame_a${a}_s${s}_h${h}.ppm | tail -3
	python3 $HERE/check_video.py frame_a${a}_s${s}_h${h}.ppm $a $s $h || rc=1
done; done; done
exit $rc
