#!/usr/bin/env bash
# Live Wolf DCS reset de-click regression. No Quartus build.
set -euo pipefail

export PATH="/c/iverilog/bin:/usr/local/bin:/usr/bin:/bin"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TB=tb_wolf_dcs_host_reset_fade
OUT="$ROOT/sim/build/$TB.vvp"
LOG="$ROOT/sim/build/$TB.log"

mkdir -p "$ROOT/sim/build"
iverilog -g2012 -I "$ROOT/rtl/dcs" -s "$TB" -o "$OUT" \
  "$ROOT/rtl/dcs/adsp2105.sv" \
  "$ROOT/rtl/wolf/wolf_dcs_board.sv" \
  "$ROOT/sim/$TB.sv"

cd "$ROOT"
vvp -n "$OUT" | tee "$LOG"
grep -q '^PASS wolf_dcs_host_reset_fade' "$LOG"
