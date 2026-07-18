#!/usr/bin/env bash
# Refit the current synthesis across seeds and accept only a placement that
# closes every reported setup and hold corner. The mapped database is reused,
# so each candidate runs fitter plus TimeQuest before any RBF is assembled.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

QBIN=/c/intelFPGA_lite/17.0/quartus/bin64
REV=Arcade-SmashTV
OUTNAME="${OUTNAME:-Arcade-UMK3_pwsettle}"
QOUT="${QOUT:-output_files/q256}"
TARGET_SETUP="${TARGET_SETUP:-0.20}"
TARGET_HOLD="${TARGET_HOLD:-0.00}"
SEEDS="${SEEDS:-1 2 4 6}"
FIT_PARALLEL="${FIT_PARALLEL:-4}"
QSF="$ROOT/$REV.qsf"

worst_slack () {
  local kind="$1"
  grep -E "Worst-case ${kind} slack is" "$ROOT/$QOUT/$REV.sta.rpt" \
    | sed -E 's/.*is +(-?[0-9.]+).*/\1/' | sort -g | head -1
}

for S in $SEEDS; do
  echo "======== SEED $S ========"
  sed -i -E "s/^set_global_assignment -name SEED [0-9]+/set_global_assignment -name SEED $S/" "$QSF"
  grep -E "^set_global_assignment -name SEED " "$QSF"

  echo "-- fit --"
  "$QBIN/quartus_fit" $REV -c $REV --parallel="$FIT_PARALLEL" 2>&1 \
    | tee "build_syn/seed_${S}_fit.log" \
    | grep -iE "error|successful" | tail -3
  echo "-- sta --"
  "$QBIN/quartus_sta" $REV -c $REV 2>&1 \
    | tee "build_syn/seed_${S}_sta.log" \
    | grep -iE "Worst-case (setup|hold) slack|error|successful" | tail -12

  WS="$(worst_slack setup)"
  WH="$(worst_slack hold)"
  echo "SEED $S -> setup=$WS (target >= $TARGET_SETUP), hold=$WH (target >= $TARGET_HOLD)"

  mkdir -p build_syn/seed_sweep
  cp -f "$QOUT/$REV.fit.summary" "build_syn/seed_sweep/seed_${S}.fit.summary"
  cp -f "$QOUT/$REV.sta.summary" "build_syn/seed_sweep/seed_${S}.sta.summary"

  if [[ -n "$WS" && -n "$WH" ]] &&
     awk -v w="$WS" -v t="$TARGET_SETUP" 'BEGIN{exit !(w+0 >= t+0)}' &&
     awk -v w="$WH" -v t="$TARGET_HOLD" 'BEGIN{exit !(w+0 >= t+0)}'; then
    echo "==== SEED $S IS CAB-SAFE -- asm + copy ===="
    "$QBIN/quartus_asm" $REV -c $REV 2>&1 \
      | tee "build_syn/seed_${S}_asm.log" \
      | grep -iE "error|successful" | tail -3
    mkdir -p releases
    cp -v "$QOUT/$REV.rbf" "releases/$OUTNAME.rbf"
    echo "SWEEP_DONE seed=$S setup=$WS hold=$WH rbf=releases/$OUTNAME.rbf"
    exit 0
  fi

  echo "SEED $S rejected; trying next"
done

echo "SWEEP_EXHAUSTED -- no seed in [$SEEDS] met setup/hold targets"
exit 1
