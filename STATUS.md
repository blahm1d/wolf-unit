# Arcade-UMK3_MiSTer — STATUS (entry point)

## ◆ CURRENT STATE — 2026-07-13 SILENT AUDIT (the video bug: fills render, sprites/portraits absent)
THE GAME RUNS (boot/attract/menus/backgrounds). Open bug: character-select portraits + fight
characters are ABSENT (empty cells show the correct marble bg). A full adversarial audit
(6+3 parallel agents, MAME re-captured with proven scene-identity + PNG proof, cross-checked against
real Wolf-unit ASM — NBA Hangtime + Open Ice) **REFUTED the 07-12 "written-but-lost-downstream"
conclusion.** That conclusion rested on a mislabeled measurement — see the retraction below before
trusting anything dated 07-12 in this file's git history or in memory `project_umk3_core.md`.

**★★★★★ RETRACTED (07-12): "region 5 = portrait, 0x2A0E=10,766 ≈ MAME's 13,735 ⇒ written but lost
downstream."** Both halves were measuring the wrong screen/class:
- **Region 5 is TEXT, not portraits.** A corrected MAME capture (`mame-gospel/trace/audit_sel2.lua`
  + `audit_fight.lua`, nav fixed to actually reach char-select/fight, scene-proven by
  `trace/snap_audit2/umk3/0004.png` = the real SELECT YOUR FIGHTER grid) shows real portraits are
  48×52 blits (`cmd=F042`/`8042`) sourced from **regions 2–3**, using **cmd bit6 + nonzero
  DMA_LRSKIP** — the ONLY char-select blit class with bit6 set (68/176 blits in the capture, zero
  false positives). Region 5 is the small text-glyph class (2,768 writes/frame) and **renders fine**.
- **The 13,735 "MAME reference" was captured on an attract-mode TEXT PAGE**, not char-select — the
  original nav scripts (`fbwrite_golden.lua`, `blitcount.lua`, `sel_regions.lua`, `blitcmd_golden.lua`)
  pressed START ~3.3s after boot, before coins registered, and never left attract.
- So the cab's old region-5-qualified counter (0x2A0E=10,766) was a **text-glyph write count**
  (correct in itself — see below) compared against a **wrong-scene commanded-area figure** — the
  "78%, essentially matching" claim carried no information about portraits at all.
- Additionally the build that produced 0x2A0E was never pinned: `r5write.rbf` counted `fb_we` HELD
  CYCLES (~3.3× inflated per this file's own 07-12 caveat) while the ack-gated counter shipped in a
  *different*, later build that also silently bundled the (then-uncommitted) DEFECT-A S_TRIG fix —
  so even at face value the number couldn't separate "always worked" from "the fix made it work."
- Full forensic trail + corrected reference numbers: memory `lessons_scene_identity_goldens.md`,
  `project_umk3_core.md`.

**Independently exonerated by RTL audit (unaffected by the above):** the DDR3 write-commit path
(`stv_vram_ddr_top.sv`) — every write composes to full-beat `be=FF` (the P1.5 silicon BE-drop class
is architecturally designed out on both write lanes), no drop path exists after `fb_ack` except a
core reset, FIFO pushes are `!wf_full`-gated. Scanout is independently exonerated — the write and
scan address transforms are bit-identical, no cache/coherence hole survives a frame, and **the
pristine marble texture in the empty cells mathematically rules out a palette fault** (a palette bug
remaps colors pointwise; it cannot re-synthesize marble's spatial texture from portrait-valued VRAM).
**Conclusion: do NOT chase the write-commit or scanout paths further on this evidence.**

**DEFECT A: real, fixed, but does NOT explain the symptom.** `sdram.sdc:118`'s multicycle-2 on
`regf[*]→state` licensed a genuinely 1-cycle `regf[COMMAND]→S_SETUP` capture (COMMAND written AT
the trigger; S_SETUP consumes the `skipdma_w`/`draw_none_w` cone the very next cycle) to ~20.8ns.
**Fixed + committed this session**: `wolf_dma.sv` now routes BOTH the `S_IDLE→S_TRIG→S_SETUP` path
(07-12) AND the previously-missed `S_DONE→S_TRIG→S_SETUP` retrigger path (07-13) through the wait
state, so the multicycle-2 license is honest everywhere. Full 160/160 `wolf_dma` matrix + the
portrait DDR3 bit-exact gate (2340/2340) re-confirmed green after the fix. **But the audit found
DEFECT-A does not fit the symptom**: consecutive identical portrait triggers don't toggle the
relaxed cone's inputs, and text (`cmd=C002`, identical mode-2 dispatch, same cone shape) renders
fine on the cab. Ship it as a correctness fix regardless (it's real and free) — don't expect it to
clear the portrait bug alone.

**Bit6/LRSKIP decode: exonerated by mutation-testing.** Re-verified line-exact vs
`midtunit_v.cpp:787-796` (byte order, polarity, endskip clamp, startskip walk) using the real
32MB gfx ROM, INCLUDING the current working tree with the S_TRIG fix — still 2340/2340 bit-exact.
Mutation-tested: inverting bit6 polarity zeroes the WHOLE blit (the exact "text/fills render,
portraits vanish" shape) — proving the gate discriminates — but the shipped RTL doesn't have that
mutation. **This specific fault is not present.**

**Sharpest surviving lead (from a fresh MAME fight-phase census, `audit_fight.lua`, scene-proven via
`trace/snap_fight/umk3/0009.png` = live FIGHT! round):** in-fight character sprites carry **neither**
bit6 nor LRSKIP (0/500 frames) — command-class-identical to background props that DO render. So no
DMA-register-field predicate separates "absent" from "renders" across both screens. The one surviving
correlate: both absent classes (portraits ~11.3–11.4 MiB gfx-ROM byte offset; fight characters
~12.3–12.9 MiB) source from a **lower gfx-ROM address window** than everything that renders
(≥14.06 MiB, or fills/CPU-direct writes). Untested — a plausible next lead, not a proof.

## ◆ 2026-07-13 DEEPER AUDIT — fault cornered to the SILICON-ONLY gfx-READ path (sim green, cab black)
A cross-checked 3-agent sim/static audit (prompted by an STV-session "source-data" lead) settled the
surviving leads with NUMBERS. Net: **source data, blit engine, scale, and command-decode are ALL
exonerated — the fault is in a path sim cannot model, i.e. the runtime DDR3 gfx READ on silicon.**
- **SOURCE DATA byte-EXACT → "source absent" REFUTED.** The assembled/interleaved 32MB gfx is
  byte-for-byte identical to the MAME golden across **all 4,194,304 bytes of group2 AND group3**
  (0 mismatches, +40k random interleave-transform samples). Portraits (group2, 11.31 MiB) and
  fighters (group3, 12.30 MiB) have present, nonzero, correctly-placed data — and the RENDERING
  marble (group3, 15.86 MiB) is the **same four physical chips** (u121-u118) as the absent fighters,
  proving group3 is resident + correctly addressed. The gfx ROM/interleave/MRA/hole-skip are correct.
- **BLIT ENGINE EXONERATED.** portrait + fighter + marble all render **bit-exact** through the composed
  RTL gate (`tb_wolf_dma_ddr3_realgfx`) against the real 32MB gfx (2340/3545/9452 writes, 0 mismatch).
  The engine correctly renders the very fighter that is absent on the cab.
- **SCALE REFUTED.** Every captured blit (absent AND present) is UNSCALED (xstep=ystep=0x100,
  2163/2163). The −0.65ns worst timing path (`ix→Mult3`, the scale multiply) is a functional
  FALSE-PATH for unscaled blits (the o_r mux selects the plain-add leg) — it cannot cause the symptom.
  (It IS a real latent risk for SCALED/zoom blits — fatalities/finishers — see the `sdram.sdc` §DMA
  timing-debt note; deferred, symptom-irrelevant. The `sdram.sdc:90/92` er_row empty-collection
  warnings are EXPECTED — autoerase is disabled by design, not a bug.)
- **COMMAND-DECODE REFUTED as a unified cause.** Fighter is command-IDENTICAL to the rendering marble
  (bpp6, bit7-skip, bit6=0, LRSKIP=0, unscaled) — differing ONLY in source SAG.
→ **CONCLUSION: classic "sim green, cab black" (doctrine §6). Data resident + engine correct + write/
  scanout exonerated, yet sprites absent ⇒ the fault is the real silicon DDR3 gfx-READ path**
  (wolf_gfx_ddr_top read side + line cache + wolf_ddr3_arb) returning wrong/zero bytes for the absent
  SAG windows under real timing/contention — the ONE gfx-specific path the idealized sim DDR3 model
  does not reproduce. **`Arcade-UMK3_portrait6b.rbf` is the built, decisive discriminator**: portraits
  are mode-2 (write-nonzero) → if the blit reads zero gfx on silicon it writes NOTHING → row1
  (portrait_nz_total) stays ~0 ⇒ CONFIRMS silicon gfx-read fault; row1 climbs ⇒ written-but-lost
  (would re-open the exonerated write/scanout). **NEXT after that read: a gfx-source-READ diagnostic**
  — `wolf_gfx_ddr_top` already has `grp_read/grp_nz/g4_cksum` taps; re-point them at the portrait
  (group2) + fighter (group3-low) SAGs and capture the actual BYTES the blitter reads back on silicon
  vs the MAME golden at those addresses. Note the 4MB-region (`src_qaddr[24:22]`) granularity CANNOT
  separate fighter (group3-low) from marble (group3-high) — both are region 3; the read-back diag must
  capture the actual returned bytes at the specific SAG, not just the region mask.

**Corrected reference numbers for future instrumentation** (replace all 07-12 figures):
- Char-select portrait-class (bit6-qualified): **22 blits / 51,479 writes/frame** steady (not
  "8 portraits / 18,720" — that was the first 8 lines of a 68-blit dump).
- Region-5 text (char-select): 18 blits / 2,768 writes/frame — this is what the old counter measured.
- Fight, bit6-qualified: **0 writes/frame** (bit6 cannot discriminate anything in fight).
- Fight totals: ~188 blits / ~133.7k writes/frame live action.

**RECOMMENDED NEXT (not yet built):** retarget the on-cab diag to bit6 (`dbg_blit_cmd[6]`, the
verified portrait discriminator — done this session, see `wolf_top.sv`'s `cur_portrait` block) AND
add destination-address instrumentation (split accepted writes by `dbg_fb_addr[17]` buffer half +
min/max address — the counter has NEVER captured a destination address on any build to date). That
one flash would discriminate a source-fetch/address-window fault from a destination/commit fault,
which nothing flashed so far has isolated. Do NOT treat "write-commit path" as the next fix-as-test
target — it's the one thing this audit affirmatively cleared.
Fuller detail: memory `project_umk3_core.md` (top entries) + the full-tree audit entry there.

## ◆ SOURCE DOCTRINE — READ BEFORE ANY WOLF/T-UNIT WORK
UMK3 is Midway **Wolf-unit / T-unit**. MAME (`docs/mame-ref/`, `mame-gospel/midway/midtunit*`) is
BEHAVIORAL gospel (the WHAT), but **NBA Hangtime's real source** (`../nba-hangtime/SRC/*.ASM`,
`../nba-hangtime/SRC/*.EQU`, `../nba-hangtime/DOC/*.DOC`) is the SAME T-unit hardware family and is
the board/register-level ground truth MAME's C++ reconstructs FROM. **Always cross-check both before
concluding a hardware behavior** (CRTC/GSP register values, DMA/blit register semantics, memory map) —
MAME alone has already produced two wrong "fixes" this project (a porch-split guess, an assumed-zero
DPYTAP) that NBA's actual `MAIN.ASM` register-init table (`gspioinit_t`) immediately falsified/fixed.
Grep `SRC/*.ASM`/`SRC/*.EQU` for the register/constant name FIRST, not just MAME's C++ reconstruction
of it. Standing rule, not a one-off — do not wait to be reminded.

**★★★★★ CAB-CONFIRMED 2026-07-10: BOOT BLOCKER SOLVED (`f9454a0`) — program-ROM reads were
misrouted to DDR3 under `USE_DDR3_GFX`.** wolf_mem's ONE external-read port (cgfx) carries BOTH
gfx reads (→DDR3) AND program-ROM reads (→SDRAM @SDRAM_ROMB); `wolf_top` had redirected the whole
port to `wolf_gfx_ddr_top` and tied off the SDRAM cgfx port → the reset-vector fetch hit
never-loaded DDR3, read 0, and the CPU ran from ~0 into VRAM (every "endless boot era" on the
DDR3-GFX builds). Fix: `cgfx_is_rom` (region==R_ROM latched at fetch launch) exported up and used
as the wolf_top demux key (flag, NOT address — gfx bank-0 [0,0x800000) overlaps ROM). Gate:
`sim/run_wolf_mem_cgfx_isrom.sh` (mutation-discriminating; MUTATE=1 reproduces the exact bug).
**Cab proof (`Arcade-UMK3_p0021diag.rbf`): DIAG row1 = 0xFF8178E0 = MAME golden
`umk3_main_pc.ref` line 1 BIT-EXACT** (note: the "expect FFE0F5C0" comment was the STV donor's
vector); live PC executes in ROM; derail detector armed + GREEN (the old 0x013A derail has not
reappeared with P0020/P0021 in). Why sim missed it: `USE_EXT_ROM`/`USE_DDR3_GFX` auto-define only
under `SYNTHESIS`; the boot smoke served ROM from the internal array (doctrine §6). Overlay
footnote: under DIAG_BOOT rows 2/3 are download-audit taps (read 0/80000000 on cab — vestigial),
NOT derail data. NEXT: normal `Arcade-UMK3_p0021.rbf` (same SV2V_EXTRA, no macro) → does boot
reach self-test/attract on real video? Open flag: LED8 vblank-activity red at the captured stage.

**★★★ CAB-CONFIRMED 2026-07-09: `Arcade-UMK3_coltap.rbf` — screen now centered, right-edge text
clipping CLEARED.** Both the DDR3-VRAM forwarding fix ("RAM CHIPS BAD" → boot reaches CMOS/dipswitch/
serial screens) and the `COL_TAP=56` DPYTAP fix (NBA `MAIN.ASM:1150`) are cab-proven. Boot now reaches
a correctly-framed game/config screen. NEXT: continue past this screen (attract/gameplay) — likely
needs the GFX pipeline (in progress, see below) since sprites/tiles haven't been wired in yet.

**★★★★ 2026-07-09 GFX DDR3 read path DESIGNED + BUILT + proven at 3 levels (sim only, not yet wired
into wolf_mem/wolf_top/MRA/hardware).** Real gfx ROM assembled (`sim/make_wolf_gfx_hex.py`, 32MB,
byte-interleaved per `midwunit.cpp` `ROM_START(umk3)`, CRC-verified + confirmed byte-exact against
MAME's live-loaded `"video"` memregion). Built a genuine pixel-level oracle (`mame-gospel/trace/
postblit_dump.lua`) that captures MAME's real VRAM before/after UMK3's actual first content blit.
**Proven bit-exact (0/120 mismatches) at all three levels:** (1) `sim/run_wolf_dma_realpixels.sh` —
the Python golden model with real gfx+real offset; (2) `sim/run_wolf_dma_realgfx_rtl.sh` — the actual
`wolf_dma.sv` RTL directly against a real-data array; (3) `sim/run_wolf_dma_ddr3_realgfx.sh` — the
FULL new hardware path: `wolf_dma` → new `rtl/sdram/wolf_gfx_ddr_top.sv` → `stv_vram_ddr_agent.sv`
(REUSED VERBATIM, no changes — it's a generic word-addressed DDR3 Avalon primitive, not VRAM-specific)
→ the same faithful `ddr3_avalon_model.sv` oracle already cab-proven on the VRAM path. GFX_DDR_BASE=
`29'h6800000` (byte 0x34000000), clear of VRAM's ~512KB footprint at 0x32000000, inside the region-3
HPS-DDR3 window. Design follows the ALREADY-DECIDED memory-partition call (gfx ROM → DDR3, cold/
read-only/burst-friendly, kept off the primary SDRAM already committed to main RAM+VRAM) and the
Night Slashers/STV precedent. First cut is deliberately simple (no cache, one DDR3 beat per byte
request) — `wolf_dma`'s own request cadence tolerates arbitrary `src_ack` latency by construction;
add caching only if a real measurement shows DDR3-starvation (ship-and-measure doctrine). Existing
DDR3-VRAM regression (P0 loopback + P1 xdiff) and the 160-case `wolf_dma` matrix both re-confirmed
unaffected. **A real, non-obvious debugging trap hit along the way (worth remembering): the RTL
initially appeared to draw NOTHING for the real blit — root cause was MY OWN STIM file using
decimal-looking offset strings ("15","12","13"...) that the TB's `%h`(hex) parser silently
misread (15→0x15&0xF=5, 12→2, 13→3), NOT an RTL bug. Caught by cycle-level signal tracing
(`dut.regf[13]` etc.), not by assuming the RTL was wrong.**
**★★★★★ 2026-07-09 (cont'd) — real player inputs wired (caught+fixed a bit-ordering bug) + the
DDR3-GFX subsystem fully designed/built/wired into `wolf_top.sv` (gated, not yet flashed).**
- **Inputs**: `Arcade-SmashTV.sv` `IN0/IN1/IN2` were hardcoded `0xFFFF` (why "ANY BUTTON TO
  CONTINUE" couldn't be dismissed). Mapped from gospel `mame-gospel/midway/midwunit.cpp
  INPUT_PORTS_START(mk3):136-215` onto `joystick_0/1` per CONF_STR's existing button list
  (`High Punch,Low Punch,Block,High Kick,Low Kick,Run,Start,Coin` → bits[11:4]+Start/Coin),
  UDLR convention matching the proven STV core. **Caught + fixed an off-by-one bit-shift in
  IN2 (Start2/Start1 landed one bit high) by hand re-verifying bit-by-bit BEFORE flashing** —
  worth the extra pass. `Arcade-UMK3_inputs2.rbf` build in flight.
- **DDR3-GFX subsystem, now fully wired into `wolf_top.sv`** (gated behind a new opt-in macro
  `USE_DDR3_GFX`, default OFF — mirrors how `USE_DDR3_VRAM` itself was introduced, so the
  cab-proven VRAM-DDR3 path and the input build are completely untouched unless opted in):
  - `rtl/sdram/wolf_gfx_ddr_top.sv` gained a boot-copy WRITE side (accumulates 8 bytes into a
    beat, one full-beat write per 8th byte; `dl_active` time-multiplexes it against the
    blit-time read side — temporally exclusive by construction). Write/read round-trip proven
    bit-exact, 4096 bytes incl. all beat-alignment edge cases (`tb_wolf_gfx_ddr_top_roundtrip`).
  - **NEW `rtl/sdram/wolf_ddr3_arb.sv`** — the framework provides only ONE physical HPS DDR3
    port; VRAM's `stv_vram_ddr_top` already uses it directly, so GFX needs a 2-way grant-held
    arbiter (VRAM priority), not its own connection. **Caught + fixed a real deadlock via sim**
    (`tb_wolf_ddr3_arb`): a naive "busy=1 whenever ungranted" design de-granted a READ the
    instant its `rd` pulse dropped — which happens the moment the request is merely ACCEPTED,
    before the data beats actually arrive — cutting off `dout_ready` mid-burst and hanging the
    agent forever. Fixed by tracking each transaction to TRUE completion (write: busy-drop
    while `we` held; read: count down `burstcnt` beats of `dout_ready`). Proven via 2-master
    contention (interleaved writes/reads, zero cross-talk).
  - **NEW `rtl/wolf/wolf_gfx_interleave.sv`** — the byte-interleave transform (linear
    `ioctl_download` MRA-stream → the 32MB gfx region's real layout), done at download time
    like this project's own precedent for the prog-ROM u54/u63 interleave. Verified against the
    already gospel-proven `umk3_gfx.hex`: 5040 checks, 0 mismatches.
  - `wolf_top.sv`: new `gfx_dl_wr/addr/data/ack/active` ports; under `USE_DDR3_GFX`, `wolf_dma`'s
    src port routes to `wolf_gfx_ddr_top` (SDRAM arbiter's SRC channel tied off) and VRAM's
    `stv_vram_ddr_top` routes through `wolf_ddr3_arb`'s "A" side instead of `DDRAM_*` directly.
    `build_sv2v.sh` + `files.qip` updated for the 2 new sv2v'd modules + 1 Quartus-native
    module. sv2v-clean with both macros (36 files, 0 errors) — not yet a full Quartus build.
  - Full regression re-confirmed clean throughout (wolf_dma 160/160, DDR3-VRAM P0+P1, all new
    gfx tests) — nothing broken by the new wiring.
**NEXT (not yet done): the boot-copy download FIFO** in `Arcade-SmashTV.sv` (mirror the SAME
file's existing proven 512-deep/HWM=256 `iol_fifo` pattern for the prog-ROM path — `ioctl_wait`
needs round-trip-latency headroom, not a 1-cycle stall, per that code's own hard-won comment),
wired through `ioctl_index==1` → `wolf_gfx_interleave` → the FIFO → `wolf_top`'s new `gfx_dl_*`
ports, **+ MRA `<rom index="1">` entries** (20 gfx chips, order = `sim/
make_wolf_gfx_linear_hex.py`'s `CHIPS` list) **+ a full `USE_DDR3_GFX` Quartus build + cab
flash.**

**★★★★★★ 2026-07-09 NBA-SOURCE AUDIT ("shake the work") — found + fixed a real DSW default bug
that likely explains "ERRORS DETECTED"; identified a real (separate, lower-priority) `cgfx`
gap for later.** Per the standing doctrine (STATUS.md top), cross-checked this session's work
against NBA Hangtime's actual disassembled source, not just MAME's C++ reconstruction:
- **Active-low input convention independently CONFIRMED** (not just MAME-asserted): NBA's own
  switch-read code does `move *a2,a0` then `not a0` — the exact active-low→active-high
  inversion I assumed, from real disassembled source, not just `IP_ACTIVE_LOW` tags.
- **Blitter gfx addressing confirmed gfxbank-INDEPENDENT** (so `wolf_dma`'s DDR3 wiring needs
  no gfxbank handling): MAME's `dma_w` gfxoffset computation never references
  `m_gfxbank_offset` — that only applies to the SEPARATE CPU-direct gfx-window read path.
- **★ Found: DSW default bug.** `dsw=16'hFFFF` (blanket) matched most DIP fields by
  coincidence but got **"Powerup Test" (bit9) wrong — real MAME default is OFF, blanket-FFFF
  forced it ON.** NBA's `DIAG.ASM` (~1690-1725) shows this DIP gates a boot-time gfx-ROM
  CHECKSUM self-test (`PROMCHIPS`/`IROMCHIPS_8MEG` via `ROMCHECK`, bank-switched through
  `SYSCTRL`) that sits DIRECTLY BESIDE the `SRAMCHIPS` test this core already passes on the
  cab — i.e. this is part of NORMAL POST, not a hidden test-menu-only routine. With Powerup
  Test wrongly forced on, the CPU would checksum gfx ROM that's never been loaded by any
  build — plausibly THE cause of "ERRORS DETECTED." **Fixed: `dsw` now the gospel-exact OR of
  each DIP field's real MAME default = `16'hD47D`** (was `16'hFFFF`), cited per-field in the
  source comment. NOT yet cab-confirmed as the fix — well-grounded hypothesis, needs the next
  flash to verify (measure, don't just trust the reasoning).
**★★★★★★★★ 2026-07-09 CAB-CONFIRMED: `Arcade-UMK3_inputs3.rbf` (corrected IN2 + DSW=0xD47D)
runs PAST "ANY BUTTON" and through a sound-debug screen — new milestone.** User: "this is from
the 5:40pm build" (matches `Arcade-UMK3_inputs3.rbf`'s build timestamp) — cab shows the game's
UI chrome (blue bars, likely menu/attract layout) rendering via flat-color blitter fills, with
a blank/hollow center where sprite/logo graphics would be. **Exactly the expected state**: this
build never loads gfx ROM (`USE_DDR3_GFX` not enabled), so anything needing real gfx data (vs a
constant-color fill) is correctly absent. Confirms the boot chain (RAM/DDR3 → video → CMOS/DSW →
inputs → into game/attract logic) is now solid all the way through. The `gfx1` build (first-ever
`USE_DDR3_GFX` build) should fill in the missing graphics.

**★★★★★★★ 2026-07-09 (cont'd) — the boot-copy download FIFO + MRA gfx entries are IN**
(mirrors the proven prog-ROM `iol_fifo` exactly: 512-deep/HWM=256, `sdram_por`-reset — fixed
one real bug in my own new code before it shipped: I'd initially reset on raw `~locked`
instead of `sdram_por`, the exact async-CDC hazard P0022 exists to prevent; the pre-existing
`dl_ytwr_cnt` diagnostic counter tolerates that, a real download data path does not).
`Arcade-SmashTV.sv`: `gfx_download = ioctl_download & (ioctl_index==1)` → `wolf_gfx_interleave`
→ FIFO → `wolf_top`'s `gfx_dl_*` ports; `combined_ioctl_wait = yt_ioctl_wait | gfxdl_wait` now
feeds `hps_io` (was just `yt_ioctl_wait`, prog-ROM only). MRA `<rom index="1">` added: 20 gfx
chips, RAW linear order (not pre-interleaved — the core does that at download time, matching
the project's own prog-ROM-interleave precedent), CRCs from gospel `ROM_START(umk3)`. **NOT
yet built or flashed** — the wiring is inert/harmless in any build without `-DUSE_DDR3_GFX`
(confirmed structurally: `gfxdl_wait` ties into an OR so it's always 0 when the FIFO never
receives index=1 traffic; `gfx_dl_active` just never matters since `wolf_top`'s `else` branch
ties `gfx_dl_ack=0` regardless). **NEXT: a build WITH `-DUSE_DDR3_GFX` — first real end-to-end
test of the whole pipeline — then cab flash.**
- **Found (separate, real, lower-priority): the CPU-direct gfx-window read path (`cgfx`,
  `wolf_mem.sv`'s `cpu_gfx_rd/raddr/rdata/rack`, used for exactly this ROM-checksum self-test
  and possibly other CPU-side gfx access) is a DIFFERENT SDRAM-arbiter channel from the
  blitter's `src_*` port and was NOT touched by this session's `USE_DDR3_GFX` wiring — it
  still points at the old, undersized (`GFX_BYTES=0x180000`), never-loaded SDRAM gfx region.**
  Even after the DDR3-GFX pipeline is fully wired for the BLITTER (sprite rendering), this
  CPU-direct path would still return wrong/incomplete data if anything (game code, or a
  DIP-gated test-menu re-run of this same checksum) exercises it. Needs its own arbitration
  (a requester ABOVE `wolf_gfx_ddr_top`'s read side, shared with the blitter — CPU-direct
  checksum access and blit-time rendering are not obviously temporally exclusive the way
  boot-download and blitting are) — scoped but not started. Lower priority than the FIFO/MRA
  work above since the DSW fix should clear the IMMEDIATE POST-blocking symptom; this matters
  once real sprites need to render AND something exercises the CPU-direct path.

**★★★★★★★★★ 2026-07-09 (cont'd) — final pre-flash audit while `gfx1` builds: `cgfx` gap
DOWNGRADED (evidence, not guess); one arbiter fairness risk flagged (watch, not fixed).**
While the first `-DUSE_DDR3_GFX` Quartus build ran, re-audited the new wiring fresh (reset
discipline, MRA-vs-interleave chip ordering) and extended the `cgfx` investigation into NBA's
**real gameplay code**, not just `DIAG.ASM`:
- **`cgfx`/CPU-direct-gfx-window priority confirmed LOW with real evidence.** Grepped every
  `../nba-hangtime/BACKUP/CODE113L/*.ASM` file that references `SYSCTRL` (the gfxbank-select
  register). `MAIN.ASM`/`NDSP1.ASM`/`UTIL.ASM`'s active writes all manipulate OTHER SYSCTRL
  bits (watchdog-clear bit 0x2000, init flags, 7-seg LED) and explicitly PRESERVE bits[15:8]
  (`srl 8,a0 / sll 8,a0` before OR-ing in a low-byte-only value) rather than setting a new
  gfxbank — none of them bank-switch. `UNZIP.ASM`'s two `SYSCTRL` writes are commented-out
  dead code. Only `DIAG.ASM` actively sets the gfxbank bits. Combined with MAME's
  `midwunit_gfxrom_r` mapping (`midwunit.cpp:125`) having no other caller in the driver:
  **the CPU-direct gfx path is diagnostic/self-test-only, not exercised by normal
  attract/gameplay.** The `cgfx` gap stays open but is now confirmed low-risk for the
  sprites-render milestone, not just assumed so — fix it only if/when a cab symptom
  (garbled self-test screen, DIP-gated re-run of the checksum) actually points at it.
- **Flagged (not fixed): possible `wolf_ddr3_arb` fairness starvation of the GFX side.**
  The arbiter (`rtl/sdram/wolf_ddr3_arb.sv`) re-samples `a_req`/`b_req` only from `G_NONE`;
  if VRAM (A, priority) re-asserts a request in the SAME cycle its grant releases, GFX (B)
  never gets sampled and could stall indefinitely. Correctness is safe either way (GFX just
  waits, no corruption), and VRAM's own read cadence is row-burst/cached (not literally
  zero-gap) plus hblank/vblank give GFX real windows every line and every frame — so this is
  very likely fine, but unproven. **Watch for it as a specific failure signature**: blits that
  start but never finish (a sprite region that stays blank indefinitely while everything else
  renders), especially during dense on-screen action. If seen, the fix is a small "B waited N
  cycles → force-yield" counter in the arbiter, not a redesign.
- Re-verified `wolf_gfx_ddr_top.sv`'s reset discipline (agent instance takes `sdram_por` only,
  no `rst` mixed in — the exact P0022 pattern) and the MRA `<rom index="1">` part order against
  `sim/make_wolf_gfx_linear_hex.py`'s `CHIPS` list byte-for-byte — both still consistent, no new
  bugs found.

**★★★★★★★★★★ 2026-07-09 `Arcade-UMK3_gfx1.rbf` BUILT — first-ever full `USE_DDR3_GFX` elaboration,
0 errors, timing checked (not just skimmed).** `quartus_map`/`fit`/`sta`/`asm` all "successful, 0
errors" (189/30/24/0 warnings); removal slack +0.224, min-pulse-width slack +0.520 (both positive,
though removal margin dipped from +0.366 on the prior inputs3 build — expected, more logic added).
**Went past the build script's own narrow summary this time and read the FULL STA setup/Fmax
tables** (the script only greps removal/pulse-width, which can miss a real setup shortfall):
main clock (`emu|pll|...divclk`, target 96.0 MHz) Fmax comes in at **89.44 MHz (slow/100C) / 85.94
MHz (slow/-40C)** — a genuine ~7-10% worst-corner setup shortfall, not a rounding artifact. Traced
it before flashing rather than assuming it's fine: cross-referenced the fitter's physical-synthesis
"Timing optimization" log (1555 total node touches across the whole design) against which modules
they land in. **Overwhelmingly pre-existing donor debt, not this session's new code**: >1000 touches
are inside `tms34010_core` (the CPU — this project's own 16-patch history already establishes it as
the design's known timing hot spot) + 153 in `ascal` (MiSTer's stock video scaler); my 3 new modules
(`wolf_ddr3_arb`/`wolf_gfx_ddr_top`/`wolf_gfx_interleave`) account for **2 of 1555** (both in
`wolf_ddr3_arb`'s `beats_left` counter — noted as a possible small future tightening, not worth a
rebuild cycle for this size of contribution). Matches this project's own established STV precedent
("timing clean, pre-existing fails are elsewhere, 0 in new DDR3 logic"). **Verdict: ready to flash**
— the shortfall is real but attributable to already-shipped, already-cab-running CPU/scaler logic,
not a new risk from tonight's work.

**★★★★★★★★★★★ 2026-07-09 CAB REPORT ON `gfx1` ("same bad rom chips screen, same blue and
black gradient — no sprites") → ROOT-CAUSED to THREE REAL BUGS + one logistics gap; full
gfx-path REWORK executed (uncommitted), verification workflow in flight.** The cab report
forked the diagnosis exactly as instrumentation should:
- **Bug A (P0022-class, reintroduced by me):** `wolf_gfx_ddr_top`'s boot-copy write FSM was
  reset by `rst` = `core_rst`, and `core_rst = rst | ~sdram_ready | ioctl_download | ~unp_done`
  — HIGH during the ENTIRE download by construction → write path frozen for exactly the
  window it exists to serve. I had put the DDR3 *agent* on `sdram_por` but left the write
  FSM on core reset. The canonical P0022 failure class, caught on the cab not in sim because
  (again) no TB held reset high across a download.
- **Bug B (the fatal one even if A were fixed):** the emu top's `gfx_dl_active_r` phase
  latch dropped the moment `sdram_por` deasserted — in the idle gap BEFORE the HPS sends a
  single byte (`!ioctl_download && gfxdl_empty` true right away) → write side gated off
  before data ever arrived.
- **Bug C (found by inspection while designing the e2e TB — never reached hardware):** the
  write side's 8-byte beat ACCUMULATOR assumed the download fills each DDR3 beat densely
  0..7, but the interleave transform emits STRIDE-4 dest addresses (dest = base + off*4 +
  lane) → `addr[2:0]==7` never fires for lanes 0-2 → ~75% of the ROM silently dropped. The
  roundtrip TB passed because it pushed SEQUENTIAL addresses — a self-consistent-TB blind
  spot (doctrine §5 violation by construction).
- **The tell that exonerated the RTL on THIS flash:** with the new MRA, bugs A/B would have
  HUNG the loading bar (FIFO→HWM→`ioctl_wait` stuck forever). The user saw no hang and
  screens identical to inputs3 ⇒ ZERO index=1 bytes reached the core ⇒ almost certainly the
  OLD MRA (no gfx block) was still on the SD card. **Next flash needs BOTH the new RBF and
  the new MRA copied.**
- **"ROM CHIPS BAD" root cause confirmed as the `cgfx` gap** (the checksum reads the CPU
  gfx window, which still pointed at the never-loaded 0x180000 SDRAM stub). The earlier
  "low-priority" call was WRONG — the cab shows the checksum runs on the normal boot path
  (fresh CMOS likely forces full POST regardless of the Powerup-Test DIP).

**THE REWORK (all uncommitted, sv2v-clean both configs):**
1. `wolf_gfx_ddr_top.sv` REWRITTEN: no phase latch at all — per-TRANSACTION arbitration
   (flush > blitter-read > cgfx-read) around the single agent; write front-end + owner FSM
   on `sdram_por` (run while core_rst is high), read front-ends on `rst`; owner never
   sequences on a requester that may reset away mid-flight ([[lessons_gate_fsm_not_output]]).
   **Write path = WRITE-COMBINE + RMW FULL-BEAT (be=FF) with ~64-cycle idle-timeout flush.**
   An intermediate per-byte partial-BE design was DRAFTED AND KILLED within the hour by the
   project's own memory: **partial byte-enables on f2h_sdram1 are CAB-REFUTED — STV P1.5
   `8f49cd4` measured the bridge DROPPING per-byte BE on 1-beat writes** (it's why
   `ddr3_avalon_model` has `cfg_ignore_be` at all). The combine buffer merges the stream's
   natural same-beat pairs (bytes 2k/2k+1 of a chip → lanes L, L+4 of one beat) into ONE
   RMW each; the posted-write stale-read hazard (STV P1.6) is structurally avoided (a beat
   re-read only ≥1MB of stream / ≥1 timeout later); e2e TB runs `cfg_ignore_be=1` +
   `cfg_write_lat`=max as the PRIMARY config. New `cg_req/cg_addr[25:0]/cg_data/cg_ack`
   port + dbg counters.
2. **cgfx → DDR3:** `wolf_mem.sv` ext-fetch now applies the gospel gfxbank offset
   (`{gfxbank,23'd0} +`, midtunit_v.cpp:244-248+381, NBA DIAG.ASM IROMCHIPS1/2_8MEG is the
   consumer) under `USE_DDR3_GFX`; `gfx_raddr` widened 24→26 bits (legacy SDRAM arb takes
   [23:0], bit-identical); `wolf_top` routes cgfx to `u_gfxddr` and ties the SDRAM arb's
   cgfx channel off under `USE_DDR3_GFX`.
3. **FIFO extracted to `rtl/wolf/wolf_gfxdl_fifo.sv`** (from inline emu-top code) so the
   seam is SIMULABLE; `gfx_dl_active_r` deleted outright; emu also latches `gfx_idx_seen`
   (raw ioctl_index on non-0/254 downloads — confirms the MRA index=1 convention on-cab).
4. **DIAG_GFX overlay variant** (rides DIAG_BOOT rows 2/3): row2 = gfx bytes pushed >>10
   (full = 0x5000); row3 = {idx_seen (expect 01), byte-writes committed >>10 (= row2 when
   nothing dropped), src-read nibble, cgfx-read nibble}. One flash forks: no-data-sent vs
   FIFO-vs-DDR3 drop vs reads-dead vs BE-clobber.
**★★ VERIFICATION COMPLETE (workflow `wf_d9c61278-8a3`, 6 agents) — verifier VERDICT=FAIL
caught a REAL 4th bug; fixed + gate hardened + all green; `gfx2`/`gfx2diag` builds kicked.**
All authored gates + regressions reproduced clean (e2e mutants killed for the right
reasons; gfxbank gate 28-error mutation kill; roundtrip seq+stride-4 bit-exact; realgfx
strictly 0/120; arb/interleave-5040/dma-160/VRAM-P0+P1 green; Questa boot smoke 8000/8000;
NO oracle weakening anywhere). But the adversarial RTL read CONFIRMED (differential probe,
not theory): **(Finding 1) a TIMEOUT-SPLIT same-beat pair loses the first byte** — byte A
timeout-flushes (WFLUSH_IDLE=64), partner B's flush RMW-read lands INSIDE the bridge's
posting window (`cfg_write_lat` up to 255) → reads the pre-A beat → be=FF write-back
erases A. My header's "structurally avoided (timeout ≫ posting latency)" claim was
arithmetically FALSE (64 < 255). **(Finding 2) the shipped W5 'timeout-split' TB case
never actually split** — FIFO HWM backlog delivered the pair 2 cycles apart → one merged
flush → the gate couldn't catch Finding 1 (probe: drain-first + gap 150 FAILs w5=2, gap
400 PASSes). **FIX: 1-deep same-beat write FORWARDING in the owner FSM** (STV P1.6 exact
pattern; depth-1 provably sufficient — the bridge posts one write at a time, a second
write forces the first to commit). **Gate HARDENED:** W5 now drains the pipeline first +
uses gap 150 (inside the window), and mutant **M4 (forwarding disabled) must FAIL with
w5_tsplit>0** — verified: M4 fails with exactly 2 stale-read mismatches, real RTL PASSes
both `cfg_ignore_be` configs, roundtrip + realgfx re-green, sv2v clean. Also `DIAG_GFX`
now auto-defines `DIAG_BOOT` (emu top) so one `--verilog_macro=DIAG_GFX=1` enables the
overlay. **Builds chained in background: `Arcade-UMK3_gfx2.rbf` (flash FIRST, with the
NEW MRA) then `Arcade-UMK3_gfx2diag.rbf` (same fix + gfx-audit overlay rows: row2 =
pushes>>10 [full=0x5000]; row3 = {idx_seen[8], wbeats>>10 [=row2 when clean], src[4],
cgfx[4]} — flash if gfx2 still misbehaves; one photo forks
no-data-sent / FIFO-vs-DDR3-drop / reads-dead).**

**★★★ 2026-07-09 (night) — gfx2diag CAB SESSION = the instrument worked perfectly; gfx3
(cache) DIED ON TIMING, root-caused via STA not guesswork; pipelined fix in verification.**
- **gfx2diag cab decode (photo):** row1 00000000 (no derail), row2 0x5000 (all 20MB
  received), row3 01/5000/0/live (idx=1 CONVENTION PROVEN; all 20MB written to DDR3 with
  ZERO drops — download path CAB-PROVEN; blitter reads 0; **cgfx reads FLOWING = the ROM
  checksum grinding through DDR3 on real silicon — CPU-window read path CAB-PROVEN**),
  row4 PC≈0x00450F00 = executing from RAM (Midway self-test runs from RAM — healthy).
  srd=0 explained: diagnostics draw text via CPU VRAM writes, not blits; the blit era
  starts after the (pre-cache ~minutes-long) checksum. Cab left grinding healthily.
- **gfx3 (32B line cache) cab result: one frame of startup garble → permanent black, OSD
  alive.** NOT a logic bug: **STA setup on the main core clock regressed -0.765ns/TNS-31
  (gfx1/2, cab-tolerated) → -1.332ns/TNS-70, Fmax 85.1 vs 96MHz** — the single-cycle
  hit path (20-bit tag compare + 256-bit 32:1 byte mux + ack) crossed the line where
  room-temp silicon actually breaks. LESSON REINFORCED: the build script's summary greps
  only removal/pulse-width — **READ THE FULL SETUP SUMMARY EVERY BUILD; these cores have
  been shipping negative-slack and surviving on corner margin.**
- **Arb EXONERATED by the contention rig** (`sim/tb_wolf_ddr3_contention.sv` +
  `run_wolf_ddr3_contention.sh`, agent-built): REAL stv_vram_ddr_top + wolf_gfx_ddr_top +
  arb + faithful model, 10 frames saturating concurrent load — 0 data/protocol errors,
  scanout worst-case 283 cyc vs 6072 budget (contention adds just +37), B side 4.63M reads
  bit-exact w/ 97% cache hit rate, deadlock/cross-talk mutants killed (M1 dout_ready-gate
  mutant survives = analyzed genuinely benign). The G_NONE fairness risk did NOT
  materialize at saturating load.
- **FIX: pipelined the cache serve path** (stage1 = registered hit + byte select; stage2 =
  data+ack; fill-done delayed one state so the fresh line propagates through stage1;
  3-cycle hit turnaround, still ~10x round-trip). Full gate suite re-running; **gfx4 build
  gates on STA setup back at ≤ gfx1's -0.765/-31 band BEFORE any flash.**

## ★★★ CURRENT DIRECTIVE (2026-07-08) — BOOT DONE → HW REALIZATION (flash-first; DDR3 DEFERRED)
**Boot campaign is DONE.** Fresh-CMOS boot proven MAME-faithful byte-for-byte: the real `wolf_pic`
clears the anti-piracy handshake → FFBC0440 RETS (A0=0x1F/A1=0xA) → FFB9E110 input-poll idle → game
path. The near-blit seed proved impractical (needs device-internal state beyond the CPU regfile —
wolf_dma/video/PIC), so the byte-exact boot-PATH match + the proven blit MACHINERY (wolf_dma 160/160,
real blits) is SUFFICIENT proof. The next real first-frame is on the DE10. **Pivoted to HW.**

### The memory-architecture call — RESEQUENCED to flash-first (DDR3 deferred)
The VRAM→DDR3 port is fully SCOPED + verified (`DDR3-VRAM-PORT-PLAN.md`, scope `wf_72d531a0-f13`,
2026-07-08) — reuse STV's proven `9d9a6ef` impl: a 2-file copy-adapt (`wolf_vram_ddr_agent` verbatim +
`wolf_vram_ddr_top` with the 18→19-bit widen) + 1 scanout seam. TWO findings resequenced it AHEAD of a
flash:
1. **It's cheap + boot-smoke-INVISIBLE** (gated under `USE_DDR3_VRAM`/`SYNTHESIS`; the boot TB never
   compiles the DDR path → 8000/8000 safe by construction) and a **drop-in** for `vram_sdram_top` (STV
   proved the accessor interface identical). So the backend choice is a LATE, LOCALIZED swap — NOT a
   foundational decision.
2. **The emu-top / video-scanout integration DOESN'T EXIST YET** — no `wolf_top`/`wolf_video_top`;
   nothing drives `wolf_video`'s VRAM read; the top ties `DDRAM_*=0` and doesn't instantiate the wolf
   blocks (they live only in TBs). That integration is the REAL next phase and a prereq for ANY flash,
   DDR3 or not.

UMK3's genuine unknown is **"does it boot on silicon"** — the inherited ROM-plumbing (P0019/P0022),
clocking, and video-out have NEVER been validated on the UMK3 chip. Bandwidth is measured (179 MB/s peak
> single-SDRAM ceiling) with a proven fix already banked. So: **validate the real risk first** — emu-top
+ a diag flash on the simple SDRAM/BRAM VRAM path — **then drop in the banked DDR3 port when the cab shows
the predicted VRAM-scanout CPU crawl** (the STV symptom UMK3 inherits). This is STV's own sequence
(flash → find crawl → apply DDR3), smoother because we already own the fix.

### NEXT PHASE — emu-top realization for a FIRST DIAG FLASH → `EMU-TOP-REALIZATION-PLAN.md`
Scoped file-by-file (`wf_5f4ccd82-73f`). Build 3 new files cloning the **FIXED** STV structure
(the tree's `Arcade-SmashTV.sv` is the OLD copy MISSING P0019/P0022 — clone the fixed STV one):
- `rtl/wolf/wolf_video_top.sv` ← clone `yunit_video_top.sv` (wire `wolf_video ↔ yunit_scanline ↔
  scan channel`; `pal_raddr` 15-bit, `disp_row0` input, 400×254 timing).
- `rtl/wolf/wolf_top.sv` ← clone `yunit_top.sv` (SIMPLER — `vram_sdram_top` already lives in
  `wolf_mem`; just route `vsd_*`/`scan_*`). Bakes in **P0019** (`cpu_ce` /4) + **P0022**
  (`sdram_por` capture-reset) verbatim.
- `Arcade-UMK3.sv` ← clone the FIXED STV `Arcade-SmashTV.sv` (PLL, `hps_io` ROM download,
  `arcade_video`, `sdram_por`, `DIAG_BOOT` overlay mux).

**Director calls (first-flash de-risking, per `EMU-TOP-REALIZATION-PLAN.md`):** GFX **deferred
entirely** (prog ROM only — the diag overlay validates CPU/ROM/clock, doesn't render; erases the
32 MB SDRAM co-fit problem + drops the arb-widen risk); `disp_row0` tied 0; DCS audio, DDR3 VRAM,
full MK inputs all deferred; `unp_done=1`. First flash = MINIMAL plumbing validator.

**Diag overlay validates on the cab:** `cpu_ce` liveness (P0019) → accepted-IOL-count>0 +
`dl_rst_during` recovered (P0022) → reset-vec hex nonzero (ROM→CPU) → live-PC advancing in ROM
(CPU executing). That covers the entire inherited plumbing never yet run on UMK3 silicon.

**Build sequence:** (1) `wolf_video_top` + scanout-seam TB [PRIMARY RISK R1] → (2) `wolf_top` + e2e
TB → (3) `Arcade-UMK3.sv` + input map + prog-ROM demux → (4) UMK3 MRA (prog only) → (5) SDC +
Quartus/timing → (6) diag flash + cab. Boot smoke 8000/8000 stays green throughout (by
construction — new files not in the boot TB SRC).

**★ PROGRESS (2026-07-08/09 overnight, cheap/direct — no agents): FULL FIRST-FLASH BRING-UP.**
- ✅ **File 1** `rtl/wolf/wolf_video_top.sv` + `sim/tb_wolf_video_seam.sv` — **Gate 2 PASS** (279 px
  bit-exact vs direct `wolf_video`; scanout seam transparent, iverilog).
- ✅ **File 2** `rtl/wolf/wolf_top.sv` — **REBASED on the CAB-PROVEN STV `yunit_top`** (NOT the stale
  UMK3 copy). Caught a would-be dead flash: the naive clone had the async `clk_cpu` CDC (P0019 hazard)
  + rst-domained capture (P0022 black-screen bug) + single-latch iol (drops ROM words). The rebase
  bakes in **P0019** (CPU on `clk`+`ce_cpu`) + **P0022** (`sdram_por` capture) + P0020 iol-FIFO +
  derail diag VERBATIM. **Merged the fork-diverged TMS34010 core**: copied STV's P0019 core/divider/
  pc/regfile/status_reg + CDC, KEPT UMK3's decode.sv (**P0017 BTST preserved**) — diff-proved the only
  divergence is P0019(core)/P0017(decode). Wolf deltas re-applied (wolf_memsys/video_top/palram AW=15,
  400×254, 15-bit pal, 32-bit src, DCS+PIC tied off, gfx unpack disabled). **FIXED a fork size bug**:
  wolf prog ROM is 0x80000 W (u54/u63) → moved `VRAMW_BASE` 0xE0000→0x140000 (donor's landed INSIDE
  the wolf ROM). **sv2v -DSYNTHESIS CLEAN** (31 files, 0 err).
- ✅ **File 3** `Arcade-SmashTV.sv` emu — adapted: `CORE_TOP=wolf_top`, `CONF_STR A.UMK3`, prog-ROM-only
  demux (u54→lo be=01 / u63→hi be=10 → SDRAM ROMW+j, matches `make_maindata_hex.py`), sound tie-off,
  inputs inactive (deferred), keeps sdram_por/DDRAM/DIAG_BOOT wiring (wolf_top has the ports post-rebase).
- ✅ **MRA** `releases/Ultimate Mortal Kombat 3.mra` — umk3 (l1.2) u54/u63 prog-only, `<rbf>Arcade-UMK3`.
- ✅ **Build infra** `quartus/build_sv2v.sh` (wolf file list) + `build_hw.sh` (pipefail hardened) +
  `build_id.v`. **Quartus DIAG_BOOT build** → `releases/Arcade-UMK3.rbf`.
- ✅ **PRE-FLASH ADVERSARIAL VERIFICATION** (5-dim workflow: rebase / demux / sdram-map / MRA / core-merge,
  each refute-or-confirm). Found + **FIXED 1 real HIGH bug**: `wolf_top:226` left the Y-unit autoerase
  sweep LIVE (`erase_start=vblank_irq`) — the SDRAM VRAM path (vram_sdram_top) has NO internal enable
  gate (only the BRAM path is gated by `autoerase=0`), so it would wipe VRAM w/ pattern rows 510/511 +
  steal SDRAM bw EVERY vblank. Now `erase_start(1'b0)`, matching all 4 wolf TBs. (32→24 src truncation:
  refuted as harmless while gfx deferred.)
- ⚠️ **STALE-SHARED-FILE SWEEP (the recurring fork trap).** The UMK3 tree carried PRE-P0019/P0022 copies
  of shared files; each surfaced + was refreshed from STV: `tms34010 core`(5)+`yunit_mem_cdc`(P0019),
  `smashtv_diag2_overlay`(full tap set), **`rtl/sdram.sdc`** (the P0019 `cpu_ce` 4:1 multicycle — WITHOUT
  it the CPU can't close at 96 MHz single-cycle; adapted `yunit_top:yunit_top`→`wolf_top:wolf_top`). LESSON:
  a silicon fix spans RTL + CDC + **SDC** + generated files — audit the WHOLE set on a fork rebase, not
  just the top. See [[project_tms34010_shared_core]].
- ✅ **Cab guide** `HANDOFF-umk3-first-flash.md`: flash steps + overlay decode. **Expected reset-vec row1 =
  `FF8178E0`** (ground truth from `umk3_maindata.hex` rom[0x7FFFE]=78E0/rom[0x7FFFF]=FF81) = ROM landed.
- 🚧 **FIT BLOCKER FOUND (the real Stage-2 issue) → RAM ARCHITECTURE DECISION PENDING.** `quartus_fit`
  failed: design needs **695/553 M10K**. Root = **the Wolf main RAM is 0x40000 W = 4 Mbit ≈ 512 M10K
  alone** (16-bit packs 512 W/M10K), + the two 32768-colour palettes (pal 64 + palram 64 + nvram 48).
  wolf_mem indexes RAM by a **range check** (`rel < RAMW`), not a mask, so it can't be trivially aliased
  smaller (the upper half — where the 34010 stack lives — goes dead). **FIRST-FLASH WORKAROUND (done):**
  made `RAM_WORDS` a synth-overridable param (`wolf_memsys`/`wolf_mem`; sim + boot-smoke stay 0x40000);
  `wolf_top` shrinks it to **0x20000** → fits (~439 M10K). **SIM-VERIFIED (measure-don't-theorize): the boot
  smoke with RAM_WORDS=0x20000 reaches the io-poll matching ALL 8000 golden :maincpu PCs (bit-identical to
  full RAM)** — the early UMK3 boot fits the reduced RAM. So the reduced-RAM flash is a FULL plumbing +
  boot-to-io-poll validation (row1 + PC cycling in FFBBExxx + GREEN), not row1-only. (`RAM_WORDS` is a
  synth-only override; sim/boot-smoke default stays 0x40000.)
- ✅ **BUILD COMPLETE → `releases/Arcade-UMK3.rbf` (3.86 MB), DIAG_BOOT.** map/fit/sta/asm all 0-error.
  **Timing: the CPU / field-engine / video-scanout / palette / ROM-download paths ALL CLOSE** (P0019
  `cpu_ce` multicycle applied). The ONLY setup violation (all 40 worst paths, ≈-90 ns) is inside
  **`wolf_dma`** — the scaling-blitter draw-loop combinational chain `ix→o_r`. The blitter is **IDLE
  during the DIAG boot (0 blits at the io-poll)** so the path never toggles → off-the-active-path (the
  STV HQ2x precedent), rbf valid for the flash. **`wolf_dma` scaler pipeline (or a verified draw-loop
  multicycle) = a GFX-PHASE task** (before the blitter is actually driven). SDC nits (harmless): unused
  `clk_cpu`/`clk_snd` PLL taps optimized away → empty clock groups; 2 derail regs + `u_phy` patterns
  unmatched (diag-only / vacuous). **REAL FIX (the
  key open architectural task): main RAM → SDRAM (Partition-C).** Non-trivial — the field-engine RAM
  read/write must become multi-cycle (SDRAM wait states, like the existing VRAM `vsd_*` path) + a RAM arb
  region; AND it adds SDRAM contention (RAM + prog-ROM + VRAM on one 16-bit bus → CPU stall risk, the
  scanout-starvation class). Needs the MEASURED bandwidth call (SDRAM vs DDR3 vs hybrid).
- ✅ **MEASURED (2026-07-09, `mame-gospel/trace/vind_ram.lua` over the attract-demo fight @9536 blits/s):
  main-RAM PEAK = ~4.3 MB/s (r 2.4 / w 1.9). TRIVIAL** → the 4 Mbit RAM is a CAPACITY problem, NOT bandwidth
  — it FITS sharing VRAM's SDRAM (108+4.3=112 < ~120 ceiling). Real tradeoff = LATENCY (uncached off-BRAM =
  ~22% SDRAM / ~38% DDR3 CPU stall @ ~2.1M acc/s; a BRAM write-back cache kills it). **USER CHOSE OPTION 1:
  main RAM → VRAM's SDRAM, no cache (ship-and-measure).** (Measurement lore: attract demo w/ warm CMOS + NO
  input injection reaches gameplay; do NOT tap io/cmos 0x018/0x014xxxxx — stalls the io-poll boot.)
- ✅ **RAM → SDRAM IMPLEMENTED + VERIFIED (Option 1).** New `rtl/wolf/ram_sdram.sv` — a plain 1:1-word
  field↔SDRAM RMW accessor (byte-exact clone of the field engine's win/merged/mask math; NO VRAM byte-lane
  fold). `wolf_mem` diverts R_RAM to it via a new `M_RSD` state + `is_sdram_ram`, **BRAM `ram[]` array
  guarded out under `USE_SDRAM_RAM` (confirmed 0 decls in the blob → the ~512 M10K freed)**; PAL/CMOS stay
  BRAM. Arb got a 5th `rsd` channel @ RAMW_BASE=0x180000 (priority below scanout). memsys/top wire it;
  RAM_WORDS restored to 0x40000, shrink hack dropped. Design was Plan-agent-mapped first (§3). **VERIFIED:
  (1) sv2v elaboration clean — full SYNTHESIS blob + isolated USE_SDRAM_RAM-only path; (2) BOOT SMOKE PASS
  with RAM in SDRAM (real 34010, LATENCY-6 sdram_model on the rsd channel) — matches ALL 8000 golden
  :maincpu PCs → ram_sdram field math correct (the §5 discriminating gate — a wrong window/mask/RMW would
  diverge); (3) REGRESSION PASS — default functional-path boot smoke still 8000/8000 (guards didn't break
  it).** `USE_SDRAM_RAM` auto-on under SYNTHESIS; off in sim (add `+define+USE_SDRAM_RAM` for the SDRAM-RAM
  boot smoke via `run_questa_wolf_boot.sh`).
- 🔨 **Quartus build RUNNING** (full 0x40000 RAM in SDRAM, DIAG_BOOT) → confirms the fit (M10K should drop
  ~512 → well under 553) + produces `releases/Arcade-UMK3.rbf`.
- NEXT: confirm the fit + timing → **cab flash** (full-RAM DIAG: row1=FF8178E0 + PC in FFBBExxx io-poll,
  now with the real RAM); then MK inputs, gfx phase, DCS phase, DDR3 VRAM. wolf_dma scaler pipeline (the
  off-path -90ns timing violation) before the blitter is driven.

---

**Ultimate Mortal Kombat 3 (Midway Wolf unit, 1995) open MiSTer core.** Forked from
the proven **Smash T.V. (Williams Y-unit)** core — same TMS34010 CPU family and a
directly-descended custom blitter/video block (Y-unit → T-unit → Wolf-unit). Kicked
off 2026-07-06. Historic: no UMK3 (Wolf-unit) core exists on MiSTer, blocked for years
precisely on the **DCS sound board**, which we are building from scratch (`rtl/dcs/` +
`../dcs-core/`).

Provenance: cloned from `smashtv-base` (`D:\deck\fpga\smash tv\Arcade-SmashTV_MiSTer`
@ `8302e68`, self-contained). All committed Smash TV work came with it. Smash TV's own
STATUS preserved at `docs/SMASHTV-STATUS-reference.md`.

## What we BORROW from Smash TV (the win)
Smash TV = Y-unit, UMK3 = Wolf-unit — same lineage, so most of the core transfers.

| block | reuse | notes |
|---|---|---|
| **`rtl/tms34010/`** (birdybro core + 16 patches) | **AS-IS** | UMK3's main CPU IS a TMS34010 @ 50 MHz. The 16 hard-won patches (ANDI/SUBI 1's-comp, PIXBLT, MMTM/MMFM mask, LINT1…) all apply. The CPU is essentially done. |
| **`rtl/sdram/`** (ctrl + `yunit_sdram_arb` + adapter) | **AS-IS / extend** | memory backbone; must scale for UMK3's far larger gfx (see FITMENT). |
| **`sys/`** (hps_io, arcade_video, audio_out, ddr_svc, osd…) | **AS-IS** | Template_MiSTer chassis. |
| top / emu wrapper (`Arcade-SmashTV.sv`) | **adapt** | ioctl ROM download, clock domains, video/audio wiring. |
| **`rtl/yunit/`** video/blitter/palette/memsys/scanline/gfx-unpack | **FORK → `rtl/wolf/`** | Wolf-unit video descends from `midtunit_video` (which `midwunit_video` inherits); same architecture, adapt memory map + palette depth + DMA regs. |
| Methodology: Questa sim, **MAME-diff method**, `PATCHES.md`, Phase-6 synth-memory | **AS-IS** | the discipline that shipped Smash TV. |

## What is NET-NEW (the hard part, already underway)
- **`rtl/dcs/` — the DCS / ADSP-2105 sound board.** Smash TV's sound is Williams
  6809+CVSD (`rtl/sound/`, kept only as the sound-integration/CDC reference). UMK3 is
  DCS — a from-scratch ADSP-2105 soft-core. **★★ F19 ACHIEVED (2026-07-07): real UMK3
  tracks decode to BIT-EXACT PCM in sim** (host command over IRQ2 → SPORT1 autobuffer →
  DCSExplorer golden WAV, tracks 046a 1920/1920 + 526c 4080/4080; Gate-1 full 2.6M PC
  match intact). The sound chip is PROVEN. **Synthesizable-refactor (D14) SCOPED + reviewed
  SOUND** (`../dcs-core/SYNTH-REFACTOR-PLAN.md`; execution model = instruction-atomic multi-
  cycle FSM, empirically confirmed cycle-accuracy is NOT needed). ✓ **Corpus sweep: 76/77
  tracks BIT-EXACT** (proof broadened 2→76; both latent nits still unreached; 0007 open).
  Next: the synth refactor. Detail in `../dcs-core/` (entry STATUS.md).
- **`rtl/wolf/` — the Wolf-unit video/memory** (fork of `rtl/yunit/`). **ALL DONE: `wolf_pkg` +
  `wolf_mem` (27/27) + `wolf_dma` (160/160) + `wolf_video`+`wolf_palram` (51/51) +
  `wolf_memsys.sv` (integrates all 4 blocks; connectivity TB PASS — blit→fb→VRAM readback via
  CPU + scan channel, dma_palette fold, blit_irq→int1, io/sound/pic/ctrl taps). ROM prep done
  (`sim/make_maindata_hex.py` → umk3 program hex; ROM_PROG_OFF=0x0; reset vec 0xFF8178E0; MAME
  maincpu PC golden). **★★ BOOT SMOKE RUNS (`sim/run_questa_wolf_boot.sh` under Questa FSE): the
  real tms34010 + wolf_memsys + umk3 ROM boot from reset vec 0xFF8178E0 and the :maincpu PC stream
  MATCHES MAME. The first "frontier" (DSJS @FF817A70) was a boot-TB PC-capture-granularity bug
  (dedup vs MAME's per-instr trace) — FIXED (`4eb0228`); boot advanced 13 → 212 matched instrs.**
  **FRONTIER @`CMP A0,A1 @FFB90080` — MEASURED + RESOLVED (NOT an RTL bug; a WARM-vs-FRESH CMOS
  oracle mismatch).** Two-sided register+read diff (additive `NOTE:` instrumentation in
  `tb_wolf_boot_memsys.sv` + MAME `mame-gospel/trace/jreq_a7.tr`): the code @FFB8FF80 is a boot
  checksum that sums BYTES read via `MOVB *A7` from a CMOS table at bit-addrs 0x014011A0..F0
  (A7 = 0x014011E0 = CMOS region, confirmed). MAME (warm nvram) reads 0x00/0x00/0x28/0xFF/0xD7 →
  A0=A1=0xFFD7 → Z=1 → JREQ@FFB902A0 taken. The DUT reads the SAME addresses (rd[13/17/20]
  addr=0x014011d0/e0/f0) and gets 0x00 → A0=0x0/A1=0xFFFF → falls through. **The CMOS decode +
  `cmos_r` read (wolf_mem.sv:335 sub-decode, :403 `nvram[rel]`) are byte-identical to MAME
  (midwunit_m.cpp:48-50 `return m_nvram[offset]`). The ONLY difference is CMOS INITIAL CONTENTS:
  the boot TB seeds nvram all-zero (wolf_mem.sv:282), MAME loaded a saved warm `nvram` file.**
  PROOF: re-running MAME with a ZEROED nvram (nvram_device::DEFAULT_ALL_0, midwunit.cpp:640) makes
  MAME ALSO produce A0=0x0/A1=0xFFFF/ST=0x20000830 @FFB90080 — byte-identical to the DUT. So the
  212-instr "frontier" is a stale ORACLE: `umk3_main_pc.ref` was captured with warm CMOS (its
  index 212 = FFB902F0 = the JREQ-TAKEN target); the DUT (fresh CMOS) correctly matches fresh-CMOS
  MAME (FFB902B0, fall-through). **Disproves the prior "wolf_mem/wolf_memsys read returns wrong
  data" hypothesis (a would-be false alarm; core/wolf RTL are correct).** NEXT (a separate task):
  either regenerate `umk3_main_pc.ref` from a FRESH-CMOS MAME run, or seed the boot-TB nvram to the
  warm pattern — then the boot advances past the checksum. No RTL fix.**

  **BOOT-BLIT MILESTONE ATTEMPT (warm-CMOS seed) — NEW FRONTIER NAMED = PIC/DCS io_r status gate,
  NOT a wolf_mem/DMA bug.** Built `sim/make_cmos_hex.py` (warm nvram → `build/umk3_cmos.hex`),
  a macro-gated `` `ifdef WOLF_CMOS_SEED `` `$readmemh` in `wolf_mem.sv:283` (OFF by default — the
  fresh-CMOS PC-diff gate `run_questa_wolf_boot.sh` still PASSES 8000/8000), and
  `sim/tb_wolf_boot_blit.sv` + `sim/run_questa_wolf_blit.sh` (drops the PC golden; taps the first
  `u_dma.trig_w` blit). **PACKING PROVEN (measured, not assumed):** `nvram.warm.bak` is 0xC000 bytes
  = 0x6000 uint16-LE byte-valued entries (all high bytes 0); CMOS word i = `{8'h00, file[2*i]}`. The
  DUT reads the seed back BYTE-EXACT (`byteidx 0x11D/E/F = 09/FF/F6`, verbatim the file) — so the
  seed + `cmos_r` path (midwunit_m.cpp:48) are correct. **RESULT: NO blit after 8M cycles;
  `max_pc=ffbbed00`.** Root-caused via two-sided diff: the warm `umk3_main_pc.ref.warm.bak` ITSELF
  spins 7498/8000 PCs in a tight loop @`FFBBEC80→ECB0→ECC0→ECD0→ED00` — disassembled (unidasm):
  `MOVE @0187FFC0h,A0 / BTST Ch,A0 / JRNE (exit) / DSJS A1`. `0187FFC0` = **io_r case 4** (ioshuffle
  `i%8`; midwunit_m.cpp:105-124) = `(picret<<12) | sound_state_r()`; the loop exits only when **bit12
  (PIC `status_r()` bit0) SETS** in response to the `MOVE A0,@1600000h` (PIC command write, =0x10 per
  cmosdisc.txt). The DUT stubs `pic_status=4'h0` + `snd_stat=0` → io_r case4 = 0x0000 forever → the
  poll never releases → the factory-init blit (which MAME issues far downstream, BLITS>0 only after
  ~60 emulated s) is never reached. **The blit is gated on the `midway_serial_pic` + DCS
  `sound_state_r` handshake, both NET-NEW integrations — NOT a wolf_mem CMOS-read, io_r-decode, or
  DMA-reg bug (all measured correct). The captured `nvram.warm.bak` (and all ~16 sibling captures)
  hold a running counter+checksum at 0x11D/0x11F, none matching the `03/FF/FC` instant in
  `cmoscheck_warm.txt`; no saved battery image reproduces MAME's live PIC/sound run-state.** NEXT (a
  separate task): integrate the PIC status/DCS `sound_state_r` so io_r case4 bit12 can set, then
  re-run `run_questa_wolf_blit.sh` — the tap will print the first blit for a decode diff vs
  `cmosdisc.txt` (CMD=C002 W=10 H=12 OFFLO=AFE6 …).

  **★ UPDATE (2026-07-07) — io-poll RELEASE PROVEN + P0017 verified + Questa runners hardened.**
  Added a PIC status stub to `sim/tb_wolf_boot_blit.sv` (`pic_status` bit0 → io_r case4 bit12).
  Measured (Questa, `run_questa_wolf_blit.sh`): PIC stub bit0 @cyc=3238 → the CPU reads io_r case4
  `A0=0x00001000` @cyc=7871 → the **io-poll RELEASES** (`max_pc ffbbed00→ffbbed10`, 18.6M PCs
  retired). This is the **P0017 discriminating gate**: the release requires `BTST Ch` to test bit12
  (P0017's TI 1's-complement bit-index); the buggy bit19 would AND `0x1000` to 0 → Z=1 → spin. The
  fresh-CMOS boot smoke CANNOT show this (A0=0x0000 there → bit12==bit19==0, fix invisible). **P0017
  independently VERIFIED this session:** static (unidasm `0x1E60`=`BTST Ch,A0`=bit12 == decode
  `~instr[9:5]&31`=12) + dynamic (this release) + no-regression (boot 8000/8000, wolf
  160/160+51/51+connectivity, DCS unchanged since `d7d4276`). **NEW FRONTIER (measure-next, NOT a
  blit yet):** boot advanced past the io-poll into the RAM test and soft-reported a readback mismatch
  `@FFBA6370` (got `0xb4`, expected `0xb6`) — a NAMED potential `wolf_mem` RAM read-back bug;
  classify via MAME-diff. Blit still not reached within 120M cycles (gated further downstream on the
  17-byte PIC serial read-back `pic_rdata`). Commits: blit gate `1a5912b`.
  **TOOLING HARDENED:** the 4 Questa runners now source `sim/questa_lock.sh` — single-instance
  nodelock serialization + orphan-vsim reap + real vsim pass/fail exit-propagation (fixes the
  orphaned-vsim-holds-the-single-license stall that wedged the dev autopilot, and the
  exit-0-on-license-failure fake-pass). Commit `0a25209`. The autopilot workflow gained a matching
  nodelock guardrail + a verifier coverage-check (a gate that passes without discriminating the
  change = PARTIAL, not CONFIRMED; deck `39189d8`).

  **★ FFBA6370 RESOLVED (2026-07-07) = ORACLE/HARNESS ARTIFACT — the THIRD frontier-artifact in a row,
  NOT a wolf_mem bug.** MAME-diff (3 blind agents + my independent re-verify): (1) **MAME NEVER executes
  FFBA6xxx** — 0 hits in a 2.65M-instr unconditional trace (io-poll FFBBEC80 = 21,566 hits for contrast;
  golden 8000-PC ref has 0 FFBA6). It is a **DIP/service-gated RAM self-test** (gate @FFBA2200 `JANE`,
  bit9 of IO word 0x0187FFA0) that real hardware skips → there is NO oracle for "expected 0xb6"; the
  harness's "expected" is self-referential (the DUT's own A6). (2) The "0xb6 vs 0xb4 = bit1 error" is a
  **BYTE-vs-HALFWORD capture artifact**: the routine writes FS1=32-bit and reads FS0=16-bit-ZEXT; the
  true iter-0 pattern is `0xB4B6` (`0x5A5A5A5A<<1|2`, ZEXT16) and `0xb6`/`0xb4` are its byte0/byte1 — the
  tap compared the two bytes of the SAME correct value. (3) The DUT reached this dead code ONLY via its
  APPROXIMATE warm-CMOS seed + PIC stub (upstream boot-gate divergence — same class as DSJS + CMP@FFB90080).
  **LATENT, recorded (unreachable): `vram_sdram.sv` S_FIN builds `vword` from 2 entries (documented
  "reads never straddle, measured", :7/66/70) → a boff=8 read truncates `0xb4b4`→`0x00b4`; only poked here
  because the dead RAM-test writes VRAM (A8=0x38 decodes R_VRAM 0x000, wolf_mem.sv:346) with a linear
  sweep — no REACHABLE path does a straddling VRAM read, so not a bug today.** **REAL NEXT STEP for the
  boot bring-up: the blit harness wandered into diagnostic code because its boot inputs/CMOS diverge from
  MAME — reaching the factory-init blit is gated on FAITHFUL boot-state (IO/DIP @0x0187FFA0 + CMOS + the
  PIC handshake matching MAME's normal-boot path past FFBA2200), the actual integration work, NOT a
  wolf_mem or 34010 bug.** Also: the RAM_TEST_FAIL tap in `tb_wolf_boot_blit.sv` has a mislabeled
  byte/halfword capture — fix or drop it if the harness is reworked to follow the normal-boot path.

## Roadmap
0. ✓ Fork Smash TV core; DCS core in progress (`../dcs-core`).
1. **Finish the DCS core** — ✓ autobuffer (2.6M) ✓ F19 ✓ synth-refactor SCOPED (D14) ✓
   **corpus sweep (76/77 bit-exact)** → execute the refactor (0007 root-cause pending). (See dcs-core.)
2. **Fork yunit → wolf video/mem** — ✓ `wolf_pkg` ✓ `wolf_mem` (27/27) ✓ `wolf_dma` (160/160)
   ✓ `wolf_video`+`wolf_palram` (51/51) ✓ **`wolf_memsys` (connectivity PASS)** → **boot smoke
   (Questa) → measure frontier → integrate (next)**.
3. **Memory architecture for UMK3's scale** — ✓ DECIDED (measured): **Partition C —
   VRAM/framebuffer → dedicated SDRAM (w/ a burst controller replacing sdram_stock);
   gfx ROM + DCS ROM → HPS DDR3.** See `ARCHITECTURE-FITMENT.md`. Open: pin the true
   running-fight peak (decides if 2×-clock is mandatory vs reserve).
4. **Integrate**: TMS34010 (as-is) + wolf video + DCS sound + memsys; new memory map.
5. **MRA + ROM loading** for the UMK3 romset (`../roms/umk3.zip`).
6. **Quartus build → timing → DE10 HW**.

## Files
    rtl/tms34010/   TMS34010 CPU (reused as-is, +16 patches)  ← the free win
    rtl/sdram/      SDRAM controller + arbiter (extend for UMK3 scale)
    rtl/yunit/      Y-unit video (FORK BASIS for rtl/wolf/)
    rtl/wolf/       Wolf-unit video (NEW — wolf_mem.sv done; WOLF_MEM_PLAN.md = fork spec)
    rtl/dcs/        DCS ADSP-2105 sound core (NEW — WIP, see ../dcs-core)
    rtl/sound/      Williams CVSD (reference only — DCS replaces it)
    sys/            MiSTer chassis (reused as-is)
    ARCHITECTURE-FITMENT.md  ← forward-looking gfx/SDRAM/bandwidth plan (READ THIS)
    docs/SMASHTV-STATUS-reference.md  ← Smash TV's STATUS (borrow reference)
