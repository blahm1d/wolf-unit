# Shared private repo — W-unit scoping snapshot

A **private** source snapshot of this core was pushed to GitHub so it can be shared with
a collaborator scoping the **Midway Wolf-unit (W-unit)** port.

- **URL:** https://github.com/derpyder/Arcade-SmashTV_MiSTer  (visibility: **private**)
- **Owner:** derpyder · **Created:** 2026-07-05 · **Snapshot commit:** `c231afc`
- **Grant access:** repo → Settings → Collaborators → add the collaborator.

## What it is (and isn't)
- A **flattened source snapshot** — the vendored deps (`rtl/tms34010` MIT, `rtl/sound/jt51`
  + `williams_cvsd` GPL) are copied in so it's a self-contained clone. The *canonical*
  tree here keeps them as separate upstream checkouts (see `VENDOR.md`).
- **NO ROM data, no build artifacts.** Excluded: every `*.hex/*.bin/*.mif/*.zip/*.rbf/*.sof`,
  `sim/build/`, Quartus `db/` `output_files/` `build_syn/`, and the `vhdl_joust2` reference
  tree (binaries + Joust 2 PROM tooling, not used in the build).
- It is a **point-in-time snapshot**, not a live mirror of this working tree. It carries
  its own fresh git history (no shared commits with this repo).
- Root `SCOPING-NOTE.md` orients the reader (entry files + the W-unit budget analysis:
  M10K vs ALM vs SDRAM, DCS sound is easier on M10K, UMK3 gfx is the real 32 MB risk).

## To refresh the snapshot (re-export + force-push)
Run from this directory (`D:\deck\fpga\smash tv\Arcade-SmashTV_MiSTer`):

```bash
EXP=/path/to/tmp/smashtv-share
rm -rf "$EXP"; mkdir -p "$EXP"
tar --exclude-vcs \
  --exclude='./build_syn' --exclude='./db' --exclude='./output_files' \
  --exclude='./incremental_db' --exclude='./greybox_tmp' --exclude='./_scratch' \
  --exclude='./quartus/db' --exclude='./quartus/incremental_db' --exclude='./quartus/memtest' \
  --exclude='./sim/build' --exclude='./sim/work*' --exclude='./rtl/sound/vhdl_joust2' \
  --exclude='*.hex' --exclude='*.bin' --exclude='*.mif' --exclude='*.zip' --exclude='*.rbf' \
  --exclude='*.sof' --exclude='*.qws' --exclude='*.wlf' --exclude='*.qmsg' --exclude='*.exe' \
  --exclude='*.log' --exclude='*.jdi' --exclude='*.pin' --exclude='*.smsg' --exclude='*.rpt' \
  --exclude='*.summary' --exclude='*.pof' -cf - . | ( cd "$EXP" && tar xf - )
# strip Questa work junk, then ALWAYS re-scan before pushing:
find "$EXP" -type d -name 'work*' -exec rm -rf {} + ; find "$EXP" -name '*.qpg' -delete
find "$EXP" -type f \( -iname '*.hex' -o -iname '*.bin' -o -iname '*.mif' -o -iname '*.zip' \
  -o -iname '*.rbf' -o -iname '*.sof' \) | wc -l   # <-- MUST print 0 before pushing
cd "$EXP" && git init -q && git add -A && git commit -qm "refresh snapshot"
git push --force https://github.com/derpyder/Arcade-SmashTV_MiSTer main
```

**Always confirm the ROM-data scan prints `0` before pushing.**
