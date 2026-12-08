#!/bin/zsh
# Build the save-state simulation (Verilator) into jsj/sim_ss/obj.
#   jsj/sim_ss/run.sh                  build only
#   jsj/sim_ss/run.sh ROM FRAMES [...]  build, then run (args go to Vtb_ss)
set -e
ROOT=${0:A:h:h:h}
OBJ=${OBJ:-$ROOT/jsj/sim_ss/obj}   # OBJ=dir: build elsewhere (e.g. while a test runs)
mkdir -p $OBJ
cat > $OBJ/config.sv <<'PKG'
package configPackage;
    localparam SDRAM_DATA_WIDTH = 32;
    localparam SDRAM_ROW_WIDTH = 11;
    localparam SDRAM_COL_WIDTH = 8;
    localparam SDRAM_BANK_WIDTH = 2;
endpackage
PKG
S=$ROOT/src
FILES=(
    $OBJ/config.sv
    $S/t65/T65_Pack.v $S/t65/T65_ALU.v $S/t65/T65_MCode.v $S/t65/T65.v
    $S/compat.v $S/dpram.v
    $S/apu.v $S/ppu.v $S/nes.v $S/cart.sv $S/game_loader.v
    $S/mappers/generic.sv $S/mappers/MMC1.sv $S/mappers/MMC2.sv $S/mappers/MMC3.sv
    $S/mappers/MMC5.sv $S/mappers/Sunsoft.sv
    $S/verilator/sdram_sim.v
    $ROOT/jsj/tl_nes/tl_nes_ss.sv
    $ROOT/jsj/sim_ss/tb_ss.sv
)
verilator --cc --exe --build -j 8 -O3 --top-module tb_ss -Mdir $OBJ -I$ROOT/jsj/tl_nes \
    -Wno-fatal -Wno-WIDTH -Wno-CASEINCOMPLETE -Wno-UNOPTFLAT -Wno-LATCH \
    -Wno-MULTIDRIVEN -Wno-SYMRSVDWORD -Wno-IMPLICIT -Wno-ENUMVALUE -Wno-TIMESCALEMOD \
    -Wno-INITIALDLY -Wno-BLKANDNBLK -Wno-COMBDLY -Wno-UNSIGNED -Wno-CMPCONST \
    --x-assign 0 --x-initial 0 $SSDEF \
    $FILES $ROOT/jsj/sim_ss/sim_main.cpp -o Vtb_ss > $OBJ/build.log 2>&1 || { grep -E '%Error' $OBJ/build.log | head -30; exit 1; }
[[ $# -gt 0 ]] && exec $OBJ/Vtb_ss "$@"
exit 0
