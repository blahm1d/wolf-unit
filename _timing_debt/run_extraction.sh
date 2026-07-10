#!/bin/bash
# Clone the fitted project + run the timing-debt path extraction WITHOUT touching the
# live project dir (release builds keep the main dir). Run from the repo root AFTER a
# fit+sta completes (db/ must be settled — never mid-build).
set -e
SRC="$(pwd)"
CLONE="$SRC/../_timing_clone"
QBIN=/c/intelFPGA_lite/17.0/quartus/bin64

rm -rf "$CLONE"
mkdir -p "$CLONE"
# db + settings are what STA needs; output_files for reference
cp -r "$SRC/db" "$CLONE/db"
[ -d "$SRC/incremental_db" ] && cp -r "$SRC/incremental_db" "$CLONE/incremental_db"
cp "$SRC"/Arcade-SmashTV.q?f "$CLONE/"
cp "$SRC/files.qip" "$CLONE/" 2>/dev/null || true
# the SDC set referenced by the qsf (paths are relative)
mkdir -p "$CLONE/rtl" "$CLONE/sys"
cp "$SRC"/rtl/*.sdc "$CLONE/rtl/" 2>/dev/null || true
cp "$SRC"/sys/*.sdc "$CLONE/sys/" 2>/dev/null || true
cp "$SRC/_timing_debt/extract_paths.tcl" "$CLONE/"

cd "$CLONE"
"$QBIN/quartus_sta" -t extract_paths.tcl 2>&1 | tail -5
echo "=== outputs ==="
ls -la timing_debt_*.txt
