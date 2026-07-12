#!/usr/bin/env bash
# seed_sweep.sh — re-fit the CURRENT synthesis (RTL unchanged) across seeds to find a
# cab-safe placement for the routing-bound wf_rptr->run_len_r critical path. Reuses map
# (db/) so each seed = fit+sta only (~15min). Stops at the first seed with worst-case
# setup slack <= TARGET, then asm + copies releases/<OUTNAME>.rbf.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"
QBIN=/c/intelFPGA_lite/17.0/quartus/bin64
REV=Arcade-SmashTV
OUTNAME="${OUTNAME:-Arcade-UMK3_pwsettle}"
TARGET="${TARGET:--0.90}"          # accept a placement at least this good (<= -0.90)
SEEDS="${SEEDS:-1 2 4 6}"
QSF="$ROOT/$REV.qsf"

worst_slack () {  # min setup slack across corners from the sta report
  grep -E "Worst-case setup slack is" "$ROOT/output_files/$REV.sta.rpt" \
    | sed -E 's/.*is +(-?[0-9.]+).*/\1/' | sort -g | head -1
}

for S in $SEEDS; do
  echo "======== SEED $S ========"
  # set SEED in the QSF (there is exactly one SEED assignment)
  sed -i -E "s/^set_global_assignment -name SEED [0-9]+/set_global_assignment -name SEED $S/" "$QSF"
  grep -E "^set_global_assignment -name SEED " "$QSF"
  echo "-- fit --"
  "$QBIN/quartus_fit" $REV -c $REV 2>&1 | grep -iE "error|successful" | tail -2
  echo "-- sta --"
  "$QBIN/quartus_sta" $REV -c $REV 2>&1 | grep -iE "Worst-case setup slack" | tail -6
  WS=$(worst_slack)
  echo "SEED $S -> worst setup slack = $WS  (target <= $TARGET)"
  # numeric compare: accept if WS >= TARGET (i.e. less negative / better)
  if awk -v w="$WS" -v t="$TARGET" 'BEGIN{exit !(w+0 >= t+0)}'; then
    echo "==== SEED $S IS CAB-SAFE ($WS >= $TARGET) — asm + copy ===="
    "$QBIN/quartus_asm" $REV -c $REV 2>&1 | grep -iE "error|successful" | tail -1
    mkdir -p releases
    cp -v "output_files/$REV.rbf" "releases/$OUTNAME.rbf"
    echo "SWEEP_DONE seed=$S slack=$WS rbf=releases/$OUTNAME.rbf"
    exit 0
  fi
  echo "SEED $S rejected ($WS worse than $TARGET); trying next"
done
echo "SWEEP_EXHAUSTED — no seed in [$SEEDS] met $TARGET; best-effort left in QSF (last seed)"
exit 1
