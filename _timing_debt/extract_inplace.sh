#!/bin/bash
# Run path extraction IN the main project dir (all SDCs resolve). Only run when no build is active.
set -e
QBIN=/c/intelFPGA_lite/17.0/quartus/bin64
if ps -ef | grep -v grep | grep -qE "quartus_(map|fit|sta|asm)"; then echo "BUILD ACTIVE - refusing"; exit 1; fi
"$QBIN/quartus_sta" -t _timing_debt/extract_paths.tcl 2>&1 | tail -3
mv timing_debt_paths.txt timing_debt_fmax.txt _timing_debt/ 2>/dev/null || true
mv timing_debt_histogram.txt _timing_debt/ 2>/dev/null || true
ls -la _timing_debt/timing_debt_*
