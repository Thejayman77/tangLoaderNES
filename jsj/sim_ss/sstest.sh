#!/bin/zsh
# Save-state round trip in the sim for one ROM:
#   jsj/sim_ss/sstest.sh ROM A M SEED [PADS]
# Saves at a random clock (SEED) in frame A, checks the M frames after a load
# match the M frames after the save (H1 == H2), and that saving changed
# nothing (H1 == H0, a run with no pause or save).
set -e
ROOT=${0:A:h:h:h}
V=${VTB:-$ROOT/jsj/sim_ss/obj/Vtb_ss}
ROM=$1 A=$2 M=$3 SEED=$4
PADS=${5:-"100:08,104:00,160:08,164:00,220:08,224:00,280:01,284:00,300:80,340:81,360:80,420:82,440:80,500:81,520:80,600:88,604:80"}
T=$(mktemp -d)
$V $ROM 0 --pads $PADS --ss $A $M $SEED > $T/ss.txt 2>$T/ss.err && R=0 || R=$?
$V $ROM 0 --pads $PADS --ss $A $M $SEED --nosave > $T/h0.txt 2>/dev/null
grep '^h ' $T/ss.txt > $T/h1.txt || true
grep '^h ' $T/h0.txt > $T/h0b.txt || true
N=${ROM:t:r}
if cmp -s $T/h1.txt $T/h0b.txt; then H0=same; else H0=DIFFERENT; fi
echo "$N A=$A M=$M seed=$SEED: $(grep -E 'PASS|FAIL' $T/ss.txt || tail -1 $T/ss.err) | save changed nothing: $H0"
rm -rf $T
[[ $R == 0 && $H0 == same ]]
