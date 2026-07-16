#!/usr/bin/env bash
# Release gate for Wolf DPYSTRT, line-prefetch, and DDR row-cache coherence.
set -eo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IVERILOG=${IVERILOG:-/c/iverilog/bin/iverilog}
VVP=${VVP:-/c/iverilog/bin/vvp}
OUTDIR="$ROOT/sim/build/video_ddr_pageflip"
LOG="$ROOT/sim/build/tb_wolf_video_ddr_pageflip.log"
mkdir -p "$OUTDIR"
: > "$LOG"

run_test() {
  local tb="$1"
  shift
  "$IVERILOG" -g2012 -s "$tb" -o "$OUTDIR/$tb.vvp" "$@" "$ROOT/sim/$tb.sv"
  "$VVP" "$OUTDIR/$tb.vvp" 2>&1 | tee -a "$LOG"
}

run_test tb_wolf_video_pageflip_seam \
  "$ROOT/rtl/pkg/wolf_pkg.sv" \
  "$ROOT/rtl/wolf/wolf_video.sv" \
  "$ROOT/rtl/yunit/yunit_scanline.sv" \
  "$ROOT/rtl/wolf/wolf_video_top.sv" \
  "$ROOT/sim/sdram_model.sv"

run_test tb_wolf_video_flip_guard \
  "$ROOT/rtl/pkg/wolf_pkg.sv" \
  "$ROOT/rtl/wolf/wolf_video.sv"

echo "== Mutation: allow a page commit anywhere in vblank -> expect phase failure =="
MUT_VIDEO="$OUTDIR/wolf_video_any_vblank.sv"
MUT_LOG="$OUTDIR/tb_wolf_video_flip_guard_mutant.log"
cp "$ROOT/rtl/wolf/wolf_video.sv" "$MUT_VIDEO"
sed -i 's/else if (s0_vb && (vc == V_ACT)) begin/else if (s0_vb) begin/' "$MUT_VIDEO"
grep -q 'else if (s0_vb) begin' "$MUT_VIDEO" || { echo "FAIL: page-commit mutation did not apply" >&2; exit 1; }
"$IVERILOG" -g2012 -s tb_wolf_video_flip_guard \
  -o "$OUTDIR/tb_wolf_video_flip_guard_mutant.vvp" \
  "$ROOT/rtl/pkg/wolf_pkg.sv" "$MUT_VIDEO" "$ROOT/sim/tb_wolf_video_flip_guard.sv"
set +e
"$VVP" "$OUTDIR/tb_wolf_video_flip_guard_mutant.vvp" > "$MUT_LOG" 2>&1
mut_status=$?
set -e
if [ "$mut_status" -eq 0 ] || ! grep -Fq 'FAIL: late-blank release changed the page before the next active frame' "$MUT_LOG"; then
  cat "$MUT_LOG"
  echo "FAIL: any-vblank page-commit mutation survived or failed for the wrong reason" >&2
  exit 1
fi
echo "PASS: any-vblank page-commit mutant killed at the active-frame checkpoint"

run_test tb_wolf_video_ddr_pageflip \
  "$ROOT/rtl/pkg/wolf_pkg.sv" \
  "$ROOT/rtl/yunit/vram_sdram.sv" \
  "$ROOT/rtl/yunit/vram_sdram_top.sv" \
  "$ROOT/rtl/sdram/stv_vram_ddr_agent.sv" \
  "$ROOT/rtl/sdram/stv_vram_ddr_top.sv" \
  "$ROOT/rtl/wolf/wolf_video.sv" \
  "$ROOT/rtl/yunit/yunit_scanline.sv" \
  "$ROOT/rtl/wolf/wolf_video_top.sv" \
  "$ROOT/sim/ddr3_avalon_model.sv"

grep -Fq 'RESULT: PASS -- page-256 scanout seam matched' "$LOG"
grep -Fq 'RESULT: PASS -- late page commit deferred to first blank line' "$LOG"
grep -Fq 'RESULT: PASS -- full DDR page-flip chain matched' "$LOG"
echo "PASS: Wolf DDR page-flip release gate"
