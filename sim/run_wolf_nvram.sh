#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/sim/build/nvram"
IVERILOG="${IVERILOG:-iverilog}"
VVP="${VVP:-vvp}"
mkdir -p "$BUILD"

"$IVERILOG" -g2012 -s tb_wolf_nvram_bridge \
  -o "$BUILD/bridge.vvp" \
  "$ROOT/rtl/wolf/wolf_nvram_bridge.sv" \
  "$ROOT/sim/tb_wolf_nvram_bridge.sv"
"$VVP" "$BUILD/bridge.vvp" | tee "$BUILD/bridge.log"
grep -q '^PASS tb_wolf_nvram_bridge$' "$BUILD/bridge.log"

"$IVERILOG" -g2012 -DUSE_EXT_ROM -DUSE_EXT_GFX \
  -s tb_wolf_cmos_persistence \
  -o "$BUILD/cmos.vvp" \
  "$ROOT/rtl/pkg/wolf_pkg.sv" \
  "$ROOT/rtl/wolf/wolf_mem.sv" \
  "$ROOT/sim/tb_wolf_cmos_persistence.sv"
"$VVP" "$BUILD/cmos.vvp" | tee "$BUILD/cmos.log"
grep -q '^PASS tb_wolf_cmos_persistence$' "$BUILD/cmos.log"

# The production image enables the clocked BRAM backend. Run the same
# changed-only dirty-pulse contract there as well; a functional-model pass is
# not sufficient for the MiSTer "Saving" loop regression.
"$IVERILOG" -g2012 -DUSE_EXT_ROM -DUSE_EXT_GFX -DUSE_HW_RAM \
  -s tb_wolf_cmos_persistence \
  -o "$BUILD/cmos_hw.vvp" \
  "$ROOT/rtl/pkg/wolf_pkg.sv" \
  "$ROOT/rtl/wolf/wolf_mem.sv" \
  "$ROOT/sim/tb_wolf_cmos_persistence.sv"
"$VVP" "$BUILD/cmos_hw.vvp" | tee "$BUILD/cmos_hw.log"
grep -q '^PASS tb_wolf_cmos_persistence$' "$BUILD/cmos_hw.log"

python "$ROOT/sim/wolf_nvram_seeds.py" |
  tee "$BUILD/seeds.log"
grep -q '^PASS Ultimate Mortal Kombat 3.nvm: volume=0xFF' "$BUILD/seeds.log"

echo "PASS: Wolf NVRAM bridge and CMOS persistence"
