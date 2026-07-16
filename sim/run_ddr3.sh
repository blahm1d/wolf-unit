#!/usr/bin/env bash
# run_ddr3.sh — VRAM->DDR3 iverilog gates (no license needed). Both expect "RESULT: PASS".
#   P0 loopback : agent + FAITHFUL f2sdram oracle, 9 assertions + mutation coverage.
#   P1 xdiff    : DDR3 VRAM subsystem bit-exact vs the proven SDRAM-backed vram_sdram_top.
#   ./run_ddr3.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="${TMPDIR:-/tmp}"

run_and_filter() {
  local image="$1"
  local filter="$2"
  local output status

  if output="$(vvp "$image" 2>&1)"; then
    status=0
  else
    status=$?
  fi

  grep -iE "$filter" <<<"$output" || true
  if (( status != 0 )); then
    return "$status"
  fi
  if grep -qiE 'RESULT:[[:space:]]*FAIL' <<<"$output"; then
    return 1
  fi
  if ! grep -qiE 'RESULT:[[:space:]]*PASS' <<<"$output"; then
    echo "FAIL: simulator exited without a RESULT: PASS verdict" >&2
    return 1
  fi
}

echo "== P0 loopback =="
iverilog -g2012 -o "$T/tb_vram_ddr.vvp" \
  "$ROOT/rtl/sdram/stv_vram_ddr_agent.sv" \
  "$ROOT/sim/ddr3_avalon_model.sv" \
  "$ROOT/sim/tb_vram_ddr_loopback.sv"
run_and_filter "$T/tb_vram_ddr.vvp" "RESULT|\[tb\]|main model"

echo "== P1 cross-diff (DDR3 vs SDRAM golden) =="
iverilog -g2012 -o "$T/tb_vram_ddr_xdiff.vvp" \
  "$ROOT/rtl/yunit/vram_sdram.sv" "$ROOT/rtl/yunit/vram_sdram_top.sv" \
  "$ROOT/rtl/sdram/stv_vram_ddr_agent.sv" "$ROOT/rtl/sdram/stv_vram_ddr_top.sv" \
  "$ROOT/sim/sdram_model.sv" "$ROOT/sim/ddr3_avalon_model.sv" \
  "$ROOT/sim/tb_vram_ddr_xdiff.sv"
run_and_filter "$T/tb_vram_ddr_xdiff.vvp" "RESULT|MISMATCH|FAIL"
