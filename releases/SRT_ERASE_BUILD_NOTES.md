# Arcade-NBAHangtime-SRT_ERASE build notes — 2026-07-19

## What this build is

BOTH_FIXES cabinet baseline + the TMS34010 shift-register-transfer (SRT) page-erase
implementation. One-variable A/B against the currently-flashed BOTH_FIXES RBF.

- HEAD: `aee16711da17c93fd03debb68977eb22888fdfce` (branch `codex/umk3-sprite-diagnosis`)
  - `7d0b4c23` — tms34010 P0027: core SRT semantics (mem_srt sideband)
  - `aee1671`  — wolf P0027 Phase 2: memsys D-lane row engine + DIAG_SRT overlay
- Root cause (verified 4-way: assembly + MAME 0.280 + TI UG + RTL): every display IRQ the
  game erases the hidden page via SRT (`MAIN.ASM:614-735`: PIXT latch of rows 510/511 +
  FILL L = 127 row transfers). The FPGA previously implemented none of it → hidden page
  never cleared → purple UI remnants, obscured startup screens, page-parity artifacts.

## Build provenance

- Recipe: `quartus/build_hw.sh` — sv2v → map → fit → sta → asm, revision Arcade-SmashTV,
  output `output_files/q256_scanfix`
- Macros: `NBA_HANGTIME=1,USE_DDR3_GFX=1,USE_DDR3_VRAM=1,DIAG_FLIP=1,DIAG_BACKDROP=1,DIAG_SRT=1`
- Input-manifest gate: current tree vs the recorded BOTH_FIXES 471-entry manifest
  (`releases/BOTH_FIXES_inputs_manifest.sha256`): 0 removed / 1 new / 11 changed — all 12
  in the two SRT commits; the 5 dirty baseline files (wolf_dma, wolf_gfx_ddr_top,
  wolf_ddr3_arb, sdram.sdc, tms34010_decode) hash-match BOTH_FIXES byte-identically.
- Seed: **1** (qsf default 4 failed multicorner setup at Slow -40C by -0.444 on
  pre-existing `wolf_dma` `bpp_c/o_r → src_state_addr_r` paths — baseline debt, zero SRT
  paths; bounded sweep 1,2,3,5; seed 1 closed first try). Fit/STA/ASM logs:
  `build_syn/hw_{fit,sta,asm}_seed1.log`, summary `build_syn/sta_summary_seed1.txt`.

## STA acceptance (multicorner worst, all four corners)

| Category | Worst slack (ns) |
|---|---|
| Setup | **+0.021** (Slow -40C, core clock — thin; operational 100C corner is +0.330) |
| Hold | +0.110 |
| Recovery | +4.253 |
| Removal | +0.511 |
| Minimum pulse width | +1.122 |

Zero negatives across 20 corner/category lines. Map 0 errors / fit 0 errors / asm 0 errors.

## Artifacts

- `releases/Arcade-NBAHangtime-SRT_ERASE.rbf` — 4,124,308 bytes,
  sha256 `3609aec1842e15e0f2d8b0d7434cec43f44f14e98e7a5028ec798bdca0e9a898`,
  byte-identical to the raw `output_files/q256_scanfix/Arcade-SmashTV.rbf`, mtime 18:35.
- `releases/Arcade-NBAHangtime-SRT_ERASE.mra` — fork of BOTH_FIXES.mra, rbf basename updated.
- A/B reference: BOTH_FIXES rbf sha256 `758BF6D7…B12A82`, 4,121,768 bytes.

## Cabinet expectations

SHOULD fix: purple basketball fragments after UI transitions (panels genuinely black);
static startup screens no longer obscured; page-parity alternation artifacts; flat
sky/black background regions rendering as the erase color.

NOT expected to change: the missing gameplay courtside stand strip. Measured (frame 2685):
that band is 99.33% drawn pixels, only 0.67% erase-dependent. Its failure is a separate
fault — the cab ledger showed the stand blit cut mid-job (1,764/12,313 reads). Next
investigation: premature DMA termination (DIRQ `#dqwait` timeout / queue-kill chain).

DIAG_SRT overlay (with the diag macros): row1 = {latches, transfers} last frame — healthy
= `0001 | 007F` when erase is on (gameplay + most UI), `0001 | 0000` where erase is off
(test menus, FMV); row2 bit1 = sticky SRT-seen; row3 = running totals. Reading `0000|0000`
with sticky set would mean the sideband is not reaching the memsys on silicon.

Sim gates backing this build: Tier-1 core gate + Tier-2 entry-level integration gate
(real core + wolf_dma + DDR3 model vs blind goldens, byte-exact, mutation-killed incl.
palette-high preservation), D-lane unit gate, full core TB suite, aba-partial + DDR
pageflip regressions, ASE boot smoke 8000/8000 golden PCs.

## Production build — 2026-07-19 (Arcade-NBAHangtime_20260719)

Cut AFTER the cabinet confirmed the SRT page-erase fix on the SRT_ERASE diag build.
Same tree (HEAD aee16711, cabinet-validated BOTH_FIXES baseline + SRT commits), but
built CLEAN — no diagnostic overlays.

- Macros: `NBA_HANGTIME=1,USE_DDR3_GFX=1,USE_DDR3_VRAM=1` (no DIAG_* defines; overlay
  logic verified compile-gated out — DIAG_FLIP/DIAG_BACKDROP/DIAG_SRT guards in
  `rtl/wolf/wolf_top.sv` + `Arcade-SmashTV.sv`, and the qsf carries no VERILOG_MACRO).
  Note: every prior cab build shipped WITH diag overlays, so no-diag is a new config
  for the cab — expected-benign (pure logic removal) but stated for the record.
- Seed: default (4) failed multicorner STA (setup -0.161, corner 2). Bounded sweep
  (seeds 1,2,3,5, same procedure as seed_sweep_srt.sh): seed 1 rejected (-0.161),
  seed 2 rejected (-0.228 / -0.254), **seed 3 ACCEPTED** — 20/20 worst-case slack
  lines across all four corners, zero negatives.
- Five worst multicorner slacks (seed 3): setup 0.034, hold 0.071, hold 0.131,
  hold 0.203, hold 0.243.
- `releases/Arcade-NBAHangtime_20260719.rbf` — 4,128,220 bytes, sha256
  `83ec1784dc8d6a74d51e64218b9aa6e0c23cd695114ed724322177d398c72f89`, byte-identical
  to the raw `output_files/q256_scanfix/Arcade-SmashTV.rbf` from this run (mtime 20:25).
- `releases/Arcade-NBAHangtime_20260719.mra` — fork of the SRT_ERASE mra, only the
  rbf basename updated.
