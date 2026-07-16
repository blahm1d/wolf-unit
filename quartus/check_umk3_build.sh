#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MRA="$ROOT/releases/Ultimate Mortal Kombat 3.mra"
CORE="$ROOT/build_syn/smashtv_core.v"
RBF="$ROOT/releases/Arcade-UMK3.rbf"
RAW_RBF="$ROOT/output_files/Arcade-SmashTV.rbf"
MAP_LOG="$ROOT/build_syn/hw_map.log"
FIT_LOG="$ROOT/build_syn/hw_fit.log"
STA_LOG="$ROOT/build_syn/hw_sta.log"
ASM_LOG="$ROOT/build_syn/hw_asm.log"
RUN_MARKER="$ROOT/build_syn/hw_build.start"
RELEASE_MARKER="$ROOT/build_syn/umk3_release.start"
INPUT_HASH="$ROOT/build_syn/hw_inputs.sha256"
GATE_HASH="$ROOT/build_syn/umk3_gate_inputs.sha256"
E2E_PASS="$ROOT/sim/build/gfxdl_e2e/gate.pass"
FULL_LOG="$ROOT/sim/build/tb_wolf_gfxdl_full.log"
DCS_LOG="$ROOT/sim/build/tb_wolf_dcs_stub.log"
RATE_LOG="$ROOT/sim/build/tb_wolf_boot_extrom_rate.vsim.log"
ADAPTER_LOG="$ROOT/sim/build/tb_yunit_sdram_adapter_startup.log"
VRAM_LOG="$ROOT/sim/build/tb_vram_ddr.log"
VIDEO_DDR_LOG="$ROOT/sim/build/tb_wolf_video_ddr_pageflip.log"
HIROW_LOG="$ROOT/sim/build/tb_wolf_vram_hirow.log"
CONTENTION_LOG="$ROOT/sim/build/ddr3_contention/contention.log"
CONTROL_LOG="$ROOT/sim/build/ddr3_contention/control.log"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

MODE="${1:-full}"
[ "$#" -le 1 ] || fail "usage: check_umk3_build.sh [--manifest-only]"
[ "$MODE" = "full" ] || [ "$MODE" = "--manifest-only" ] || \
  fail "usage: check_umk3_build.sh [--manifest-only]"

[ -f "$MRA" ] || fail "release MRA is missing"
command -v python >/dev/null 2>&1 || fail "python is required for strict MRA validation"
python - "$MRA" <<'PY' || exit 1
import sys
import xml.etree.ElementTree as ET

path = sys.argv[1]
try:
    root = ET.parse(path).getroot()
except Exception as exc:
    print(f"FAIL: strict MRA XML parse failed: {exc}", file=sys.stderr)
    raise SystemExit(1)

indexes = sorted(int(node.attrib["index"]) for node in root.findall("rom"))
if indexes != [0, 1]:
    print(f"FAIL: expected MRA ROM indexes [0, 1], found {indexes}", file=sys.stderr)
    raise SystemExit(1)
if root.findtext("rbf") != "Arcade-UMK3":
    print("FAIL: MRA rbf name must be Arcade-UMK3", file=sys.stderr)
    raise SystemExit(1)

expected = {
    0: [
        ("l1.2_mortal_kombat_3_u54_ultimate.u54", "712b4db6"),
        ("l1.2_mortal_kombat_3_u63_ultimate.u63", "6d301faf"),
    ],
    1: [
        ("l1_mortal_kombat_3_u133_game_rom.u133", "79b94667"),
        ("l1_mortal_kombat_3_u132_game_rom.u132", "13e95228"),
        ("l1_mortal_kombat_3_u131_game_rom.u131", "41001e30"),
        ("l1_mortal_kombat_3_u130_game_rom.u130", "49379dd7"),
        ("l1_mortal_kombat_3_u129_game_rom.u129", "a8b41803"),
        ("l1_mortal_kombat_3_u128_game_rom.u128", "b410d72f"),
        ("l1_mortal_kombat_3_u127_game_rom.u127", "bd985be7"),
        ("l1_mortal_kombat_3_u126_game_rom.u126", "e7c32cf4"),
        ("l1_mortal_kombat_3_u125_game_rom.u125", "9a52227e"),
        ("l1_mortal_kombat_3_u124_game_rom.u124", "5c750ebc"),
        ("l1_mortal_kombat_3_u123_game_rom.u123", "f0ab88a8"),
        ("l1_mortal_kombat_3_u122_game_rom.u122", "9b87cdac"),
        ("umk-u121.bin", "cc4b95db"),
        ("umk-u120.bin", "1c8144cd"),
        ("umk-u119.bin", "5f10c543"),
        ("umk-u118.bin", "de0c4488"),
        ("umk-u113.bin", "99d74a1e"),
        ("umk-u112.bin", "b5a46488"),
        ("umk-u111.bin", "a87523c8"),
        ("umk-u110.bin", "0038f205"),
    ],
}
for rom in root.findall("rom"):
    index = int(rom.attrib["index"])
    actual = [(part.attrib.get("name"), part.attrib.get("crc", "").lower())
              for part in rom.findall("part")]
    if actual != expected[index]:
        print(f"FAIL: ROM index {index} part order/CRC differs from the verified UMK3 manifest",
              file=sys.stderr)
        raise SystemExit(1)
PY

if [ "$MODE" = "--manifest-only" ]; then
  printf 'PASS: UMK3 MRA manifest verified\n'
  exit 0
fi

[ -f "$CORE" ] || fail "generated core is missing"
grep -Eq '^[[:space:]]*wolf_gfx_ddr_top[[:space:]]+u_gfxddr[[:space:]]*\(' "$CORE" || \
  fail "generated core has no active wolf_gfx_ddr_top u_gfxddr instance"
grep -Eq '^[[:space:]]*stv_vram_ddr_top[[:space:]]*#\(' "$CORE" || \
  fail "generated core has no active parameterized stv_vram_ddr_top instance"
grep -Eq '^[[:space:]]*module[[:space:]]+wolf_gfxdl_guard' "$CORE" || \
  fail "generated core does not contain the download-drain guard"
if grep -Eq "^[[:space:]]*assign[[:space:]]+gfx_dl_ack[[:space:]]*=[[:space:]]*1[[:space:]]*'[bB][[:space:]]*0[[:space:]]*;" "$CORE"; then
  fail "generated core contains tied-low gfx_dl_ack fallback"
fi

[ -s "$RBF" ] || fail "expected releases/Arcade-UMK3.rbf is missing or empty"
[ -s "$RAW_RBF" ] || fail "Quartus assembler RBF is missing or empty"
cmp -s "$RBF" "$RAW_RBF" || fail "release RBF does not match Quartus assembler output"

[ -f "$RELEASE_MARKER" ] || fail "canonical UMK3 release marker is missing"
[ -f "$E2E_PASS" ] || fail "focused gfx download gate did not pass in this release run"
[ -s "$DCS_LOG" ] || fail "DCS mailbox gate log is missing or empty"
grep -Fq 'PASS wolf_dcs_stub:' "$DCS_LOG" || fail "DCS mailbox gate did not pass cleanly"
[ -s "$RATE_LOG" ] || fail "external-ROM CPU-rate gate log is missing or empty"
grep -Fq 'PASS: tb_wolf_boot_extrom_rate' "$RATE_LOG" || \
  fail "external-ROM CPU-rate/MAME-PC gate did not pass cleanly"
[ -s "$ADAPTER_LOG" ] || fail "SDRAM startup-adapter gate log is missing or empty"
grep -Fq 'PASS: tb_yunit_sdram_adapter_startup' "$ADAPTER_LOG" || \
  fail "SDRAM startup-adapter gate did not pass cleanly"
[ -s "$VRAM_LOG" ] || fail "DDR3 VRAM loopback/cross-diff gate log is missing or empty"
grep -Fq 'RESULT: PASS -- P0 DDR3 loopback verified' "$VRAM_LOG" || \
  fail "DDR3 VRAM P0 loopback gate did not pass cleanly"
grep -Fq 'RESULT: PASS -- DDR3 VRAM subsystem bit-exact' "$VRAM_LOG" || \
  fail "DDR3 VRAM P1 cross-diff gate did not pass cleanly"
[ -s "$VIDEO_DDR_LOG" ] || fail "Wolf DDR page-flip gate log is missing or empty"
grep -Fq 'RESULT: PASS -- page-256 scanout seam matched' "$VIDEO_DDR_LOG" || \
  fail "page-256 line-prefetch seam gate did not pass cleanly"
grep -Fq 'RESULT: PASS -- mid-blank page commit preserved prefetch margin' "$VIDEO_DDR_LOG" || \
  fail "bounded vblank page commit gate did not pass cleanly"
grep -Fq 'RESULT: PASS -- TMS DPYADR load and software override matched' "$VIDEO_DDR_LOG" || \
  fail "TMS DPYADR publication gate did not pass cleanly"
grep -Fq 'RESULT: PASS -- scanout phase-locked to TMS DPYADR boundary' "$VIDEO_DDR_LOG" || \
  fail "TMS raster phase-lock gate did not pass cleanly"
grep -Fq 'RESULT: PASS -- full DDR page-flip chain matched' "$VIDEO_DDR_LOG" || \
  fail "full Wolf DDR page-flip chain did not pass cleanly"
[ -s "$HIROW_LOG" ] || fail "DDR3 VRAM high-row gate log is missing or empty"
grep -Fq 'PASS: tb_wolf_vram_hirow' "$HIROW_LOG" || \
  fail "DDR3 VRAM high-row gate did not pass cleanly"
[ -s "$FULL_LOG" ] || fail "full 20 MB gfx download log is missing or empty"
LC_ALL=C grep -aEq '^(# )?PASS: tb_wolf_gfxdl_full .*model_err=0\)' "$FULL_LOG" || \
  fail "full 20 MB paced gfx download gate did not pass cleanly"
[ -s "$CONTENTION_LOG" ] || fail "DDR3 contention gate log is missing or empty"
grep -Fq 'RESULT: PASS' "$CONTENTION_LOG" || \
  fail "DDR3 contention gate did not pass cleanly"
[ -s "$CONTROL_LOG" ] || fail "DDR3 control gate log is missing or empty"
grep -Fq 'RESULT: PASS' "$CONTROL_LOG" || \
  fail "DDR3 control gate did not pass cleanly"
[ "$E2E_PASS" -nt "$RELEASE_MARKER" ] || fail "focused gfx gate predates this release run"
[ "$DCS_LOG" -nt "$RELEASE_MARKER" ] || fail "DCS mailbox gate predates this release run"
[ "$RATE_LOG" -nt "$RELEASE_MARKER" ] || fail "CPU-rate gate predates this release run"
[ "$ADAPTER_LOG" -nt "$RELEASE_MARKER" ] || fail "SDRAM startup gate predates this release run"
[ "$VRAM_LOG" -nt "$RELEASE_MARKER" ] || fail "DDR3 VRAM gate predates this release run"
[ "$VIDEO_DDR_LOG" -nt "$RELEASE_MARKER" ] || fail "Wolf DDR page-flip gate predates this release run"
[ "$HIROW_LOG" -nt "$RELEASE_MARKER" ] || fail "DDR3 VRAM high-row gate predates this release run"
[ "$FULL_LOG" -nt "$RELEASE_MARKER" ] || fail "full gfx gate predates this release run"
[ "$CONTENTION_LOG" -nt "$RELEASE_MARKER" ] || fail "DDR3 contention gate predates this release run"
[ "$CONTROL_LOG" -nt "$RELEASE_MARKER" ] || fail "DDR3 control gate predates this release run"
bash "$ROOT/quartus/hash_build_inputs.sh" check-source "$GATE_HASH" || \
  fail "a release-gate input changed after the focused/full simulations"

[ -f "$RUN_MARKER" ] || fail "hardware build start marker is missing"
[ "$RUN_MARKER" -nt "$E2E_PASS" ] || fail "hardware build did not follow the focused gfx gate"
[ "$RUN_MARKER" -nt "$DCS_LOG" ] || fail "hardware build did not follow the DCS mailbox gate"
[ "$RUN_MARKER" -nt "$RATE_LOG" ] || fail "hardware build did not follow the CPU-rate gate"
[ "$RUN_MARKER" -nt "$ADAPTER_LOG" ] || fail "hardware build did not follow the SDRAM startup gate"
[ "$RUN_MARKER" -nt "$VRAM_LOG" ] || fail "hardware build did not follow the DDR3 VRAM gate"
[ "$RUN_MARKER" -nt "$VIDEO_DDR_LOG" ] || fail "hardware build did not follow the Wolf DDR page-flip gate"
[ "$RUN_MARKER" -nt "$HIROW_LOG" ] || fail "hardware build did not follow the DDR3 VRAM high-row gate"
[ "$RUN_MARKER" -nt "$FULL_LOG" ] || fail "hardware build did not follow the full gfx gate"
[ "$RUN_MARKER" -nt "$CONTENTION_LOG" ] || fail "hardware build did not follow the DDR3 contention gate"
[ "$RUN_MARKER" -nt "$CONTROL_LOG" ] || fail "hardware build did not follow the DDR3 control gate"
[ "$CORE" -nt "$RUN_MARKER" ] || fail "generated RTL predates this hardware build"
[ "$MAP_LOG" -nt "$CORE" ] || fail "map log predates generated RTL"
[ "$INPUT_HASH" -nt "$MAP_LOG" ] || fail "input hash was not captured after map"
[ "$FIT_LOG" -nt "$INPUT_HASH" ] || fail "fit did not follow the mapped input snapshot"
[ "$STA_LOG" -nt "$FIT_LOG" ] || fail "timing analysis did not follow fit"
[ "$ASM_LOG" -nt "$STA_LOG" ] || fail "assembler did not follow timing analysis"
[ "$RAW_RBF" -nt "$STA_LOG" ] || fail "raw RBF predates timing analysis"
[ "$RBF" -nt "$ASM_LOG" ] || fail "release RBF predates assembler completion"
if [ "$RAW_RBF" -nt "$RBF" ]; then
  fail "release RBF predates raw assembler output"
fi

bash "$ROOT/quartus/hash_build_inputs.sh" check "$INPUT_HASH" || \
  fail "a Quartus source, constraint, project, flow, MRA, or gate input changed after map"

for log in "$MAP_LOG" "$FIT_LOG" "$STA_LOG" "$ASM_LOG"; do
  [ -s "$log" ] || fail "required build log ${log#$ROOT/} is missing or empty"
  [ "$log" -nt "$CORE" ] || fail "build log ${log#$ROOT/} predates generated RTL"
done

grep -Fq -- '--verilog_macro=USE_DDR3_GFX=1' "$MAP_LOG" || \
  fail "Quartus map log does not record USE_DDR3_GFX=1"
grep -Fq -- '--verilog_macro=USE_DDR3_VRAM=1' "$MAP_LOG" || \
  fail "Quartus map log does not record USE_DDR3_VRAM=1"
grep -Fq 'Analysis & Synthesis was successful. 0 errors' "$MAP_LOG" || fail "Quartus map did not pass"
grep -Fq 'Fitter was successful. 0 errors' "$FIT_LOG" || fail "Quartus fit did not pass"
grep -Fq 'Timing Analyzer was successful. 0 errors' "$STA_LOG" || fail "TimeQuest did not pass"
grep -Fq 'Assembler was successful. 0 errors' "$ASM_LOG" || fail "Quartus assembler did not pass"

python - "$STA_LOG" <<'PY' || exit 1
import collections
import re
import sys

text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
values = [(kind.lower(), float(value)) for kind, value in re.findall(
    r"Worst-case (setup|hold|recovery|removal|minimum pulse width) slack is\s+(-?\d+(?:\.\d+)?)",
    text,
    flags=re.IGNORECASE,
)]
counts = collections.Counter(kind for kind, _ in values)
expected = {kind: 4 for kind in ("setup", "hold", "recovery", "removal", "minimum pulse width")}
if len(values) != 20 or counts != expected:
    print(f"FAIL: incomplete multicorner timing matrix: count={len(values)}, categories={dict(counts)}",
          file=sys.stderr)
    raise SystemExit(1)
bad = [(kind, value) for kind, value in values if value < 0.0]
if bad:
    print("FAIL: negative timing slack: " + ", ".join(f"{kind}={value}" for kind, value in bad),
          file=sys.stderr)
    raise SystemExit(1)
PY

printf 'PASS: UMK3 release build artifacts verified\n'
