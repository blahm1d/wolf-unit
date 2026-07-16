#!/usr/bin/env bash
# build_hw.sh — full HW build (sv2v -> quartus map/fit/sta/asm -> releases/<name>.rbf).
#   ./build_hw.sh [VERILOG_MACRO] [OUTNAME]
# e.g.  ./build_hw.sh DIAG_SDRAM=1 Arcade-SmashTV_diag     (SDRAM loopback diagnostic)
#       ./build_hw.sh "" Arcade-SmashTV_stocksdram          (normal core)
set -eo pipefail   # pipefail: a failed quartus_* stage now stops the build (the tee|grep|tail
                   # pipe used to mask the map exit code -> a failed map wrongly ran fit/asm).
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
QBIN=/c/intelFPGA_lite/17.0/quartus/bin64
REV=Arcade-SmashTV
MACRO="${1:-}"
OUTNAME="${2:-Arcade-SmashTV}"
RUN_MARKER="$ROOT/build_syn/hw_build.start"
INPUT_HASH="$ROOT/build_syn/hw_inputs.sha256"

# Remove prior success evidence before this run. A failed stage must not leave an
# older raw/release RBF or log set that a later preflight could mistake for current.
rm -f "$ROOT/build_syn/hw_map.log" "$ROOT/build_syn/hw_fit.log" \
      "$ROOT/build_syn/hw_sta.log" "$ROOT/build_syn/hw_asm.log" \
      "$INPUT_HASH" "$ROOT/output_files/$REV.rbf" "$ROOT/releases/$OUTNAME.rbf"
mkdir -p "$ROOT/build_syn"
: > "$RUN_MARKER"

export SV2V="${SV2V:-/c/tools/sv2v/sv2v-Windows/sv2v.exe}"
if [ -n "$MACRO" ]; then
  # Most Wolf-unit RTL is converted before Quartus sees it, so feature defines
  # must reach sv2v as well as quartus_map. Without this, USE_DDR3_GFX is
  # stripped from the generated blob and MRA index 1 stalls at the FIFO HWM.
  export SV2V_EXTRA="${SV2V_EXTRA:+$SV2V_EXTRA }-D$MACRO"
fi
echo "=== sv2v ==="
bash "$ROOT/quartus/build_sv2v.sh"

cd "$ROOT"
MACROARG=()
[ -n "$MACRO" ] && MACROARG=(--verilog_macro="$MACRO")
echo "=== quartus_map ${MACRO:+(macro $MACRO)} ==="
"$QBIN/quartus_map" $REV -c $REV "${MACROARG[@]}" 2>&1 | tee build_syn/hw_map.log | grep -iE "error|successful" | tail -3
bash "$ROOT/quartus/hash_build_inputs.sh" write "$INPUT_HASH"
echo "=== quartus_fit ==="
"$QBIN/quartus_fit" $REV -c $REV 2>&1 | tee build_syn/hw_fit.log | grep -iE "error|successful" | tail -3
echo "=== quartus_sta ==="
"$QBIN/quartus_sta" $REV -c $REV 2>&1 | tee build_syn/hw_sta.log | grep -iE "slack|error|successful" | tail -6
echo "=== quartus_asm ==="
"$QBIN/quartus_asm" $REV -c $REV 2>&1 | tee build_syn/hw_asm.log | grep -iE "error|successful" | tail -2

mkdir -p releases
cp -v "output_files/$REV.rbf" "releases/$OUTNAME.rbf"
echo "=== done: releases/$OUTNAME.rbf ==="
