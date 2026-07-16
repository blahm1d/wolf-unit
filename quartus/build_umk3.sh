#!/usr/bin/env bash
# Canonical release build: graphics ROM and VRAM scanout both live in DDR3.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# A release entry point must not inherit diagnostics or unrelated feature defines.
unset SV2V_EXTRA
RELEASE_MARKER="$ROOT/build_syn/umk3_release.start"
GATE_HASH="$ROOT/build_syn/umk3_gate_inputs.sha256"
mkdir -p "$ROOT/build_syn"
rm -f "$RELEASE_MARKER" "$ROOT/sim/build/gfxdl_e2e/gate.pass" \
      "$ROOT/sim/build/tb_wolf_gfxdl_full.log" \
      "$ROOT/sim/build/tb_wolf_dcs_stub.log" \
      "$ROOT/sim/build/tb_yunit_sdram_adapter_startup.log" \
      "$ROOT/sim/build/tb_vram_ddr.log" \
      "$ROOT/sim/build/tb_wolf_video_ddr_pageflip.log" \
      "$ROOT/sim/build/tb_wolf_vram_hirow.log" \
      "$ROOT/sim/build/ddr3_contention/contention.log" \
      "$ROOT/sim/build/ddr3_contention/control.log" \
      "$ROOT/sim/build/tb_wolf_boot_extrom_rate.vsim.log" "$GATE_HASH"
: > "$RELEASE_MARKER"
bash "$ROOT/quartus/hash_build_inputs.sh" write-source "$GATE_HASH"

if [ "$#" -ne 0 ]; then
  printf 'FAIL: build_umk3.sh takes no arguments\n' >&2
  exit 2
fi

bash "$ROOT/quartus/check_umk3_build.sh" --manifest-only
bash "$ROOT/sim/run_wolf_dcs_stub.sh"
bash "$ROOT/quartus/hash_build_inputs.sh" check-source "$GATE_HASH"
bash "$ROOT/sim/run_yunit_sdram_adapter_startup.sh"
bash "$ROOT/quartus/hash_build_inputs.sh" check-source "$GATE_HASH"
bash "$ROOT/sim/run_questa_wolf_boot_extrom_rate.sh"
bash "$ROOT/quartus/hash_build_inputs.sh" check-source "$GATE_HASH"
bash "$ROOT/sim/run_ddr3.sh" 2>&1 | tee "$ROOT/sim/build/tb_vram_ddr.log"
bash "$ROOT/quartus/hash_build_inputs.sh" check-source "$GATE_HASH"
bash "$ROOT/sim/run_wolf_video_ddr_pageflip.sh"
bash "$ROOT/quartus/hash_build_inputs.sh" check-source "$GATE_HASH"
bash "$ROOT/sim/run_wolf_vram_hirow.sh"
bash "$ROOT/quartus/hash_build_inputs.sh" check-source "$GATE_HASH"
bash "$ROOT/sim/run_wolf_gfxdl_e2e.sh"
bash "$ROOT/quartus/hash_build_inputs.sh" check-source "$GATE_HASH"
bash "$ROOT/sim/run_wolf_gfxdl_full.sh"
bash "$ROOT/quartus/hash_build_inputs.sh" check-source "$GATE_HASH"
FRAMES=2 bash "$ROOT/sim/run_wolf_ddr3_contention.sh"
bash "$ROOT/quartus/hash_build_inputs.sh" check-source "$GATE_HASH"
bash "$ROOT/quartus/build_hw.sh" USE_DDR3_GFX=1,USE_DDR3_VRAM=1 Arcade-UMK3
bash "$ROOT/quartus/check_umk3_build.sh"
