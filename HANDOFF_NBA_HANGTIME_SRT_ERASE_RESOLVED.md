# NBA Hangtime UI/Stand-Layer Investigation — RESOLVED (SRT page erase)

## Status

**FIXED and cabinet-confirmed, 2026-07-19.** The graphics faults tracked in
`HANDOFF_NBA_HANGTIME_UI_STANDS_UNRESOLVED.md` are resolved. The user's cabinet
verdict on the SRT_ERASE build: done, all side effects fixed.

- Branch: `codex/umk3-sprite-diagnosis`
- Fix commits: `7d0b4c23` (tms34010 core P0027) + `aee1671` (wolf memsys Phase 2)
- Diag build (cab-confirmed): `releases/Arcade-NBAHangtime-SRT_ERASE.rbf`
  (sha256 `3609aec1…e9a898`, seed 1)
- Production build (no diag overlays): `releases/Arcade-NBAHangtime_20260719.rbf`
  (see `releases/SRT_ERASE_BUILD_NOTES.md` for its acceptance record)

## The root cause, in one paragraph

Every display IRQ, Hangtime (and the whole Williams/Midway Wolf-unit engine
family, UMK3 included) erases the just-hidden framebuffer page using TMS34010
**shift-register-transfer (SRT) cycles** — a hardware VRAM feature, not
ordinary writes. The DIRQ handler (`nba-hangtime/SRC/MAIN.ASM:614-735`) sets
`DPYCTL = NIL|DXV|SRT|>10` (0x6810; `SRT=800h`, GSP.EQU:70), latches blank
rows 510/511 into the VRAM shift register with `PIXT *A2,A2` (A2=`510*>1000`),
then runs `FILL L` with PSIZE=16, DPTCH=2 rows, DYDX=[127,1]: each of the 127
"pixel writes" is converted by SRT mode into a full **row transfer** writing
1024 VRAM entries (2 screen rows) from the shift register — 254 rows, the
whole visible hidden page, erased to the background color (palette entry 0 =
`@IRQSKYE`, copied every frame at MAIN.ASM:741). The FPGA TMS34010 core
implemented none of this: the erase executed as 127 stray 16-bit writes down
invisible column 0, and **the hidden page was never cleared**. Stale pixels
persisted with page parity — the purple UI fragments, obscured startup
screens, and (shared path) UMK3's missing sky/foremost layers.

## Why every previous test was green while the cabinet was wrong

MAME implements the SRT transfer as a `memcpy` into `m_local_videoram`
(`midtunit_v.cpp:330-339`) — **not an address-space write**. Therefore:

- Lua VRAM write-taps never saw the erase → no captured write stream ever
  contained it → every DMA replay and every VRAM-preloaded frame test was
  structurally blind to it.
- The DMA acceptance ledger (`30191AD0`) could be perfect while the page
  beneath was stale — exactly the trap the prior handoff documented.
- The old startup-oracle DPYCTL tap logged zero lines (broken), so the SRT
  window was invisible there too.

Lesson worth keeping: **a capture can only replay what its taps can see.**
Any future "live replay" oracle must include non-address-space effects
(shiftreg callbacks, device-internal memcpys) or it will pass charitably.

## The evidence chain (all primary-source, all cited)

1. **Assembly** (reachability): DIRQ SRT latch + FILL erase read directly from
   `MAIN.ASM`; `SRT=800h` equate; erase enabled in gameplay and nearly all UI
   (`dpageflip=1`; encoding at MAIN.ASM:109; only SRT site in the game is
   MAIN.ASM:638; BB.ASM:3468 is dead `.if 0` code).
2. **MAME 0.280** (behavior): `set_pixel_function` reroutes pixel ops on
   `DPYCTL & 0x0800` (`tms34010.cpp:941-947`); FILL has its own bit-11 check
   swapping its word-writer to `shiftreg_w`, which **discards the data
   operand** (`34010gfx.hxx:1809-1814`, `:223-230` — vendored pristine into
   `docs/mame-ref/` with `34010ops.hxx`); Wolf-unit callbacks registered at
   `midwunit.cpp:636-637`.
3. **TI 1988 User's Guide** (silicon): SRT semantics p114, the PSIZE=16
   requirement p252, and §9.10.2 documents this exact latch-blank-row +
   FILL-with-SRT bulk-erase technique.
4. **RTL** (the gap): zero references to DPYCTL bit 11 anywhere; FILL/PIXT
   unconditional plain-memory ops.

## The fix architecture

**Core (`7d0b4c23`, P0027):** SRT is a *sideband*, not core-sequenced loops.
`tms34010_core` asserts `mem_srt` with `mem_req` when live DPYCTL[11] converts
a graphics pixel access (PIXT all forms, FILL, DRAV; PIXBLT/LINE documented
unconverted — game-unreachable, assumptions A0032). Contract (in
`rtl/tms34010/changelog.md`): SRT read = latch 512 CPU words at `addr>>4`,
rdata = first word; SRT write = copy the row buffer to 512 words at `addr>>4`,
wdata discarded; both ack-blocked so FILL self-paces.

**Memsys (`aee1671`, Phase 2):** `mem_srt` wired through `wolf_top` →
`wolf_memsys` → `wolf_mem`. Transfers move **1024 full 16-bit entries**
(palette-high bytes included — MAME memcpys whole entries). Shipping DDR3 path
= a dedicated **D-lane** in `stv_vram_ddr_top`: 256-beat burst latch/transfer
in 8×32-beat sub-bursts, parked behind a drained C combiner, outranked by
B/scanout, firing the scan-cache invalidation with its true 2-row span,
participating in `wr_busy`, core-reset domain (P0022 pattern). Word-serial
reuse of the A-lane was rejected by measurement (~10-20 ms/frame; the D-lane
does the erase in well under a millisecond inside vblank). A `DIAG_SRT`
overlay ({latches, transfers}/frame + sticky bit-11 flag) exists behind its
macro for future silicon debugging.

## How it was proven (the method is the deliverable)

Blind dual-transcription at two tiers, mutation-tested, adversarially
verified, per §5 of the doctrine:

- **Tier 1 (core):** `sim/golden_srt_page_erase.py` (written only from the
  MAME gospel + UG) vs `rtl/tms34010/sim/tb/tb_srt_page_erase.sv` (real core,
  written only from the assembly + UG). Old core: failed exactly in the erase
  rows AND was **byte-identical to the golden's `--no-srt` mutation** — the
  strongest possible proof the harness modeled the real gap. Fixed core:
  byte-identical to the baseline golden. Mutations (`--no-srt`, `--sr512`,
  `--wrong-page`, `--zero-fill`) all diverge — a generic zero-fill cannot pass.
- **Tier 2 (memsys, entry space):** `sim/golden_srt_entry_level.py` vs
  `sim/tb_wolf_srt2_contract.sv` (real core + real `wolf_dma` + `stv_vram_ddr_top`
  + DDR3 model, full DIRQ sequence + transparent 8002 sprite on both pages).
  0 differing tokens; the `--pixel-only-copy` mutation (palette-high loss)
  kills by 420,373 tokens. D-lane unit gate covers burst math, scan-cache
  invalidation, `wr_busy`, A/C ordering, with its own mutants killed.
- **Verification:** independent reproduction from fresh compiles, oracle
  sha256 audits, coverage probes (fix disabled → old failure signature
  returns), full core suite (121 PASS + 1 pre-existing unrelated FAIL),
  aba-partial + DDR pageflip regressions, ASE boot smoke 8000/8000 golden PCs.

## Build/timing record

- Manifest-gated: build inputs = BOTH_FIXES cabinet baseline **byte-identical**
  + the two SRT commits only (`releases/BOTH_FIXES_inputs_manifest.sha256`).
- Seed 4 (the old accepted seed) failed multicorner setup by -0.444 ns at
  Slow -40C on **pre-existing** `wolf_dma` paths (`bpp_c`/`o_r` →
  `src_state_addr_r` — the dirty-baseline gfx-stream register family; zero SRT
  paths; adjudicated by TimeQuest query before any action). Bounded seed sweep
  → **seed 1** closed all 20 corner/category lines (worst setup +0.021 @
  -40C / +0.330 @ 100C; hold +0.110; recovery +4.253; removal +0.511;
  min-pulse +1.122).
- If a future rebuild reopens those wolf_dma paths: the correct move is a
  *justified* multicycle analysis (`bpp_c` is per-blit constant, `o_r`
  once-per-row — likely genuinely multicycle-safe), NOT constraint-widening
  under timing pressure, and NOT unbounded seed roulette.

## Corrections to the previous handoff's conclusions

- "Autoerase is not the Wolf-unit answer" was half right: the Y-unit
  *scanline* autoerase engine stays off (still true — never enable it), but
  "Hangtime clears through explicit game writes" missed that those writes are
  SRT cycles. Software page erasure was the answer all along.
- The scanout/coladdr suspicion (`(dpyadr & 0x7c) << 4`) was proven a no-op
  for this register set (DUDATE=0x10 makes the term vanish under `& 0x1ff`).
- The stand-strip band was measured as only 0.67% erase-dependent (frame 2685
  composition), so the SRT fix was not predicted to cure it — the cabinet
  says everything is fixed, which exceeds the prediction. The mid-job-cut
  ledger reading (`06E403AE`) from the earlier diag build therefore most
  likely shared the same upstream cause or was cured by the same change;
  no further action is open. If a stand-type symptom ever recurs, start from
  the DIRQ `#dqwait` timeout / queue-kill instrumentation, not from scratch.

## What UMK3 inherits

The fix lives entirely in the shared Wolf-unit path (TMS34010 core + wolf
memsys). A UMK3 build from this branch picks it up with zero porting. The
UMK3 symptoms that match the erase signature (missing sky thirds, holes above
the ground plane, foremost-layer losses alternating with page parity, the
vortex-center background) should be re-tested on the cab with the next UMK3
build. The Hangtime-specific D60E opcode fix and signed SUBXY remain shared
CPU corrections, independent of this.

## Residual notes (documented, deliberate, not bugs)

- PIXBLT/LINE pixel accesses are not SRT-converted (A0032; game-unreachable —
  MAIN.ASM:638 is the game's only SRT site, PIXT+FILL).
- SRT latch ack returns the CPU-visible word, not MAME's `m_shiftreg[0]`
  (A0033; the game discards the PIXT result).
- The D-lane requires beat-aligned SRT addresses (the game's are; misaligned
  ops fall back to normal accesses with a sim warning).
- Setup margin at the (unrealistic-for-a-cab) -40C corner is thin (+0.021);
  the 100C corner is +0.330.
- `sim/build/srt_tb/` on disk holds stale pre-fix dumps; the authoritative
  passing dumps are `srt_tb_fixed/` (cosmetic).

## Key files

| What | Where |
|---|---|
| Root-cause + method addendum | `HANDOFF_NBA_HANGTIME_UI_STANDS_UNRESOLVED.md` (addendum section) |
| Core SRT implementation | `rtl/tms34010/rtl/core/tms34010_core.sv`, `io/tms34010_io_regs.sv` (P0027, PATCHES.md) |
| Memsys D-lane + wiring | `rtl/sdram/stv_vram_ddr_top.sv`, `rtl/wolf/wolf_mem.sv`, `wolf_memsys.sv`, `wolf_top.sv` |
| Sideband contract for future consumers | `rtl/tms34010/changelog.md` ("Sideband contract for Phase 2") |
| Tier-1 gate | `sim/golden_srt_page_erase.py` + `rtl/tms34010/sim/tb/tb_srt_page_erase.sv` |
| Tier-2 gate | `sim/golden_srt_entry_level.py` + `sim/tb_wolf_srt2_contract.sv` + `sim/run_wolf_srt2_contract.sh` |
| D-lane unit gate | `sim/tb_wolf_vram_srt_dlane.sv` + `sim/run_wolf_vram_srt_dlane.sh` |
| Vendored gospel | `docs/mame-ref/34010gfx.hxx`, `34010ops.hxx` (pristine mame0280), `tms34010.cpp`, `../mame-gospel/midway/midtunit_v.cpp` |
| Build records | `releases/SRT_ERASE_BUILD_NOTES.md`, `releases/BOTH_FIXES_inputs_manifest.sha256` |
