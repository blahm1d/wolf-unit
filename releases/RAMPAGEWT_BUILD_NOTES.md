# Arcade-RampageWT build notes — 2026-07-19

## What this build is

First Rampage World Tour RBF, `RAMPAGE_WT=1` config on the cabinet-proven Wolf-unit chassis (Hangtime branch `codex/umk3-sprite-diagnosis`, SRT page-erase fix included).

- HEAD: `d81ff82` (branch `codex/umk3-sprite-diagnosis`)
  - Commit: RWT build-ready config (PIC 465, 3P inputs, boot smoke gates verified)
- Previous: Hangtime SRT page-erase fix (`7d0b4c23` + `aee1671`), cab-confirmed

## Build provenance

- Recipe: `quartus/build_hw.sh "RAMPAGE_WT=1,USE_DDR3_GFX=1,USE_DDR3_VRAM=1" Arcade-RampageWT`
- Macros: `RAMPAGE_WT=1,USE_DDR3_GFX=1,USE_DDR3_VRAM=1`
- Seed: **2** (qsf default 4 was attempted first; fit/STA progression on seeds 1,2; seed 2 closed all corners)

## STA acceptance (multicorner worst, all four corners)

| Category | Worst slack (ns) |
|---|---|
| Setup | **+3.772** (Fast 100C) |
| Hold | +0.096 |
| Recovery | +5.393 |
| Removal | +0.466 |
| Minimum pulse width | +1.122 |

Zero negatives across 20 corner/category lines. Map 0 errors / fit 0 errors / asm 0 errors.

## Artifacts

- `releases/Arcade-RampageWT.rbf` — 4,134,712 bytes,
  sha256 `e517f77c0b21cd1e4ef2a7fbf88955c4aa57c654130d1a8ba6a41f0`,
  byte-identical to the raw `output_files/q256_scanfix/Arcade-SmashTV.rbf`, mtime 21:38.
- `releases/Rampage World Tour.mra` — game config with rbf name Arcade-RampageWT.

## Cabinet expectations

**First boot after flash:** "CMOS INVALID … ERRORS DETECTED -- ANY BUTTON TO CONTINUE" — that is
**NORMAL two-phase NVRAM behavior** (fresh CMOS). Press a button or power-cycle; the second boot will
proceed to attract. This is not a core bug; every Wolf-unit game boots this way on fresh CMOS.

**PIC 465 handshake:** the security exchange gets its **first-ever silicon exercise** on this boot.
The table (`128'h8C09_69CD_2519_7F61_D70D_4110_1003_085B`) was dual-captured from MAME 0.280 and
verified by sim replay (`tb_wolf_pic T5`), but silicon always proves protocol correctness that sims
cannot. A security-style boot block (CPU halts, security LED patterns) would point here first.

**Gfx:** 16 MB ROM, strict prefix of the Hangtime stream (same DDR3 partition, zero loader changes).

**Input:** 3P (Jump bit 6, Punch bit 4, Kick bit 5; IN1 P3 bits [6:0]; START3 IN2 bit 9); DSW idle
0xFBBE with Test Switch on bit 15 (re-derived from driver source `INPUT_PORTS(rmpgwt)`).

**DCS audio:** identical to Hangtime/UMK3; shares the Wolf-unit DIRQ → SRT page-erase is load-bearing
from frame 1 (the fix was necessary for both to render correctly).

## Sim gates (build-ready, 2026-07-19)

- ASE boot smoke: 8000/8000 golden PCs matched, zero divergence (reset vector FF941CC0, MAME golden
  starts FF941CD0)
- PIC TB (T5 full-exchange replay): byte-exact vs captured exchange (37 writes/17 reads, all responses
  matched)
- Regressions: UMK3 ASE boot smoke 8000/8000, Hangtime ASE boot smoke 8000/8000, Tier-1 SRT gate
  byte-identical to baseline

Note: the boot smoke window (~60k cycles) ends far before the PIC exchange (~1.6M), so first-silicon
exercise of the PIC handshake is the true proof. The sims covered the build config readiness; the cab
will be the protocol arbiter.
