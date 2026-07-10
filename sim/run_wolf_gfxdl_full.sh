#!/usr/bin/env bash
# run_wolf_gfxdl_full.sh — FULL-SCALE (20 MB) gfx boot-copy integration gate.
# Streams the entire real MRA-order gfx byte stream through interleave -> FIFO ->
# write-combine/RMW -> DDR3 model (cab-measured bridge config) and byte-diffs all
# 20 MB against an independent golden transform. See tb_wolf_gfxdl_full.sv header.
# Long run (tens of minutes): launch in background, watch the per-chip progress lines.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="/c/iverilog/bin:$PATH"

TB=tb_wolf_gfxdl_full
mkdir -p "$ROOT/sim/build"
[ -f "$ROOT/sim/build/umk3_gfx_linear.hex" ] || { echo "missing umk3_gfx_linear.hex (run make_wolf_gfx_linear_hex.py)"; exit 2; }

OUT="$ROOT/sim/build/$TB.vvp"
echo "compiling: $TB"
iverilog -g2012 -s "$TB" -o "$OUT" \
  "$ROOT/rtl/wolf/wolf_gfx_interleave.sv" \
  "$ROOT/rtl/wolf/wolf_gfxdl_fifo.sv" \
  "$ROOT/rtl/sdram/stv_vram_ddr_agent.sv" \
  "$ROOT/rtl/sdram/wolf_gfx_ddr_top.sv" \
  "$ROOT/rtl/sdram/wolf_ddr3_arb.sv" \
  "$ROOT/sim/ddr3_avalon_model.sv" \
  "$ROOT/sim/$TB.sv"

echo "running:   $TB (full 20MB stream — long)"
cd "$ROOT/sim"
LOG="$ROOT/sim/build/$TB.log"
vvp "$OUT" | tee "$LOG"
grep -q "^PASS:" "$LOG"
