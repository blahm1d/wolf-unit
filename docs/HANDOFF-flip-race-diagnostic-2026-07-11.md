# HANDOFF — UMK3 cab-bug root-cause hunt + flip-race diagnostic (2026-07-11, late)

New-instance entry point. This session was long; read this top-to-bottom. Everything is on `main`,
**uncommitted** (§7). The durable index is `MEMORY.md`; the deepest project state is the
`project_umk3_core.md` memory file (top entries are newest).

---

## -1. RESOLUTION (2026-07-11, later) — v3 read → Candidate B → fix built, CAB PENDING

**v3 flashed. ROW read (photo, correctly-wired v3 — confirmed: v3 rbf built 20:20, timing −0.42/−0.52ns,
0 err; v2 was mis-wired and pre-dates the 20:01 wiring fix so it is NOT this photo):**
- row1 `00000229` → raced=**0**, 553 flips (game never flips while busy)
- row2 `00000002` → busy_ever=**1** (blit_busy pulses), blit_busy_now=0, raced=0
- row3 `1128…`   → busy_total **≫0** (free-running, nonzero)
- row4 `FF805D60` → live CPU PC, running

**→ NOT stuck-low. CANDIDATE B: POSTED-WRITE.** Mechanically confirmed at RTL: `stv_vram_ddr_agent`
ST_WR/ST_WRB clears `tst_busy` on `ddram_we && !ddram_busy` = the bridge ACCEPTING the beat, NOT it
LANDING in DRAM. The `DDRAM_*` (HPS f2h_sdram) bus has **NO write-response** (BUSY/RD/WE/DOUT/DOUT_READY
only) → "landed" is unobservable → busy must be HELD across the posted-write drain. Title works
(single-buffer, writes long-committed before scanout); select/fight break (double-buffer flips right
after the last accept) — the exact accept-vs-land discriminator.

**FIX (implemented, sim-clean, building): posted-write settle-hold on `wr_busy`.**
`rtl/sdram/stv_vram_ddr_top.sv:292` — added `PW_SETTLE=2048` (~21µs @ 96MHz) countdown; `wr_busy =
c_busy || (pw_cnt!=0)` holds the blit-done handshake `PW_SETTLE` cycles after the write path goes idle
so posted writes drain to DRAM before the game flips DPYSTRT. `c_busy` (internal CPU-lane arb gate,
line ~510) intentionally NOT extended. Chosen over a read-back fence = **ordering-robust** (waits for
physical drain, independent of bridge RAW ordering, which the bug proves is not strict) + zero arb-seam
risk + single-localparam tuning knob. Regression: `tb_wolf_replay_contend` (real frame-200 cab-corrupt
graveyard-pan blits through REAL wolf_dma+stv_vram_ddr_top+gfx+arb) = **PASS entry-exact 524288** (data
+ handshake safe; no deadlock). Sim can't PROVE the fix (bare DDR3 model lands writes instantly).

**NEXT: flash `releases/Arcade-UMK3_pwsettle.rbf` (normal playable, NO overlay). LOOK: select screen
characters present? fights draw complete backgrounds+players?** If still incomplete: bump `PW_SETTLE`
(contention may exceed 21µs) — it's a one-line rebuild; if a bigger hold does nothing, the mechanism is
NOT drain-latency and re-open (but the diagnostic strongly says B). If fixed: commit + fold.

## 0. TL;DR — the one thing that matters (SUPERSEDED by §-1 above)

**The UMK3 blit ENGINE is PROVEN CORRECT (bit-exact vs MAME). The cab bug ("no players / empty
select / incomplete backgrounds") is HW-PATH, downstream of the blit. A cab diagnostic (`DIAG_FLIP`)
is narrowing it to one of two specific root causes. As of this handoff, build v3 is finishing.**

The flip-race diagnostic already established (rock-solid across 3 builds): **`raced = 0`** — the game
NEVER flips DPYSTRT while `blit_busy` is high. The OPEN question that v3 finally puts on screen:
**does `blit_busy` ever pulse at all?**
- **row3 = `00000000`** → `blit_busy` STUCK LOW → the game's DMACTRL bit15 never asserts → it never
  waits for the blitter → flips before commit → empty. **Root cause candidate A** (small fix: a dead
  busy/reset path in the DDR3 build; also explains why the earlier handshake build did nothing).
- **row3 nonzero** → `blit_busy` pulses → the GREEN is real → **candidate B: posted-write** (game waits,
  but the commit "done" fires when the DDR3 bridge ACCEPTS the write, not when it LANDS in DRAM).

**FLASH `releases/Arcade-UMK3_flipdiag_v3.rbf` (confirm it built first) and read ROW 3.** No input
needed — the attract demo double-buffers on its own. row1=`{raced,total}`, row2=busy flags
(bit0=busy-now, bit1=busy-ever, bit2=raced), row3=`busy_total` (free-running blit_busy-high cycles).

---

## 1. The investigation arc (how we got here — don't re-tread)

Symptom on the cab: fights draw with no characters, character-select shows empty rectangles, stage
backgrounds incomplete. Earlier session chased throughput (burst-drain FIFO) then a blit-done
handshake — BOTH cab-flashed, BOTH failed. This session the user redirected twice, correctly:

1. **"Audit the registers / research all draw modes."** Built a comprehensive per-scene DMA
   feature-coverage survey (`mame-gospel/trace/survey.lua`). Found real coverage gaps: the test stims
   only ever exercised `{mode 2/8/C, bpp 2/4/5/6, xflip, pre/post, color}` — NEVER scale, yflip,
   lrsplit, lrskip, bpp7/8. **Critical measurement lesson: a MAME `install_write_tap` not stored in a
   live var gets GC'd mid-run** → truncated captures gave a false "0 scaled" that derailed me for 2
   cycles. Store it (`dmatap = sp:install_write_tap(...)`). See memory `lessons_mame_tap_gc`.

2. **The reproducers — THE decisive result.** Captured the ACTUAL failing blits from MAME and replayed
   them through `wolf_dma` with real 32MB gfx, diffing vs MAME's pre/post VRAM:
   - select portrait `mode2 bpp7 lrsplit lrskip=0x0102` 48×52 → **PASS 2340/2340 bit-exact**
   - VS scaled `mode2 bpp6 SCALEX=SCALEY=0x0400` (4× minify) → **PASS 1152/1152 bit-exact**
   → **The blit engine handles the untested paths CORRECTLY. Coverage gaps were real but NOT the bug.**
   Harness (reusable, §3): `capture_lrsplit.lua` / `capture_vs.lua` → `gen_scaled_stim.py` →
   `tb_wolf_dma_ddr3_realgfx` → `diff_scaled.py` (renders a MAME|DUT|mismatch PNG).

3. **Sim-dig eliminated the scanout too.** MAME-diffed the 34010 video regs on select/vs/fight
   (`capture_vregs.lua` → `vregs.txt`): DPYSTRT double-buffer toggles EFFC/FFFC → base_row 256/0,
   **tracked correctly** by the DUT (`wolf_top.sv:334`); DPYTAP constant → `COL_TAP=56` correct; and
   `wolf_dma.sv:173` proves DMACTRL bit15 read = commit-gated `busy_r`. So the RTL is correct as far
   as sim proves. Title renders on cab = scanout pixel path proven.

4. **Conclusion → HW-path.** Bug is the real f2h bridge's posted-write timing vs the double-buffer
   flip. Title = single-buffer (works); select/fight = double-buffer (break) — the discriminator.
   Built `DIAG_FLIP` to measure it on silicon.

---

## 2. The flip-race diagnostic (`DIAG_FLIP`) — current active thread

**What it measures** (`rtl/wolf/wolf_top.sv`, in the `ifdef DIAG_FLIP` block near the derail capture):
samples `blit_busy` (commit-gated `busy_r`) at each DPYSTRT flip. Overrides the DIAG_BOOT overlay's
`dbg_derailed`/`dbg_culprit_pc`/`dbg_culprit_instr`/`dbg_derail_pc`. Reuses the overlay verbatim.

**Overlay read-off (attract demo, NO input):**
- status bar: RED = a flip caught blit_busy high (race) / GREEN = none
- row1 `dbg_culprit_pc` = `{raced_flips[31:16], total_flips[15:0]}`
- row2 `dbg_culprit_instr` = `{13'd0, raced_sticky, busy_ever, blit_busy_now}` → `0000`=never busy, `0002`+=pulses
- row3 `dbg_derail_pc` = `busy_total` (free-running blit_busy-high cycle count; **`00000000` = STUCK LOW**)

**BUILD RECIPE (three gotchas cost cab flashes — get all three right):**
```
SV2V_EXTRA="-DUSE_DDR3_VRAM -DUSE_DDR3_GFX -DDIAG_BOOT -DDIAG_FLIP" \
  bash quartus/build_hw.sh "DIAG_FLIP" Arcade-UMK3_flipdiag_v3
```
1. **`Arcade-SmashTV.sv` (emu top) is QUARTUS-NATIVE, not sv2v'd** (`build_sv2v.sh:38`). So any
   `ifdef` in it needs the Quartus `--verilog_macro` = the FIRST arg to build_hw.sh, NOT just
   SV2V_EXTRA. DIAG_FLIP now auto-defines DIAG_BOOT in the emu top (mirrors DIAG_GFX), so passing
   `"DIAG_FLIP"` as the first arg engages the overlay AND the flip-race row2/3 wiring.
2. The overlay's row2/row3 are wired by scene: a new `` `elsif DIAG_FLIP `` branch
   (`Arcade-SmashTV.sv` u_diag2 instantiation) routes `.culprit_instr(dbg_culprit_instr)` +
   `.derail_pc(dbg_derail_pc)` (my busy signals). WITHOUT it, row2/3 show the download audit
   (`dbg_iol_wrs`/`dl_diag`) — that's why early flashes showed a fixed `80000000` (= dl_diag's
   reset-during-download flag), never my busy data.
3. The busy counter is now FREE-RUNNING (v2 fix); v1 gated it on the `vblank_irq` edge → ambiguous 0.
- **VERIFY before flashing:** map log must show `Elaborating entity "smashtv_diag2_overlay" ...
  u_diag2` (overlay present). Timing: seed 3 + `PLACEMENT_EFFORT_MULTIPLIER 3.0` in
  `Arcade-SmashTV.qsf:45-46` → setup ~-0.61/-0.87 (cab-safe; DON'T flash the seed-5 -1.744 variant —
  gfx3 died at -1.332).

**Cab reads so far (v1/v2 — busy rows were mis-wired, ignore their row2/3):** status GREEN, row1
raced=0 (e.g. `000004A0` = raced 0, total 1184), PC progressing FFBA→FF8/FF9/FFE05AC0. So `raced=0`
is trustworthy; only the busy pulse is unconfirmed until v3.

**If v3 says stuck-low (row3=0):** find why `busy_r`/`blit_busy` (wolf_dma → wolf_memsys.blit_busy →
wolf_top) never asserts in the USE_DDR3_VRAM config. In sim it works (all reproducers rely on it), so
it's a DDR3-config or reset issue on the write-commit path. **If v3 says pulses (row3>0):** it's
posted-write — make `c_busy` (`stv_vram_ddr_top`: `(cst!=C_IDLE)||(wc_mask!=0)||!wf_empty`) reflect
DRAM-LAND not bridge-ACCEPT (write-completion / read-back confirm / posted-write-latency hold).

---

## 3. The reproducer harness (reusable for ANY blit)

Proven this session; use it to reproduce/verify any blit against MAME bit-exact:
1. Capture: adapt `mame-gospel/trace/capture_lrsplit.lua` (or `capture_vs.lua`) — navigate, arm, on the
   target blit dump its 18 regs + full CPU-view VRAM pre/post to `mame-gospel/trace/scaled/`.
   **Navigation gospel:** cold boot shows `CMOS INVALID / ERRORS DETECTED — ANY BUTTON` needing a
   PLAYER button (P1 HP `:IN0 0x0010`), NOT coin/start. Warm nvram skips it. `warmup.lua` bakes a valid
   CMOS. Inputs: coin/start `:IN2 0x0001/0x0004`; P1 hp/r/l/d/u `:IN0 0x10/08/04/02/01`.
2. `python sim/gen_scaled_stim.py` → `sim/build/wolf_dma_scaled_stim.txt` (keeps the real offset for
   real gfx). 3. run `tb_wolf_dma_ddr3_realgfx` with `+STIM=... +OUT=...` (needs `sim/build/umk3_gfx.hex`;
   `python sim/make_wolf_gfx_hex.py` if missing). 4. `python sim/diff_scaled.py <out>` → text diff +
   `scaled/scaled_diff.png` (MAME|DUT|mismatch).

---

## 4. STV coordination (cross-session, "Smash TV working state" = local_7ee417dc)

STV shares `stv_vram_ddr_top.sv` + `stv_vram_ddr_agent.sv` (UMK3 is a fork). Their cab-confirmed wall
is VRAM WRITE THROUGHPUT (single-beat drain too slow → dropped sprites + reboot at correct speed).
- **Relayed the burst-drain:** commits `cbb7b8c` (agent write-burst), `f09c561` (seam fixes),
  `fe8c8ac` (write-FIFO base) + uncommitted patch `docs/burst-drain-clane.patch`. They ported Piece 1
  (agent burst) verbatim + verified; Piece 2 (deep FIFO) BLOCKED on STV's stricter coherency (A/B/C/D
  write-throughs + A↔D RMW, all timed to the immediate write) — correctly reverted.
- **Sent them the immediate burst-combiner design** (via send_message): ≤8-beat consecutive-run buffer
  fired as one burst on run-break, coherency fired ON-ADD (not on-drain) + A-forward from the run
  buffer. That's the coherency-light path that reuses their Piece 1. Timing: SCAN_MAX=8, registered
  forward. Their fbcombine/xdiff/raster gates discriminate it.
- **Also told them:** the reboot's PRIMARY fix is the HANDSHAKE (gate DMA-done + queue-count on
  `c_busy`, write immediate — coherency-safe, no FIFO); the burst-combiner is throughput on top,
  needed only if the peak-frame commit overruns the watchdog.

---

## 5. DCS sound — autopilot's lane, DON'T co-drive

`dcs-core/` — decode PROVEN (77/77 tracks effectively bit-exact); synth-refactor in flight (big
uncommitted diff owned by autopilot). Currently muted in the UMK3 core. Coordinate before touching
`adsp2105.sv`. See memory `project_umk3_dcs`.

---

## 6. Immediate next steps (priority)

1. **Confirm v3 built** (`releases/Arcade-UMK3_flipdiag_v3.rbf`, 0 errors, map log shows u_diag2,
   setup ~-0.6/-0.87). **Flash it, read ROW 3.** That's the decisive measurement — stuck-low vs
   posted-write, two different small fixes (§2).
2. Based on row3: fix the busy-signal-stuck-low (dead reset/commit path in DDR3 config) OR the
   posted-write commit signal. Then a normal (non-DIAG) build + cab test for real rendering.
3. STV: respond if they ask for burst-combiner fire/stall handshake detail.

## 7. Repo state — ALL uncommitted (`main`)

Modified: `Arcade-SmashTV.qsf` (seed3+effort3+DIAG_FLIP overlay wiring), `Arcade-SmashTV.sv`
(DIAG_FLIP branch), `rtl/wolf/wolf_top.sv` (DIAG_FLIP block), `rtl/sdram/stv_vram_ddr_top.sv`
(burst-drain, uncommitted), `wolf_dma.sv`/`wolf_mem.sv`/`wolf_memsys.sv` (wr_busy handshake), 6 sim TBs.
New (untracked): this handoff, `docs/burst-drain-clane.patch`, `docs/WIP-wfifo-burst.sv`,
`mame-gospel/trace/*.lua` (survey/capture/vregs), `sim/gen_scaled_stim.py`, `sim/diff_scaled.py`.
Nothing committed by me — commit/branch per the user's call. Note the QSF now carries seed3/effort3
+ DIAG_FLIP wiring; a normal build inherits those (harmless, but revert the DIAG_FLIP `elsif` gating is
compile-time only).

## 8. Standing doctrine reminders
MAME-first (ROM>MAME src>traces>sims>spec>agents>memory; cab=rung0). Measure don't theorize (this
session: 2 wrong hypotheses — throughput, then scaling — both killed by reproducers/measurement).
Reproduce before asserting (the reproducers proved the engine correct against my own coverage
hypothesis). Screen-as-LA, no SignalTap. Autonomous director: decide + report, don't ask for routing.
