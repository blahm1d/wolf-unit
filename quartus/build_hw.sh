#!/usr/bin/env bash
# build_hw.sh — full HW build (sv2v -> quartus map/fit/sta/asm -> releases/<name>.rbf).
#   ./build_hw.sh [VERILOG_MACROS] [OUTNAME]
# e.g.  ./build_hw.sh DIAG_SDRAM=1 Arcade-SmashTV_diag     (SDRAM loopback diagnostic)
#       ./build_hw.sh USE_DDR3_GFX=1,USE_DDR3_VRAM=1 Arcade-UMK3
#       ./build_hw.sh "" Arcade-SmashTV_stocksdram          (normal core)
set -eo pipefail   # pipefail: a failed quartus_* stage now stops the build (the tee|grep|tail
                   # pipe used to mask the map exit code -> a failed map wrongly ran fit/asm).
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
QBIN=/c/intelFPGA_lite/17.0/quartus/bin64
REV=Arcade-SmashTV
MACRO="${1:-}"
OUTNAME="${2:-Arcade-SmashTV}"
QOUT="${QOUT:-output_files/q256_scanfix}"
RUN_MARKER="$ROOT/build_syn/hw_build.start"
INPUT_HASH="$ROOT/build_syn/hw_inputs.sha256"
QSF_QOUT="$(sed -n -E 's/^set_global_assignment -name PROJECT_OUTPUT_DIRECTORY[[:space:]]+//p' "$ROOT/$REV.qsf" | tail -1)"

if [[ "$QOUT" != "$QSF_QOUT" ]]; then
  echo "FAIL: QOUT=$QOUT but Quartus project writes to $QSF_QOUT" >&2
  exit 2
fi

# Remove prior success evidence before this run. A failed stage must not leave an
# older raw/release RBF or log set that a later preflight could mistake for current.
rm -f "$ROOT/build_syn/hw_map.log" "$ROOT/build_syn/hw_fit.log" \
      "$ROOT/build_syn/hw_sta.log" "$ROOT/build_syn/hw_asm.log" \
      "$INPUT_HASH" "$ROOT/$QOUT/$REV.rbf" "$ROOT/releases/$OUTNAME.rbf"
mkdir -p "$ROOT/build_syn"
: > "$RUN_MARKER"

export SV2V="${SV2V:-/c/tools/sv2v/sv2v-Windows/sv2v.exe}"
MACROS=()
SV2V_DEFS=()
if [ -n "$MACRO" ]; then
  IFS=',' read -r -a MACROS <<< "$MACRO"
  for feature in "${MACROS[@]}"; do
    [[ "$feature" =~ ^[A-Za-z_][A-Za-z0-9_]*(=.*)?$ ]] || {
      printf 'FAIL: invalid Verilog macro %q\n' "$feature" >&2
      exit 2
    }
    SV2V_DEFS+=("-D$feature")
  done

  # Most Wolf-unit RTL is converted before Quartus sees it, so every feature
  # define must reach sv2v as well as quartus_map.
  export SV2V_EXTRA="${SV2V_EXTRA:+$SV2V_EXTRA }${SV2V_DEFS[*]}"
fi
echo "=== sv2v ==="
bash "$ROOT/quartus/build_sv2v.sh"

cd "$ROOT"
MACROARG=()
for feature in "${MACROS[@]}"; do
  MACROARG+=(--verilog_macro="$feature")
done
echo "=== quartus_map ${MACRO:+(macros ${MACROS[*]})} ==="
"$QBIN/quartus_map" $REV -c $REV "${MACROARG[@]}" 2>&1 | tee build_syn/hw_map.log | grep -iE "error|successful" | tail -3
bash "$ROOT/quartus/hash_build_inputs.sh" write "$INPUT_HASH"
echo "=== quartus_fit ==="
"$QBIN/quartus_fit" $REV -c $REV 2>&1 | tee build_syn/hw_fit.log | grep -iE "error|successful" | tail -3
echo "=== quartus_sta ==="
"$QBIN/quartus_sta" $REV -c $REV 2>&1 | tee build_syn/hw_sta.log | grep -iE "slack|error|successful" | tail -6
echo "=== quartus_asm ==="
"$QBIN/quartus_asm" $REV -c $REV 2>&1 | tee build_syn/hw_asm.log | grep -iE "error|successful" | tail -2

mkdir -p releases
cp -v "$QOUT/$REV.rbf" "releases/$OUTNAME.rbf"
echo "=== done: releases/$OUTNAME.rbf ==="
