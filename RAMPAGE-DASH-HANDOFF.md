# Rampage World Tour (Wolf-unit) — full bring-up handoff

_Session 2026-07-21. Self-contained: a fresh instance should be able to continue from this alone._
Branch **`rampage-wt`**, worktree **`D:/deck/fpga/umk3/rampage-wt-tree`** (a git worktree off the umk3
repo). Build only via `build_hw.sh` (see §6) and **ASK before any Quartus** (memory `ask-before-quartus`:
the user runs multiple core autopilots on one machine; concurrent fits kill each other).

## 2026-07-22 2E cabinet-confirmed dash fix (LATEST AUTHORITATIVE STATUS)
- **CABINET RESULT:** `Arcade-RampageWT-2E.rbf` with the active 2E MRA removes the diagonal black
  dashes. The downstream pixel-rate blanking diagnosis and transparent Wolf video handoff are now
  simulation-, Quartus-, and hardware-confirmed.
- **Root cause found after the 2D cabinet failure:** the unfinished Rampage-only output/geometry stage
  in `rtl/wolf/wolf_top.sv` used `vline_cnt` as though it counted raster lines, but incremented it on
  every `ce_pix`. Its gate therefore showed 254 pixels, blanked 15 pixels, and repeated every 269
  pixel clocks. A Wolf raster line is 506 clocks; because 269 does not divide 506, those black gaps
  move horizontally from line to line and appear as diagonal dashes.
- The bad gate was downstream of `wolf_video_top` and all VRAM, cache, scanline, palette, and page-flip
  logic. That fully explains why 2B, 2C, and 2D produced the same cabinet image despite changing three
  different cache/coherency mechanisms.
- Candidate fix removes the entire unfinished geometry block and passes `wolf_video_top` RGB, DE,
  sync, and blank signals directly through the new `rtl/wolf/wolf_video_post.sv`. This matches the
  shipped UMK3 Wolf topology. Smash TV and NARC use their separate Y/Z-unit video paths and do not use
  this Wolf post stage.
- All speculative 2B-2D cache/upper-line-buffer changes have been removed from the candidate. The
  shared `stv_vram_ddr_top`, `wolf_memsys`, `wolf_video_top`, and `yunit_scanline` contents are back to
  branch HEAD behavior; this candidate changes only the downstream Wolf handoff plus its test/build
  plumbing.
- Exact cabinet-shaped discriminator `sim/run_rampage_dash_gate.sh` drives an unbroken nonblack raster
  through the final Wolf handoff. Production reports `INTERIOR_BLACK=0`. The test-only exact old-stage
  mutation reports `INTERIOR_BLACK=126` with walking first-gap positions
  `256,32,54,88,122,156`; the gate therefore fails before and passes after for the actual dash shape.
- Regression status: Wolf video matrix **51/51 PASS**; complete DDR/page-flip gate PASS, including all
  existing mutations and 192/192 RGB pixels; approved production synthesis conversion PASS at 43 SV
  files, 14,641 lines, and 0 size-casts remaining. `git diff --check` is clean apart from existing
  line-ending notices.
- User-approved Quartus build `Arcade-RampageWT-2E` completed Analysis & Synthesis, Fitter, TimeQuest,
  and Assembler with **0 errors**. Release artifact `releases/Arcade-RampageWT-2E.rbf` is 4,152,088
  bytes, SHA-256 `692F5803BB1491372E638D7A67BAFA1D3014164E02362FD735B92F7B6D887F54`, and is byte-identical
  to the generated `output_files/q256_scanfix/Arcade-SmashTV.rbf`. The captured build-input manifest
  verifies unchanged after fitting.
- 2E fit: 32,202 / 41,910 ALMs (77%), 29,096 registers, 3,170,004 / 5,662,720 block-memory bits
  (56%), 414 / 553 RAM blocks (75%), and 49 / 112 DSPs (44%). Router estimate was 31% average / 49%
  peak; final interconnect report is 38.0% average, 57.6% total peak, and 62.5% worst directional peak.
- Functional setup/hold slack is positive at both slow corners: HDMI setup +0.462/+0.128 ns,
  `h2f_user0_clk` +2.932/+3.038 ns, and SDRAM +4.271/+4.437 ns at 100 C/-40 C. Only the known
  PLL-internal emulation divclk setup path is negative (-0.416/-0.533 ns); every reported hold is
  positive.
- Both active MRAs select the cabinet-confirmed 2E; BOOT/GEOM diagnostic MRAs remain untouched. The
  dash fix is complete. No commit has been made; commit only when the user requests it.

## 2026-07-22 2D cabinet failure (SUPERSEDED by downstream root above)
- Cabinet test of `Arcade-RampageWT-2D.rbf` produced the **same diagonal black dashes**. 2D is a known
  cabinet failure. Do not present or commit the upper-line-buffer snoop as the completed dash fix.
- This is the **third cabinet-tested dash-fix failure**: 2B, 2C, and 2D. An earlier dash build attempt
  failed Quartus fitting and produced no RBF, so it was not a fourth cabinet test.
- The exact simulations found real stale-data mechanisms, but unchanged cabinet output proves none was
  the cabinet artifact's controlling mechanism. Confidence in the prior DDR/cache diagnosis is withdrawn.
- Both active MRAs still select the known-failing 2D image only to preserve the exact tested pairing.
  Do not run another Quartus build until a new cabinet-relevant discriminator exists and the user gives
  per-build approval.
- **NEXT:** trace what 2B/2C/2D left unchanged in the actual scanout path and distinguish source pixels,
  scan starvation, palette/blanking, and downstream video corruption before proposing another RBF.

## 2026-07-21 2C cabinet result + 2D upper-line-buffer build (SUPERSEDED by 2D cabinet failure above)
- Cabinet test of `Arcade-RampageWT-2C.rbf` produced the **same diagonal black dashes**. Treat that as
  decisive: the lower DDR B-cache BSNOOP/warm-hit bugs are real simulation defects, but 2C proves they
  were not sufficient to fix the cabinet artifact. 2C is a known cabinet failure and must not be
  committed or presented as the completed dash fix.
- The missing cache level is `yunit_scanline.lb[]`, above the DDR B-cache. Rampage can accept a visible-
  page blitter pixel after that row is already prefetched into `lb[]`; making DDR/cache coherent cannot
  update this older on-chip copy. That exactly explains why both 2B and 2C looked unchanged on hardware.
- New exact fail-before gate `sim/run_scanline_livewrite.sh`: row 6/col 3 is prefetched as `0025`, then
  the framebuffer accepts `E525` before raster consumption. Pre-fix production returns stale `0025`;
  hidden-page writes remain isolated. The Rampage-only upper-buffer snoop returns `E525`; a same-edge
  accept/read returns `E628` through an explicit mixed-port bypass. `MUT_NO_LB_SNOOP` recreates both
  stale results while retaining hidden-page isolation.
- Implementation is scoped by `RAMPAGE_WT`: `wolf_memsys` exposes only an accepted blitter write
  (`dma_fb_we && dma_fb_ack`), `wolf_top` routes it to `wolf_video_top`, and `yunit_scanline` overlays
  matching prefetched/loading rows. The proven `lb[]` keeps its single write port; late writes use a
  separate 1W1R M10K overlay plus per-entry validity. Default/non-Rampage builds set
  `LIVE_WRITE_SNOOP=0`, so shipped UMK3's scanout behavior is unchanged.
- Current verification: exact live-write production PASS + mutation FAIL; legacy `tb_yunit_scanline`
  PASS; complete Wolf DDR page-flip gate PASS including all existing mutations; final Rampage sv2v
  hierarchy converts 42 files to 14,813 lines with 0 size-casts and retains 19-bit snoop addresses.
- The lower `stv_vram_ddr_top.sv` source remains the already-gated 2C hash-object
  `b97b0f8e87c0c05ae8a0458a0aacf97b1702ff16`; its full DDR/contention results below remain applicable.
- User-approved Quartus build `Arcade-RampageWT-2D` completed Analysis & Synthesis, Fitter,
  TimeQuest, and Assembler with **0 errors**. Release artifact:
  `releases/Arcade-RampageWT-2D.rbf`, 4,286,304 bytes, SHA-256
  `91F7F166EE99879DC32D1B69BD7FF918103D66096B725FF82150AB39095B1D7A`; byte-identical to the
  generated `output_files/q256_scanfix/Arcade-SmashTV.rbf`. Both active MRA copies select 2D; BOOT/GEOM
  diagnostic MRAs remain untouched.
- 2D fit: 37,574 / 41,910 ALMs (90%), 30,831 registers, 3,183,451 / 5,662,720 block-memory bits
  (56%), 413 / 553 RAM blocks (75%), and 49 / 112 DSPs (44%). Final routing is 47.2% average and
  71.9% peak. The new `lb_snoop_rtl_0` inferred as a 1024x15 simple-dual-port M10K (bit 15 is unused
  by Wolf and optimized away); `rc_rtl_0` remains a 128x60 simple-dual-port M10K. No ALMs are used
  as memory, so neither cache spilled into logic.
- 2D timing: all functional-clock setup/hold slack is positive at slow 100 C and slow -40 C.
  Worst setup values are HDMI +0.168/+0.116 ns, `h2f_user0_clk` +2.680/+3.085 ns, and SDRAM
  +4.307/+4.443 ns; corresponding holds are also positive. Only the known PLL-internal emu divclk
  setup report is negative (-0.863/-0.702 ns).
- Final build-input hash verification passed. Shipped UMK3 and WIP NARC remain byte-identical to their
  start-of-work copies. The WIP Smash TV sibling changed externally earlier in the session and was not
  touched or reconciled from this worktree.
- **RESULT:** 2D produced the same diagonal dashes on the cabinet. It is build-verified but a known
  cabinet failure; see the authoritative section above.

## 2026-07-21 2C pretest status (SUPERSEDED by cabinet result above)
- Cabinet test of `Arcade-RampageWT-2B.rbf` **still showed the diagonal black dashes**. Therefore the
  earlier sim result/build below proved a real cache-thrash bug but did **not** complete the cabinet fix.
- The 2B MRA was audited and was not the cause of the 2B artifact: program, graphics (u133..u118),
  and sound ROM CRC/order match the working profile. Both active MRA copies now explicitly select
  `Arcade-RampageWT-2C`; the BOOT/GEOM diagnostic MRAs remain unchanged.
- Missing mechanism found from the cabinet result: a warm B-cache HIT bypasses the cold-fill
  publication fence. A newly accepted Rampage framebuffer pixel can still be in `wc`, live `wf`, or
  the popped C job while `rc_q` contains the old (normally black) pixel. Commit-time write-through is
  too late for that scan, producing the moving diagonal old/black pixels.
- New C5 is a true fail-before discriminator: DDR/cache old value `A025`, accepted `wc` value `E525`.
  The pre-fix RTL returned `A025` while the setup proved `E525` was still in `wc`. Production now
  forwards only the requested 16-bit warm-hit lane across pending C stages, plus a one-cycle accepted-
  write hold for M10K mixed-port read-during-write. It does **not** add an `rc[]` write port.
- Focused gate now passes C1-C5 in production. `MUT_NO_BSNOOP`, `MUT_NO_BMERGE`,
  `MUT_NO_CWT_FINAL`, and new `MUT_NO_HIT_SNOOP` all fail for their intended reason; the new mutation
  fails C5 with the exact `A025` vs `E525` stale warm-hit mismatch. Full `sim/run_ddr3.sh` cross-diff
  also passes and kills every posted/publication mutant for its intended reason.
- Final 10-frame contention gate passes in both modes. Loaded A+B: scan/GFX/CPU/sweep/protocol errors
  all 0, max scan latency 635, max line service 2456 vs 6072 budget, 0 overruns. No-GFX control: all
  errors 0, max scan latency 263, max line service 2084, 0 overruns. Final DUT hash-object for
  `stv_vram_ddr_top.sv` is `b97b0f8e87c0c05ae8a0458a0aacf97b1702ff16`.
- Final `run_ddr3.sh` passes P0/P1 and kills every posted/publication mutant for the intended reason.
  `build_sv2v.sh` also passes: 42 SV files -> 14,742-line Quartus input, 0 size-casts remaining. The
  converted Verilog retains the warm-hit forwarding and exactly one priority-encoded `rc[]` write
  chain (`fill`, `else if cwt`).
- User-approved Quartus build `Arcade-RampageWT-2C` completed Analysis & Synthesis, Fitter,
  TimeQuest, and Assembler with **0 errors**. Release artifact:
  `releases/Arcade-RampageWT-2C.rbf`, 4,273,108 bytes, SHA-256
  `9BC637E8B05D3A8A2E29C6C87D5F80C6C009F2609FF37CECA958DD6909E3CCD0`; byte-identical to the
  generated `output_files/q256_scanfix/Arcade-SmashTV.rbf`.
- 2C fit: 36,839 / 41,910 ALMs (88%), 29,950 registers, 3,168,091 / 5,662,720 block-memory bits
  (56%), 411 / 553 RAM blocks (74%), and 49 / 112 DSPs (44%). `rc_rtl_0` remains a 128x60,
  7,680-bit simple-dual-port `ALTSYNCRAM`, proving the hit-forwarding change did not add a cache-RAM
  write port or spill it into registers. Placement/routing succeeded (36% average, 51% peak routing).
- 2C timing: all functional-clock setup slack is positive (`h2f_user0_clk` +2.771/+3.013 ns at
  slow 100 C/-40 C, SDRAM +4.271/+4.437 ns, HDMI PLL divclk +0.307/+0.189 ns), and functional holds
  are positive. Only the known PLL-internal emu divclk setup report is negative (-0.791/-0.884 ns).
  **NEXT: cabinet-test 2C with the updated active MRA.** Confirm dashes, boot/gameplay, and OSD
  Direct Video/Volume independence. Do not commit until that cabinet result is known.
- Isolation recheck: shipped UMK3 remains SHA-256 `876109C2...761C` and WIP NARC remains
  `9E52B724...3FBB`, identical to the start-of-work hashes. The WIP Smash TV sibling changed
  **externally during this session** (last-write 20:14:58, now `2A8512A9...4B5`; initial
  `91E10525...235`). Do not merge/reconcile or overwrite it here; this task changed only the Rampage
  worktree.

## 2026-07-21 prior 2B build result (SUPERSEDED by cabinet correction above)
- The fit-risk refactor is proven on hardware synthesis: `Arcade-RampageWT-2B` completed
  Analysis & Synthesis, Fitter, TimeQuest, and Assembler with **0 errors**. Fitter placement and
  routing both succeeded; the old `Error 11802` is resolved.
- Release artifact: `releases/Arcade-RampageWT-2B.rbf`, 4,194,516 bytes,
  SHA-256 `6B840D18A2DC25E2ABBDD87789994696079FE114B8386731B94F6307B0ED8140`.
  It is byte-identical to `output_files/q256_scanfix/Arcade-SmashTV.rbf`.
- Fit resources: **33,988 / 41,910 ALMs (81%)**, 3,168,091 / 5,662,720 block-memory bits (56%),
  411 / 553 RAM blocks (74%), 49 / 112 DSPs (44%). The scan cache `rc_rtl_0` inferred as a
  128x60 dual-port `altsyncram`, confirming the single-write-port refactor did not spill it to regs.
- Timing: every functional clock has positive setup slack (`h2f_user0_clk` +1.939 ns,
  `SDRAM_CLK` +4.266 ns); only the known PLL-internal `emu|pll|...|divclk` report is negative
  (-1.664 ns at slow/100 C, -1.373 ns at slow/-40 C).
- Extra adversarial audit caught and fixed one omitted edge case before the build: `tst_wnext`
  excludes the final accepted beat of a C-lane burst, so the warm scan cache kept that tail beat
  stale. Production now uses `tst_wnext || tst_wr_done`; C4 in `tb_vram_bsnoop.sv` proves all four
  tail pixels fail before/pass after. `MUT_NO_CWT_FINAL` restores the omission and fails only C4.
- Final focused gate: production PASS; `MUT_NO_BSNOOP`, `MUT_NO_BMERGE`, and
  `MUT_NO_CWT_FINAL` all FAIL for their named reason. Full `run_ddr3.sh` cross-diff PASS with every
  fence/posted mutant killed. Ten-frame loaded `run_wolf_ddr3_contention.sh` PASS: scan/gfx/CPU/
  sweep/protocol errors all 0, max scan latency 635 clocks, line overruns 0.
- Shipped UMK3, WIP Smash TV, and WIP NARC `stv_vram_ddr_top.sv` copies were hash-checked and left
  byte-for-byte untouched. All new edits are confined to the dedicated Rampage worktree.
- **NEXT STEP:** cab-flash this RBF with `releases/Rampage World Tour.mra`; confirm the diagonal
  black dashes are gone, gameplay/boot remain good, and Direct Video/Volume remain independent.
  Do not commit the dash fix until that cab result is known.

---

## 0. TL;DR status
- **Boots + plays on the cab.** CRTC black-screen + OSD menu fixes COMMITTED (`c19ef89`), cab-confirmed.
- **Dash artifact**: lower DDR/cache fixes in 2B/2C were real but cabinet-insufficient. The remaining
  stale copy was the upper `yunit_scanline` line buffer. Its Rampage-only accepted-write overlay has an
  exact fail-before/pass-after gate, kills its dedicated mutation, passes the full Wolf DDR page-flip
  gate, and fits as a dedicated M10K in `Arcade-RampageWT-2D`.
- **IMMEDIATE NEXT STEP**: diagnose the unchanged cabinet artifact outside the disproven DDR/cache
  hypothesis. The dash fix remains deliberately uncommitted.

---

## 1. History (the arc — how we got here)
1. **Opened** on "the DCS text screen is squished/broken" (prior `RAMPAGE_HANDOFF.md`, 5 earlier RBFs that
   chased geometry/clock/scandoubler and never fixed it).
2. **Squish was a RED HERRING.** Agents + a screen-as-ruler diag overlay (`wolf_diag_geom_overlay.sv`,
   `+define+DIAG_GEOM`) proved the raster is a correct **400x254**, the scaler isn't compressing (the grid
   is even/full-width), and UMK3 is clean. MAME confirmed rmpgwt & umk3 program byte-identical CRTC.
3. **Branch clobber detour**: an NBA Hangtime CRT "rollback to pre-CRT HDMI" reset the shared
   `codex/umk3-sprite-diagnosis` branch back to `ce02f0e`, ORPHANING the Rampage commits (they shared a
   branch+worktree). Recovered them onto branch **`rampage-wt`** in a dedicated worktree.
4. **The real boot bug** (via GEOM/BOOT diag overlays + MAME ground-truth): fresh-NVRAM rmpgwt in MAME
   reaches a **bright** "CMOS INVALID — ANY BUTTON TO CONTINUE" screen, CPU looping `FF9119F0-FF911B70`.
   The FPGA was **black** there. Root cause below (§2a). Fixed → cab now boots, plays.
5. **Dash artifact** surfaced once it rendered: diagonal 1px black dashes. Root-caused to DDR B-cache
   scan-vs-write contention (§2c). Ported STV **BSNOOP**; sim-green; **Fitter failed (Error 11802)**;
   fixed the fit (§2d); re-verified; 2B then failed cabinet because warm-hit forwarding was still absent.
   Added the C5-proven warm-hit fix and built 2C, which still failed on the cabinet. The remaining stale
   upper scanline-buffer copy was corrected and built as 2D, but 2D also produced the same cabinet
   artifact. These are verified RTL defects, not yet the cabinet dash root cause.

---

## 2. Findings (root causes + fixes, with file:line)

### 2a. CRTC black-screen — FIXED, COMMITTED `c19ef89`, CAB-CONFIRMED
- **Cause:** the shared TMS34010 core dropped the **high 16 bits of any FS>16 field write to IO space**.
  Rampage's CRTC init (`FF917FC0`: `SETF FS1=32`, `MOVE *B0+,*B2+,1`) programs the display registers as
  32-bit pairs → `HTOTAL/VTOTAL/HEBLNK/VEBLNK` (idx+1 halves) never written → stay 0 → `tms34010_video`
  `vblank_start` guard (`htotal!=0 && vtotal!=0`) kills the display IRQ → black while CPU runs.
- **Why only Rampage:** UMK3's CRTC init (`FFBA5DA0`) uses FS0=**16-bit** writes → `field_contained` path,
  immune. (Independently proven by iteration arithmetic: both copy the same 448-bit table, umk3 as 28x16,
  rmpgwt as 14x32.)
- **Fix:** `rtl/tms34010/rtl/core/tms34010_core.sv` passes full field width; `rtl/tms34010/rtl/io/
  tms34010_io_regs.sv` spans an FS>16 IO write into `io_reg[idx]` AND `io_reg[idx+1]`. Gated `size>16` →
  all <=16-bit writes byte-identical → **proven no-op, Wolf/T/Y-unit family-safe**.

### 2b. OSD menu collision — FIXED, COMMITTED `c19ef89`, CAB-CONFIRMED
- Direct Video shared status bit-10 with the Volume item. Moved Direct Video to **O3** (`Arcade-SmashTV.sv`
  CONF_STR). Toggling one no longer moves the other.

### 2c. Dash artifact — root cause (UNCOMMITTED fix, see 2d)
- Diagonal ~1px black dashes in otherwise-correct art. NOT geometry/scaler (proven §1.2).
- **Cause:** scan-vs-write contention in the SHARED DDR-VRAM B-cache (`rtl/sdram/stv_vram_ddr_top.sv`). A
  blitter write to the **currently-scanned** row dropped `rc_valid` (old L296) → full 128-beat re-burst →
  `scan_ack` starved → `yunit_scanline` served unfilled slots = dash. UMK3 draws to the hidden page → never
  hits the scanned row → clean. Reproduced in `sim/tb_scanline_contention.sv` (MODE=1 FAIL, MODE=2 PASS).
- **Fix design (STV BSNOOP `27a1bc2`, adapted):** fill-time snoop-merge (`bfill_merged`) overlays each fill
  beat with uncommitted in-flight writes (Rampage's `wc` combiner + `wf` FIFO); C-lane **write-through** keeps
  the cached row valid+coherent (no invalidate → no re-burst → no dash); A/D keep the invalidate + pub fence.
  Snoop covers ONLY uncommitted writes (committed `A fwd_beat`/`c_fwd` stay with the fence — double-covering
  masked a fence mutant). See `TEXT-SQUISH-NOTES.md` + `smash tv/Arcade-SmashTV_MiSTer/BSNOOP-PORT-NOTES.md`.

### 2d. Dash fix FIT FAILURE + fit fix — UNCOMMITTED, sim-verified, 2C BUILT
- **First build FAILED**: `Fitter Error 11802 (Can't fit design in device)`, 37 min in, no RBF. Cause: the
  C-lane write-through added a **second write port** to `rc[]` (128x64b) — `rc[fillbeat]<=` (fill) AND
  `rc[cwt_col]<=` (write-through) at different addresses → can't map to one M10K → spilled to registers →
  resource blowup. (map/A&S had passed 0 errors; it's a FIT/resource problem — the §3 "sim-green but won't
  fit" trap.)
- **Fit fix (applied):** collapsed the two writes into ONE priority-muxed write port in the B-block
  `always_ff` (`stv_vram_ddr_top.sv` ~L293 fill increment kept; ~L331 single muxed `if((bts==B_FILL)&&
  b_rd_valid) rc[fillbeat]<=bfill_merged; else if(cwt_req) rc[cwt_col]<=cwt_data;`). Provably behavior-
  identical (the two writes are mutually exclusive: fill runs with rc_valid=0, cwt requires rc_valid=1) →
  infers 1W1R M10K. Quartus 2C confirms `rc_rtl_0` remains a simple-dual-port `ALTSYNCRAM` and the
  complete design fits at 88% ALMs.

---

## 3. Verification state
Re-run after the final warm-hit fix — all green:
- **`sim/run_vram_bsnoop.sh`** → `GATE: PASS` (default C1-C5 PASS; `MUT_NO_BSNOOP`,
  `MUT_NO_BMERGE`, `MUT_NO_CWT_FINAL`, and `MUT_NO_HIT_SNOOP` each fail for the intended reason).
- **`sim/run_ddr3.sh`** → exit 0; base **bit-exact vs SDRAM golden**; all fence/posted mutants killed for
  intended reasons.
- **`sim/run_wolf_ddr3_contention.sh`** → both 10-frame modes PASS: loaded A+B max scan latency 635,
  max line service 2456/6072; no-GFX max scan latency 263, max line service 2084/6072; all errors and
  line overruns 0.
- **`sim/run_scanline_contention.sh`** MODE=2 (umk3) PASS.
- Scope: only `rtl/sdram/stv_vram_ddr_top.sv` RTL changed for the dash; no existing gate weakened.
- **Quartus 2C** → all four stages 0 errors; fitter placement/routing successful; all functional-clock
  setup and hold slacks positive. See the authoritative status block for artifact hash and fit details.
- Note: iverilog emits `sorry: constant selects in always_*` at the write-through — BENIGN (sensitivity-list
  conservatism for always_comb; values correct). sv2v→Quartus passed it with 0 errors.

---

## 4. NEXT STEPS (ordered)
1. **Cab-flash `Arcade-RampageWT-2C` with the updated active MRA**: confirm dashes gone, still plays,
   and menu remains independent. If a dash survives → check the
   beam-chase residual (§5).
2. **Commit the dash fix only after cabinet confirmation**: `rtl/sdram/stv_vram_ddr_top.sv` + new
   `sim/tb_vram_bsnoop.sv`,
   `sim/run_vram_bsnoop.sh`, `sim/tb_scanline_contention.sv`, `sim/run_scanline_contention.sh`. Separate
   commit from the `c19ef89` milestone.
3. **Shared-core ledger**: the committed tms34010 diff also carries STV-origin fixes (`mv_load_data_q`
   ack-latch, SUBXY signed C/V) — record so NARC/STV/UMK3/Rampage copies stay reconciled.
4. **Boot residuals** (non-blocking): extend boot-smoke PC-diff past the PIC exchange (~frame 117); run
   `DCS_ONLY_TEST` with rmpgwt u2-u5 to confirm the real ADSP-2105 doesn't hit `dbg_unimpl` after the chime.
5. **Family carry**: the CRTC FS>16 fix is regression-safe family-wide; one `crtc_boot.lua` trace per
   Wolf/T/Y-unit game shows which others used the 32-bit idiom and are pre-solved.

---

## 5. Risks / provenance
- **Beam-chase assumption** (dash fix): writes hit PREFETCHED rows, not actively-SERVED ones (Wolf/Y-unit
  draws >=1 scanline ahead of the fill). The C-lane write-through actually SOFTENS this (a write to the
  served row is now reflected in-place). Gate C1 hammers the served row; C2 covers immediate-scan-after-write.
  Narrow residual: a beat in the 1-2 cyc window between `wf`-pop and fence-track — covered on a MISS by the
  fence readback poll, beam-chase-rare. Watch for this if any dash survives on the cab.
- **Shared RTL discipline**: `stv_vram_ddr_top.sv` is UMK3-cab-proven — never edit without the gate green
  (fail-before/pass-after + mutation pair + UMK3 no-regression). MAME can't show the dash class (instant-
  commit DDR model); the boot sim doesn't instantiate the DDR scanout — the real-module gate is the only
  oracle. Measure before building (DESIGN-RULES.md §3/§5/§6).

---

## 6. Build / run reference
- **Completed 2C build (future rebuilds still require asking first):** `quartus/build_hw.sh
  "RAMPAGE_WT=1,USE_DDR3_GFX=1,USE_DDR3_VRAM=1" Arcade-RampageWT-2C` → RBF at
  `releases/Arcade-RampageWT-2C.rbf`, paired with `releases/Rampage World Tour.mra`.
- **Diag builds:** `+define+DIAG_GEOM` (grid ruler), `+define+DIAG_BOOT` (live CPU PC overlay).
- **Sims (iverilog, no license):** the `sim/run_*.sh` listed in §3. Boot smoke uses ModelSim-ASE
  (`sim/run_ase_rwt_boot.sh`).
- **Key files:** `rtl/tms34010/rtl/{core,io}/*` (CRTC fix), `Arcade-SmashTV.sv` (OSD + overlay hooks),
  `rtl/sdram/stv_vram_ddr_top.sv` (dash fix), `rtl/yunit/yunit_scanline.sv` (scanout consumer, NOT edited).
