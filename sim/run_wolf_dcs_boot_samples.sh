#!/usr/bin/env bash
# What the DCS DSP PUSHES at boot -- distinguishes an output-stage de-click
# artifact from real garbage computed by the DSP. No Quartus.
set -euo pipefail

export PATH="/c/iverilog/bin:/usr/local/bin:/usr/bin:/bin"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TB=tb_wolf_dcs_boot_samples
OUT="$ROOT/sim/build/$TB.vvp"
LOG="$ROOT/sim/build/$TB.log"

mkdir -p "$ROOT/sim/build"
iverilog -g2012 -I "$ROOT/rtl/dcs" -s "$TB" -o "$OUT" \
  "$ROOT/rtl/dcs/adsp2105.sv" \
  "$ROOT/rtl/wolf/wolf_dcs_board.sv" \
  "$ROOT/sim/$TB.sv"

cd "$ROOT"
vvp -n "$OUT" | tee "$LOG"
grep -q '^PASS wolf_dcs_startup_ramp$' "$LOG"
