# RESUME HANDOFF — Smash T.V. sprites + sound (live state, do not lose)

**Written mid-operation because the Fable 5 sub-agents ran out of usage credits** (the
sprite-swarm's DELTA/synthesis/verify AND the entire Phase-6 advance team died on credits;
the three sprite squads that matter finished FIRST with tested worktree fixes). Main-loop
instance (Opus) still up. This file is the "don't go FUBAR" snapshot.

Repo: `D:/deck/fpga/smash tv/Arcade-SmashTV_MiSTer` — main tree HEAD `b490e3d`.
Entry doc chain: STATUS.md → HANDOFF.md → (this file for the live frontier).

---

## WHERE WE ARE (2026-07 campaign)

- **Phase 4 COMPLETE — the game PLAYS.** Coin → credit → START → gameplay. 16 core patches
  P0001–P0016 (see rtl/tms34010/PATCHES.md). Committed.
- **Phase 5 sound — standalone coin sound WORKS and was DELIVERED** (`sim/build/smashtv_coin_sound.wav`,
  committed `b490e3d`). Real 6809 + CVSD board, MAME-faithful latch. BUT the end-to-end
  (game-driven) path is SILENT — root-caused this session (see SOUND below).
- **Sprites — "displaying but not all of them."** Sprite Team 6 swarm ran; 3 of 4 squads
  landed. Fixes sit in worktrees, NOT yet merged (see SPRITES below).

---

## SPRITES — 3 squad results (INTEGRATION QUEUE)

### BRAVO ⭐ THE REAL MISSING-SPRITE FIX (P0018) — MERGE FIRST
- **Defect:** in `rtl/yunit/yunit_dma.sv`, the `0x06000000` overrun guard was ANDed into the
  `S_WRITE` store gate, where `cur_off` has already advanced to the NEXT row's base — so a row
  whose *successor* row-base crossed the boundary had **all its writes falsely suppressed**
  (→ sprites/rows silently missing). Confirmed by MAME-spec golden diff.
- **Fix:** `S_WRITE` store gate `if (!row_overrun && pix_we)` → **`if (pix_we)`** (overrun rows
  never leave `S_ROW`, so `S_WRITE` is only reachable for legit rows). 2 hunks, behavior-only,
  FSM/ports/SDRAM pattern untouched.
- **Verification:** NEW `sim/tb_yunit_dma_matrix.sv` — **187 cases** (16 modes × {xflip} ×
  {noclip,L,R,T,B} + 27 edge cases) vs an in-TB MAME-spec golden. Pre-fix 186/187 (case 168 =
  mode 0xE9, 8 writes vs 16). **Post-fix 187/187, 9266 golden writes verified.** Existing
  tb_yunit_dma + tb_yunit_memsys still PASS.
- **Also proved:** the RTL is FAITHFUL on all 16 modes, both flips, all clip branches, offset
  math, IRQ/busy — P0018 is the *only* blitter defect.
- **Files live at:** `D:\deck\.assistant\worktrees\wf_3925f749-8eb-2\fpga\smash tv\Arcade-SmashTV_MiSTer\`
  (`rtl/yunit/yunit_dma.sv` line ~247 already shows `if (pix_we)`; `sim/tb_yunit_dma_matrix.sv`
  18KB; `sim/run.sh` has the added case line). This is a DECK-repo worktree, NOT a nested-repo
  branch — copy the two files into the main tree by hand (they're self-contained, no ROM data).

### CHARLIE — autoerase (needed for correct in-game video; stops smear)
- **Branch `squad-charlie-autoerase` @ `ac3d560`**, nested-repo worktree
  `D:\deck\.assistant\worktrees\wf_3925f749-8eb-3\smashtv-charlie`. Merge: `git merge squad-charlie-autoerase`.
- **What:** frame-paced VRAM erase engine in `yunit_mem` (new ports erase_start / erase_row0[8:0]
  / erase_lines[9:0] / erase_busy; sweeps (row0-1)..(row0+lines-1) mod 512), wired through
  `yunit_memsys`. MAME semantics (midyunit_v.cpp): CONTROL bit4 active-LOW enable (:235);
  scanline-paced, erases rowaddr-1 one line behind beam (:554), fill = erase-color from the
  autoerase src. Existing TBs unaffected (new inputs float, engine gated on erase_start===1).
- **Verified:** NEW `tb_yunit_autoerase` (3 cases, full 512×512 VRAM state) all PASS first run.
- **NOTE:** `tb_yunit_mem` shows a PRE-EXISTING fail (not CHARLIE's) — was already failing.

### ALPHA — gfx layout: PRIME SUSPECT DISPROVEN (no code fix, keep the doc/proof)
- **Branch `squad-alpha/gfxrom-layout` @ `a1f204c`**, worktree `...-1\smashtv-alpha`.
- **Verdict:** the "sparse gfx banks" theory is WRONG. MAME's 3 gfx regions
  (0x000000/0x200000/0x400000) are **three 2-bit BIT-PLANES of the same pixels**, combined by
  `init_gfxrom(6)` into a contiguous 0x800000-byte array where only 0x000000..0x17FFFF is
  nonzero. Our packed 0x180000-pixel hex + bounded-0 consumers is **byte-identical MAME layout**
  (proved: 2008 sampled pixels incl. u106-108 plane, 0 mismatches vs real zip). No layout bug.
- **Value:** `sim/test_make_gfx_hex.py` (synthetic unit test, 5 checks PASS) + corrected
  comments in make_gfx_hex.py / yunit_memsys.sv / yunit_mem.sv / yunit_dma.sv. Merge for the
  docs+test, or just cherry-pick the test file.

### DELTA (ROM forensics) — DIED ON CREDITS, never ran. Re-run if BRAVO's fix doesn't fully
resolve the missing sprites (would confirm which modes/attributes the game actually submits).

**Integration order:** BRAVO (copy 2 files) → verify with `sim/run.sh tb_yunit_dma_matrix`
(needs iverilog, no Questa) → CHARLIE merge → then the Questa gameplay re-render (tb_yunit_state
post-START frame) and diff vs MAME arena screenshot. ALPHA = docs, merge anytime.

---

## SOUND — ⚠️ CORRECTION 2026-07-05: the "timer heartbeat dies" ROOT CAUSE BELOW IS WRONG

**Disproven by measurement + MAME-diff (see memory `project_smashtv_yunit` top entry).** The
"YM heartbeat dies before 1.9s" is **NORMAL boot behavior**, not a jt51/timer bug: at cyc ~14.9M
the sound board's boot DELAY loop (`0x8112 LDX #$5FFF`, ints ON, FIRQs re-arm the YM) ends and
the **power-on SELF-TEST** begins — RAM test `0x8131` + **6× ROM checksum** (routine copied to
RAM 0x0000, `JMP >$0000`; sum loop @ROM 0x81F5), all with **interrupts MASKED for ~2s**. MAME's
YM re-arms ALSO climb to 7613 by frame 70 (1.4s) then go FLAT through 3.5s — IDENTICAL. jt51
timer, 6809 stack (no leak), and YM busy (max spin=1) are all GOLDEN-FINE. tb_snd_tick's 26.4M
window merely ended DURING the self-test. **Do NOT "fix the jt51 timer" — nothing is broken.**
The real e2e-coin issue is a boot-timing collision (coin@2s lands mid-self-test) + an unresolved
post-self-test operational state (needs the full e2e with the main CPU present, coin sent AFTER
the self-test, longer capture). New probe: `sim/tb_snd_wedge.sv`. Golden refs: scratchpad
`sound_golden.md`. The reset-split in williams_cvsd_board.vhd (committed `59a57ae`) is still
MAME-correct and should stay. The stale (incorrect) analysis follows:

## SOUND — root cause pinned, fix NOT yet made

- **Standalone coin sound WORKS** (committed). **E2E (game-driven) is SILENT.**
- **A/B PROOF (this session):** standalone board, single reset, command after **1.9s idle** →
  **DEAD SILENT** (rms flat, distinct=1). Command after 60ms idle → plays. **∴ the long idle
  ALONE kills the sound timebase — the double-reset was innocent.**
- **Mechanism:** the YM2151 timer FIRQ heartbeat (idles ~250 YM accesses/10ms) drops to ZERO
  before 1.9s; the sound engine then spins in a RAM wait-loop and never executes the latched
  command. Points at the **jt51 timer ↔ FIRQ re-arm chain** (likely one dropped tick stops it
  forever).
- **NEXT PROBE READY:** `sim/tb_snd_tick.sv` (UNCOMMITTED, staged) logs every `ym2151_irq_n`
  transition + FIRQ + YM reg accesses around the final tick. Run:
  `cd sim && SALT_LICENSE_SERVER='C:\altera\LR-175212_License.dat;C:\altera\LR-175213_License.dat' ./run_questa_snd.sh tb_snd_tick`
  → names the exact broken link (YM stops firing? FIRQ not delivered? service never re-arms?).
- **ALSO applied (uncommitted, KEEP — it's MAME-correct regardless):** the **reset split** in
  `williams_cvsd_board.vhd` — MAME `reset_write` halts ONLY the 6809+bank; YM/PIA/CVSD reset
  only at power-on. New port `reset_pon`; `reset`→6809+bank, `reset_pon`→whole board. Both TBs
  rewired (`tb_snd_board`: tie both to rst; `tb_yunit_sound`: reset=snd_reset, reset_pon=rst).
  Debug taps added: dbg_out[24]=ym_irq_n [25]=firq_n [26]=nmi_n [27]=pia_irqa.

---

## UNCOMMITTED MAIN-TREE STATE (do not lose)
```
 M rtl/sound/williams_cvsd/williams_cvsd_board.vhd   # reset split + dbg taps (KEEP)
 M sim/tb_snd_board.sv                                # reset_pon wiring + CMD_AT_MS plusarg + falling-edge
 M sim/tb_yunit_sound.sv                              # reset split + 6809 histogram diag
 M sim/render_frame.py                                # multi-dump suffix support
 ?? sim/tb_snd_tick.sv                                # the sound tick probe (run next)
```
Nothing here is committed yet — the reset split is CORRECT and should be committed with the
sound-timebase fix once tb_snd_tick names it.

---

## DEAD / NEEDS RE-RUN (Fable 5 credit exhaustion)
- **Phase-6 advance team** (emu scaffold / MRA / SDRAM plan) — 0 output, all died on credits.
  Re-launch when credits restore (workflow script saved at
  `...workflows/scripts/phase6-advance-team-wf_7fb1ede6-e5d.js`). Not blocking; Phase 6 is after
  sprites+sound.
- **DELTA forensics + sprite synthesis/verify** — died on credits (squad fixes stand on their
  own Icarus tests, so this is optional confirmation, not a blocker).

---

## IMMEDIATE NEXT ACTIONS (in order)
1. **Merge BRAVO** (copy yunit_dma.sv + tb_yunit_dma_matrix.sv + run.sh line from the -2
   worktree) → `sim/run.sh tb_yunit_dma_matrix` must show 187/187.
2. **Merge CHARLIE** autoerase branch; keep ALPHA's test/docs.
3. **Questa gameplay re-render** (tb_yunit_state, post-START frame) → diff sprite classes vs
   MAME arena (`scratchpad/mame_t42.png`). Confirm the missing arena/enemies now draw.
4. **Run `tb_snd_tick`** → name the YM-timer death → fix jt51 FIRQ re-arm → commit reset split
   + timebase fix together → re-run e2e → the game-driven coin sound should play.
5. Commit sprite fixes (P0018 + autoerase) with PATCHES.md entries; update STATUS/HANDOFF/memory.
6. (later) Re-run Phase-6 team; then Phase 6 build.

MAME golden refs: `C:\tools\mame\mame.exe` 0.280 + unidasm. Title/attract screenshots in
`scratchpad/mame_t30.png` (title) / `mame_t42.png` (arena gameplay).
