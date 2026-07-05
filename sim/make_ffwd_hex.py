#!/usr/bin/env python3
# Regenerate the fast-forward sim ROM: patch word @0xfff4ebf0 (the RAM-test/
# checksum routine entry, normally 0x0550 SETF) to 0x0135 (EXGPC B5) so the
# boot POST returns immediately with B0=0 (no errors) — skips the ~140M-cycle
# power-on memory test for integrated sims. HW keeps the real POST.
# Usage:  python3 sim/make_ffwd_hex.py    (run from repo root; needs build/*.hex)
import sys
src = "sim/build/smashtv_maindata.hex"
dst = "sim/build/smashtv_maindata_ffwd.hex"
idx = ((0xfff4ebf0 >> 4) - 0x0ff80000 - 0x60000)   # = 0x14ebf
lines = open(src).read().split("\n")
assert lines[idx].strip().lower() == "0550", f"unexpected word {lines[idx]!r} @0x14ebf"
lines[idx] = "0135\r" if lines[idx].endswith("\r") else "0135"
open(dst, "w", newline="").write("\n".join(lines))
print(f"wrote {dst} (fff4ebf0 -> EXGPC B5)")
