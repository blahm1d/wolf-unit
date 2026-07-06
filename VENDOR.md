# Vendored dependencies

These sub-cores are now **committed into this repo as plain source** (vendored) so a
fresh clone builds without any extra fetch step. Each was previously an embedded upstream
git clone; those nested `.git` dirs were removed to avoid broken gitlinks. The upstream
origin + the exact commit each was flattened at are pinned below, so upstream updates can
still be diffed/re-fetched.

| Path | Upstream | Vendored at commit | License | Notes |
|------|----------|--------------------|---------|-------|
| `rtl/tms34010` | `github.com/birdybro/TMS34010_sv` | `d14bab8` (= upstream `main` + **12 local patches**) | MIT | The CPU. The local patch series (P0001–P0016, un-pushed) is preserved verbatim as `rtl/tms34010/local-patches/*.patch` and documented in `rtl/tms34010/PATCHES.md`. To rebase onto a newer upstream: clone birdybro `main`, then `git am rtl/tms34010/local-patches/*.patch`. |
| `rtl/sound/jt51` | `github.com/jotego/jt51` | `4a47f66` (upstream `master`, 0 local commits) | GPL | YM2151. Reconstructable from upstream. |
| `rtl/sound/vhdl_joust2` | darfpga `vhdl_joust2` (`vhdl_williams_bg_and_speech_board`) | `089965f` (upstream `main`, 0 local commits) | GPL | Source the Williams CVSD board was extracted from. Kept as reference; only a curated subset is *built* — see below. |

**What the wrapper actually builds against for sound:** the plain (committed) copies
under `rtl/sound/williams_cvsd/` (`williams_cvsd_board.vhd`, `mc6809is.v`, `hc55564.vhd`,
`pia6821.vhd`, `gen_ram.vhd`) + `rtl/sound/jt51/`. `vhdl_joust2` is kept only as the
upstream reference it was extracted from.

**Licensing:** jt51 + darfpga + 6809 are GPL → the finished core is **GPL** (fine for
the free/open, anti-paywall release goal). birdybro TMS34010 is MIT. No MAME code is
copied into RTL (behaviour only). No ROM data is distributed.

## Re-fetch / re-sync upstream (only if you want to pull newer upstream)
The vendored source is already in-tree; a normal clone needs nothing. To re-derive from
upstream (e.g. to pick up upstream fixes):
```
git clone https://github.com/birdybro/TMS34010_sv.git /tmp/tms34010
git -C /tmp/tms34010 am /path/to/rtl/tms34010/local-patches/*.patch   # replay the 12 local patches
git clone https://github.com/jotego/jt51.git      && git -C jt51      checkout 4a47f66
git clone https://github.com/darfpga/vhdl_joust2.git && git -C vhdl_joust2 checkout 089965f
```
- rtl/sdram/sdram.sv — darfpga MT48LC16M16 controller, lifted from rtl/sound/vhdl_joust2/.../rtl_dar/sdram.sv (GPL, darfpga). Phase 6 W1 SDRAM backing for gfx+VRAM.
