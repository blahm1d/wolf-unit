# Vendored dependencies

These sub-cores are **not committed into this repo** — each keeps its own upstream
git repo (gitignored here) so it can be pulled independently. This avoids embedded
git-repo gitlinks in the wrapper. To reconstruct a fresh checkout, clone each at the
pinned commit below.

| Path | Upstream | Pinned commit | License | Notes |
|------|----------|---------------|---------|-------|
| `rtl/tms34010` | `github.com/birdybro/TMS34010_sv` | `39c7aaf` + local patches on branch **`yunit-local-patches`** (`815423b`) | MIT | The CPU. Local patches P0001–P0003 are committed on that branch and documented in `rtl/tms34010/PATCHES.md`. `main` stays pristine at `39c7aaf` for clean upstream pulls. |
| `rtl/sound/jt51` | `github.com/jotego/jt51` | `4a47f66` | GPL | YM2151. |
| `rtl/sound/vhdl_joust2` | darfpga `vhdl_joust2` (`vhdl_williams_bg_and_speech_board`) | `089965f` | GPL | Source of the Williams CVSD board. Only a curated subset is *used* — see below. |

**What the wrapper actually builds against for sound:** the plain (committed) copies
under `rtl/sound/williams_cvsd/` (`williams_cvsd_board.vhd`, `mc6809is.v`, `hc55564.vhd`,
`pia6821.vhd`, `gen_ram.vhd`) + `rtl/sound/jt51/`. `vhdl_joust2` is kept only as the
upstream reference it was extracted from.

**Licensing:** jt51 + darfpga + 6809 are GPL → the finished core is **GPL** (fine for
the free/open, anti-paywall release goal). birdybro TMS34010 is MIT. No MAME code is
copied into RTL (behaviour only). No ROM data is distributed.

## Re-fetch (example)
```
git clone https://github.com/birdybro/TMS34010_sv.git rtl/tms34010
git -C rtl/tms34010 checkout 39c7aaf   # then re-apply patches per rtl/tms34010/PATCHES.md
git clone https://github.com/jotego/jt51.git rtl/sound/jt51 && git -C rtl/sound/jt51 checkout 4a47f66
```
- rtl/sdram/sdram.sv — darfpga MT48LC16M16 controller, lifted from rtl/sound/vhdl_joust2/.../rtl_dar/sdram.sv (GPL, darfpga). Phase 6 W1 SDRAM backing for gfx+VRAM.
