#!/usr/bin/env bash
set -euo pipefail

export PATH="/c/iverilog/bin:/usr/local/bin:/usr/bin:/bin"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/sim/build/game_profiles"
IVERILOG="${IVERILOG:-iverilog}"
VVP="${VVP:-vvp}"
mkdir -p "$BUILD"

"$IVERILOG" -g2012 -s tb_wolf_game_inputs \
  -o "$BUILD/inputs.vvp" \
  "$ROOT/rtl/wolf/wolf_game_inputs.sv" \
  "$ROOT/sim/tb_wolf_game_inputs.sv"
"$VVP" "$BUILD/inputs.vvp" | tee "$BUILD/inputs.log"
grep -q '^PASS: tb_wolf_game_inputs$' "$BUILD/inputs.log"

"$IVERILOG" -g2012 -s tb_wolf_gfx_interleave_mk3 \
  -o "$BUILD/mk3_gfx.vvp" \
  "$ROOT/rtl/wolf/wolf_gfx_interleave.sv" \
  "$ROOT/sim/tb_wolf_gfx_interleave_mk3.sv"
"$VVP" "$BUILD/mk3_gfx.vvp" | tee "$BUILD/mk3_gfx.log"
grep -q '^PASS: tb_wolf_gfx_interleave_mk3$' "$BUILD/mk3_gfx.log"

"$IVERILOG" -g2012 -DUSE_EXT_ROM -DUSE_EXT_GFX -s tb_wolf_wwf_io_shuffle \
  -o "$BUILD/wwf_io.vvp" \
  "$ROOT/rtl/pkg/wolf_pkg.sv" \
  "$ROOT/rtl/wolf/wolf_mem.sv" \
  "$ROOT/sim/tb_wolf_wwf_io_shuffle.sv"
"$VVP" "$BUILD/wwf_io.vvp" | tee "$BUILD/wwf_io.log"
grep -q '^PASS: tb_wolf_wwf_io_shuffle$' "$BUILD/wwf_io.log"

echo "PASS: all Wolf game-profile gates"
