# NBA Hangtime UI/Stand-Layer Investigation Handoff

> **RESOLVED 2026-07-19 — see `HANDOFF_NBA_HANGTIME_SRT_ERASE_RESOLVED.md`.**
> Root cause: TMS34010 shift-register-transfer (SRT) page erase unimplemented.
> Fixed in commits `7d0b4c23` + `aee1671`; cabinet-confirmed on
> `releases/Arcade-NBAHangtime-SRT_ERASE.rbf`. This document is retained as
> the investigation history; its addendum (bottom) records the verification.

## Status at handoff

The graphics problem is **not solved**.

The latest cabinet image,
`releases/Arcade-NBAHangtime-BOTH_FIXES.rbf`, was built to preserve late
DMA work through Hangtime's two-write timeout cleanup. It passed the focused
MAME-derived replays, the broad DMA/video regressions, Quartus fit, and timing.
The cabinet verdict on 2026-07-19 was simply:

> did not work

Treat both targeted symptoms as visually unchanged unless the user later says
otherwise:

1. Purple basketball transition pieces remain in the UI after the transition.
2. The courtside/front-row stand layer behind the players is still missing.

This result falsifies the claim that both symptoms are caused by Hangtime's
immediate double-zero DMA stop killing unfinished FPGA rendering. Do not make
another build that merely widens, delays, or suppresses that stop.

Worktree:

- `D:\deck\fpga\umk3\_codex_sprite_diag`
- Branch: `codex/umk3-sprite-diagnosis`
- HEAD at handoff: `95d5f40f9148fd071e7aa291202327b3ce395d7c`
- The worktree is intentionally very dirty. Preserve unrelated and pre-existing
  changes. Do not reset it wholesale.

## What the user actually sees

### Hangtime

The core now boots and is largely playable. DCS announcer, effects, coin
sounds, and music work.

The large improvements already observed on the cabinet are real:

- The purple basketball can initially draw as a recognizable, correct ball.
- Gameplay, players, court, and much of the crowd/background became usable.
- The user described nearly everything else in the improved build as
  “amazing.”

The remaining repeatable faults are:

- During UI transitions, purple basketball slices are not cleanly replaced by
  the black UI panels beneath them. A panel can first be correct and then retain
  purple fragments after a later transition.
- The static startup screens before the Hangtime splash have been absent or
  obscured.
- On player select, the sprite/background behind `INSERT COIN` can be absent.
- In gameplay, the wide courtside/front-row stand strip behind the players is
  missing.

The “player reflections” discussion was a false lead caused by looking at the
N64 version. The arcade game does not have those reflected player sprites.
Concentrate on the missing arcade stand/background layer.

### Shared UMK3 pattern

UMK3 is substantially improved: biographies and select-screen idle animations
are now intact. Its remaining stage defects are similar in shape to Hangtime's
remaining defect:

- foremost/top background pieces are missing;
- some levels lose the top third of sky/cloud art;
- other levels have holes immediately above the ground plane;
- some alpha-looking areas, such as the vortex center, are still wrong.

Earlier UMK3 behavior alternated with the framebuffer/page history: Jade could
be complete the first time and incomplete on the next appearance; character
idle cycles could lose a body half on some animation passes. That makes the
shared two-page VRAM/scanout path more important than another game-specific
object-list patch.

## CPU bring-up findings

Hangtime originally gray-screened and could not reach the useful graphics path.
Two CPU-level findings were necessary to get past that, but neither explains
the remaining stand/UI fault.

### D60E was a real missing TMS34010 instruction

The first rejected instruction was:

- PC: `FF806CF0`
- opcode: `D60E`
- full instruction: `D60E 2060 0100`
- MAME disassembly:
  `MOVE @01002060h,*A14+,1`

This instruction is in Hangtime's object unlink/free-list path. It was
implemented as absolute-source to indirect-destination postincrement MOVE.
The regression `rtl/tms34010/sim/tb/tb_move_abs_m2m_post.sv` proves the
source read, destination write, field size, postincrement, and unaffected
status flags.

References:

- `rtl/tms34010/PATCHES.md`, P0025
- `rtl/tms34010/changelog.md`
- `rtl/tms34010/tasks.md`, Task 0118

Why UMK3 did not report D60E while Hangtime did: it did not execute this exact
object-management path in the earlier diagnostic sequence. The opcode fix is
necessary for Hangtime boot, not evidence for the remaining graphics failure.

### Signed SUBXY was also wrong

Original Hangtime assembly reaches:

- `FF801790: SUBXY A10,A7`
- source X: `0000`
- destination X: `FFE0` (-32)

MAME treats each packed X/Y half as signed, sets V, and takes the branch at
`FF8017F0`. The former RTL treated `FFE0` as unsigned and skipped the
off-left/clipped object-list path. The signed implementation matched more than
2,300 subsequent MAME instructions and allowed all 186 captured startup-page
DMA calls to appear in the correct order.

This was a genuine shared CPU correction. It improved object submission, but
the cabinet still retains the UI and stand-layer problems.

## Assembly and MAME facts

### Hangtime's DMA timeout

`nba-hangtime/SRC/MAIN.ASM:641-667` checks the DMA queue count and waits
approximately 6,500 iterations for progress. On timeout it writes zero to
DMACTRL twice and sets the queue marker to -1. A second wait around
`MAIN.ASM:689-698` occurs after the display flip.

MAME draws a DMA command synchronously before those stores can affect already
rendered pixels. The FPGA renderer is serialized and can still be physically
working when the same CPU stores arrive. This difference was real and worth
testing.

Measured MAME timing used in the test:

- Gameplay frame 2685 target GO cycle: `3927086566`
- Timeout: approximately `3927854156`
- Difference: approximately 767,590 cycles
- UI frame 2140 first GO cycle: `3085723827`
- UI timeout: `3087008294/3087008307`
- Difference: approximately 1,284,467 cycles
- The two zero stores are 13 MAME CPU cycles apart.

The latest RTL recognized only a narrowly qualified immediate two-zero pair:
the first zero retained literal halt behavior; the second could resume an
unfinished physical render only when the first arrived during a known busy
context. Standalone stop and double-zero semantics continued to pass.

The cabinet did not improve. Therefore this timing difference is not the
missing UI/stand-layer cause, even though the simulation demonstrated that the
old behavior could truncate a synthetic late render.

### Exact missing stand object

MAME and the assembly-derived trace identify the wide courtside/front-row
object exactly:

- command: `8002`
- source bit address: `001F509F`
- source byte address: `0003EA13`
- X: `0057` (87)
- width: `0156` (342)
- height: `0024` (36)
- palette: `0909`
- scale X/Y: `0100/0100`
- expected source accepts: 12,313 (`3019`)
- expected framebuffer accepts: 6,864 (`1AD0`)

This is an ordinary unity-scale 8-bpp `8002` draw. It is not a special
reflection, alpha, palette-bank-2, skip-row, or sorting opcode.

The same object is emitted on both framebuffer pages:

- frame 2685: Y `002F`, clip `0000..00FD`
- frame 2686: Y `012F`, clip `0100..01FD`

In MAME's final frame, 6,570 of the object's 6,864 writes remain visible after
later objects are drawn; 6,032 survivors are in the selected band behind the
players. Its final visible bounding box is X 87..428, Y 47..82 on page 0.

Useful files:

- `sim/build/nbahangt_player_backdrop_trace.txt`
- `sim/build/nbahangt_player_backdrop_ledger.txt`
- `sim/build/nbahangt_gameplay_f2685_trace.txt`
- `sim/build/nbahangt_gameplay_f2686_trace.txt`
- `sim/build/nbahangt_frame2685_behind_players.tsv`
- `sim/build/nbahangt_frame2685_backdrop_layers.png`

### Cabinet diagnostic interpretation

The backdrop overlay rows were deliberately defined as:

1. cumulative `{issued, launched}`;
2. previous-frame low-byte `{issued, launched}`;
3. `{source accepts, framebuffer accepts}` for the last matching object.

Observed examples:

- `20792079 / 00000101 / 06E403AE` meant that issued and launched stayed
  paired, but the target completed only 1,764 reads and 942 writes.
- `30191AD0` is the exact healthy acceptance ledger.
- Other changing values were snapshots of an object in progress, not alternate
  valid shapes.

All 192 MAME occurrences of source `001F509F` use the same `8002`,
342x36, palette-`0909` operation. A short ledger is a real premature
termination, not a legitimate alternate form.

However, a healthy `30191AD0` proves only that every destination pixel crossed
the DMA framebuffer acceptance boundary. It does **not** prove:

- the DDR write physically became visible;
- the correct page retained it;
- a later CPU/DDR read-modify-write did not clobber it;
- the scan cache fetched the updated row;
- scanout selected the page and columns MAME selected;
- palette lookup turned the stored index into the intended color.

The UI bug never turned the backdrop diagnostic red because that diagnostic
watches only source `001F509F`.

## What has been tried

### 1. Opcode and object-list correctness

Implemented and verified:

- D60E absolute-to-indirect postincrement MOVE;
- the later MOVB memory-to-memory form used by Hangtime;
- signed ADDXY/SUBXY packed-coordinate behavior;
- a predictive MAME run covering more than 127 million instructions and 8,844
  unique ROM PCs without another reachable illegal opcode.

Result: boot and object submission improved. The remaining UI and stand-layer
faults survived.

### 2. Command queue and DMA cadence

The DMA command path was expanded and heavily instrumented. Full traces show
issued and launched counts staying paired. A broad attempt to suppress/drain
post-interrupt stop behavior was cabinet-rejected because:

- the target stand sprite remained missing;
- text began flashing;
- general display stability regressed.

That broad behavior was removed. Do not restore it.

The later narrow two-zero compatibility behavior avoided that broad semantic
change and passed stop/resume mutations, but the latest cabinet result shows it
does not fix the target symptoms.

### 3. Skip-row and clipping hypotheses

The exact stand object is `8002` with no skip encoding, no X/Y flip, and unity
scale. The complete standalone destination-write stream matches MAME.

Signed SUBXY was a real fix for off-left software object selection, but the
remaining stand strip is not off-screen and still disappears. A generic
skip-row or left-clip theory is therefore not the leading explanation.

### 4. DDR framebuffer publication fences

Earlier `SCANFENCE` and UMK3 `Q256_SCANFIX` work addressed a reproducible
posted-write/scan-cache race:

- dirty 256-row regions were fenced;
- ordered readback was used to prove a final accepted value;
- four page regions and burst-boundary crossings were covered;
- reset-orphaned transactions were kept dirty;
- scan fills for unrelated regions were not globally blocked.

Mutations reproduced stale scan values in simulation. The cabinet improved in
other respects, but the remaining Hangtime UI/stand fault survived.

Do not simply increase the old fixed timer. If publication is revisited, it
must be tested against the exact stand pixels on both pages and the exact UI
replacement pixels, not only a generic stale-tail probe.

### 5. Graphics-source cadence and prefetch

`GFX_STREAM_DIAG` introduced:

- registered source-address timing;
- one-beat graphics cache/prefetch;
- source activity/stream hints;
- DCS arbitration that yields during critical graphics demand;
- no return to the cabinet-killing multi-beat graphics bursts.

The build was exact against the MAME write streams and timing-clean in Quartus.
On the cabinet, the basketball initially drew correctly and the game became
mostly usable, but the transition later glitched and the stand/UI layers
remained wrong.

Keep the single-beat physical DDR policy unless new evidence proves otherwise.
The stream work is useful throughput infrastructure, but it is not a complete
visual fix.

### 6. Latest timeout-pair candidate

Latest cabinet-rejected artifact:

- `releases/Arcade-NBAHangtime-BOTH_FIXES.rbf`
- matching MRA:
  `releases/Arcade-NBAHangtime-BOTH_FIXES.mra`
- size: 4,121,768 bytes
- SHA-256:
  `758BF6D7C8569BFE4052F224DAF260EE3A4C0D48B1BD361C57D0F98B67B12A82`
- macros:
  `NBA_HANGTIME=1,USE_DDR3_GFX=1,USE_DDR3_VRAM=1,DIAG_FLIP=1,DIAG_BACKDROP=1`

Verification before the cabinet test:

- gameplay frame 2685: all 212 commands, 159,094 writes, exact ordered hash
  `f1f4247166332189`;
- target object: 12,313 source accepts and 6,864 framebuffer accepts;
- UI frame 2140: all 103 commands, 171,646 writes, exact hash
  `3e5c020bd691f334`;
- command matrix: 163/163, including 50 real UMK3 commands;
- queue wrap, overflow telemetry, stop/resume, DDR source, framebuffer,
  page-flip, video matrix, DCS cadence, and one-frame DDR contention regressions
  passed;
- 471/471 recorded build inputs matched after fit;
- Quartus fitter: zero errors;
- TimeQuest: setup +3.592 ns, hold +0.112 ns, recovery +5.084 ns,
  removal +0.327 ns, minimum pulse width +1.122 ns;
- assembler: zero errors and zero warnings.

Cabinet result: did not work.

This is the important methodological lesson: the existing exact-frame tests can
prove the renderer's ordered writes while still missing the live-system failure.

## Why the existing replays are insufficient

Most successful frame tests start with a MAME-derived VRAM image, feed a DMA
trace, and compare accepted writes or final memory. They do not yet reproduce
the full live transaction history:

- CPU field writes into VRAM;
- CPU and DMA writes overlapping in time;
- alternating hidden pages;
- DPYSTRT/DPYADR changes at the exact TMS raster edge;
- scan-cache fills while A-side CPU RMW and C-side DMA writes are pending;
- palette writes concurrent with presentation;
- the exact pixels fetched by scanout after all of the above.

This matters especially for startup/UI. The startup oracle records large
CPU-written VRAM phases before DMA animation begins:

- frame 0: 74,192 CPU VRAM writes;
- frame 1: 58,968 CPU VRAM writes;
- later startup frames also contain large CPU write runs.

A DMA-only UI replay can therefore pass even if the black/static screen beneath
the basketball was populated, copied, or restored through the CPU VRAM path and
that path is wrong on hardware.

Useful startup capture:

- `sim/build/nbahangt_startup_oracle_run1/startup_oracle.txt`
- `sim/build/nbahangt_startup_oracle_run2/startup_oracle.txt`
- `sim/build/nbahangt_startup_oracle_run3/startup_oracle.txt`
- `sim/build/nbahangt_ui_restore_run3/frame2140.trace`

## Current shared RTL areas to inspect

### Page publication and scan address

`rtl/wolf/wolf_video.sv` currently:

- derives a page base from DPYADR;
- waits for render/write drain;
- publishes during blanking;
- uses a fixed `COL_TAP=56`;
- computes scan address from `base_row + visible_y`.

The source comments explicitly acknowledge a simplification: MAME's
`get_display_params` also derives a column contribution from DPYADR low bits,
roughly `((dpyadr & 0x7c) << 4)`, while the RTL currently keeps only the
fixed DPYTAP contribution. This omission has not been proven to cause the
remaining fault, but it is now a stronger suspect because:

- the symptoms can alternate with page history;
- the missing layers occupy coherent horizontal bands;
- rendering and framebuffer-acceptance counts can be exact while presentation
  is still wrong.

Do not patch the formula from memory. Obtain the real per-scanline
`rowaddr` and `coladdr` that MAME passes to
`midtunit_video_device::scanline_update`, then drive the RTL with those same
values.

Relevant files:

- `rtl/wolf/wolf_video.sv`
- `rtl/wolf/wolf_video_top.sv`
- `rtl/tms34010/rtl/io/tms34010_io_regs.sv`
- `rtl/tms34010/rtl/video/tms34010_video.sv`
- `mame-gospel/midway/midtunit_v.cpp:846-855`

### DDR VRAM A/C interaction

`rtl/sdram/stv_vram_ddr_top.sv` combines:

- A-side CPU/field/autoerase-style accesses;
- B-side scan row fills;
- C-side DMA framebuffer write combining and bursts.

It contains forwarding and lock logic for A/C same-beat hazards, a scan cache,
dirty-page publication tracking, and a four-entry scan fence. These pieces have
good synthetic mutation coverage, but not a captured live Hangtime stream with
CPU and DMA VRAM writes interleaved.

A stale CPU RMW base can overwrite DMA pixels after the DMA acceptance ledger
has already reached `30191AD0`. Conversely, a scan row can retain an old
version even though DDR is later correct. Either would escape the current
backdrop counter.

Relevant files:

- `rtl/sdram/stv_vram_ddr_top.sv`
- `rtl/sdram/stv_vram_ddr_agent.sv`
- `rtl/wolf/wolf_mem.sv`
- `rtl/wolf/wolf_memsys.sv`
- `sim/run_wolf_vram_aba_partial.sh`
- `sim/run_wolf_video_ddr_pageflip.sh`

### Autoerase is not the Wolf-unit answer

The retained Y-unit autoerase engine is intentionally inert for Wolf Unit.
MAME's Wolf scanline callback in `midtunit_v.cpp:846-855` reads the indexed
VRAM and does not call the Y-unit `autoerase_line`. Hangtime clears/restores
through explicit game writes.

Do not enable autoerase as a speculative fix. It would erase valid Wolf pages
and create a new regression.

## Recommended next investigation

Proceed in this order.

### Step 1: Capture a full live MAME presentation ledger

Extend the existing MAME capture so one relevant transition and two consecutive
gameplay frames record:

- every CPU VRAM write: bit address, size, data, and mask;
- every expanded DMA destination write;
- every palette write;
- DPYSTRT, DPYADR, DPYTAP, DPYCTL, and PSIZE changes;
- the actual `rowaddr` and `coladdr` used for every visible scanline;
- which framebuffer page is hidden, being drawn, and displayed.

Lua memory taps can capture the CPU/DMA register transactions. The actual
scanline parameters may require a small MAME instrumentation patch because the
Lua surface does not expose the callback parameters directly. Use MAME and the
original assembly as the oracle; do not infer these parameters from the current
RTL comments.

Targets:

1. UI frame immediately before the purple transition.
2. The first frame where the black UI panel should replace purple pixels.
3. Gameplay frames 2685 and 2686, containing the stand object on opposite
   pages.

### Step 2: Build a live two-page replay

Replay the complete event stream through `wolf_memsys` plus
`wolf_video_top`, starting from reset or a checkpoint before the screen is
constructed. Do not preload the final MAME VRAM image.

The test must compare:

- every retired DDR VRAM word;
- page 0 and page 1 independently;
- exact scanout palette indices for the visible 400x254 window;
- the final RGB image after palette lookup;
- the stand object's surviving pixels after later draws;
- the exact UI pixels that should replace the purple slices.

The old RTL must fail this test in the same visual region before a corrective
RTL change is credible.

### Step 3: Split the fault at the physical boundary

For the stand object, compare four checkpoints on both pages:

1. DMA accepted write.
2. C FIFO/combiner retired the beat.
3. Ordered DDR readback returns the expected 16-bit palette index.
4. Scanout fetch returns that same index on the displayed page.

Page-0 accepted destination range begins around `05F8F` and ends at
`0A5AC`; page 1 is the same geometry with the 256-row page offset. Use several
non-transparent sentinel pixels from the MAME oracle, not just the first/last
addresses.

Interpretation:

- failure at 2: DMA writer/combiner;
- correct at 2, wrong at 3: DDR publication or A/C clobber;
- correct at 3, wrong at 4: scan cache, page selection, row/column address;
- correct index at 4, wrong color: palette mirror/presentation.

### Step 4: If simulation still cannot reproduce it, make one discriminating
cabinet diagnostic

Do not add another source/write counter. Add a post-write/scan diagnostic:

- CRC or sentinel comparison for the stand rectangle on page 0;
- the same on page 1;
- active display page;
- DPYSTRT/DPYADR-derived row and column selection;
- scan-return CRC for the displayed band.

The result should answer whether the missing art exists in DDR but is not
scanned, or never survives into DDR. One hardware build that separates those
cases is worth more than another broad “likely fix.”

### Step 5: Only then change RTL

Probable branches, in order:

1. Correct live TMS row/column/page mapping if MAME's scanline parameters differ
   from the fixed-base model.
2. Fix A/C same-beat or queued-write ordering if DDR readback loses pixels.
3. Fix scan-row invalidation/forwarding if DDR is correct but scan returns stale
   data.
4. Fix palette mirroring only if the correct 15-bit index reaches scanout.
5. Audit CPU shift-register/field transfers if startup/UI replacement pixels
   never enter VRAM.

Do not start a Quartus build until the old RTL fails a target test and the
candidate passes it, or until a hardware-only diagnostic is required to locate
the physical boundary.

## What should not be repeated

- Do not claim `30191AD0` proves the object is visible.
- Do not tune queue depth again; issued and launched counts already match.
- Do not re-enable the broad DMA-stop suppression that caused flashing text.
- Do not widen graphics DDR bursts; the single-beat policy avoided prior
  cabinet lockups.
- Do not enable Y-unit autoerase on Wolf Unit.
- Do not invent a reflection or alpha hardware layer.
- Do not make a screen-specific patch for source `001F509F`; it is a useful
  probe for a shared path.
- Do not port the latest timeout-pair behavior to UMK3 as a visual fix. The
  Hangtime cabinet result rejected that explanation.
- Do not accept a replay that begins from already-correct final VRAM as proof of
  the live startup/UI path.

## Shared implication for UMK3

The most transferable finding is not the rejected timeout change. It is this:

> The game submits an ordinary background object, the renderer can produce the
> exact MAME write stream, and the cabinet can still omit the layer.

That localizes the shared remaining problem after command generation—most
likely in live VRAM construction, two-page publication, scan addressing/cache,
or palette presentation. A Hangtime reproduction that proves which boundary
loses the stand strip should be applied to UMK3's missing cloud/foremost layers
through the same shared Wolf-unit path.

The Hangtime-specific D60E CPU fix should not be treated as an UMK3 graphics
fix. Signed SUBXY and any proven scan/VRAM correction are shared candidates.

## Build discipline

- Quartus revision: `Arcade-SmashTV`
- Output database: `output_files/q256_scanfix`
- Accepted seed used by the recent builds: 4
- Never run two Quartus fits concurrently.
- The output directory contains stale and rejected artifacts. Verify timestamps
  and hashes; do not select an RBF by name alone.
- Before release, require:
  - fresh map/fit/STA/assembly reports;
  - positive setup, hold, recovery, removal, and pulse-width slack;
  - recorded input-manifest match;
  - raw/release byte equality;
  - matching MRA RBF basename.

## Short verdict

The CPU and object-list work got Hangtime into the game and fixed real missing
execution paths. The renderer can reproduce MAME's ordered pixels in isolated
tests. The final double-zero timeout candidate also completes those pixels in
simulation, but the cabinet remains wrong.

The next agent should stop changing DMA completion timing and reconstruct the
live two-page VRAM-to-scanout history, including CPU-written startup/UI content
and MAME's real per-scanline row/column parameters.

---

## ADDENDUM 2026-07-19 (post-handoff): SRT page-erase root cause identified

**Status: root cause candidate VERIFIED four ways (assembly + MAME 0.280 source +
TI 1988 User's Guide + RTL absence). Decisive dual-transcription test in build.**

This addendum corrects one conclusion above. "Autoerase is not the Wolf-unit
answer" conflated two different things:

- CORRECT and still binding: Wolf Unit does not use MAME's Y-unit *scanline*
  autoerase; do not enable the retained Y-unit autoerase engine.
- WRONG: "Hangtime clears/restores through explicit game writes" — the explicit
  writes are TMS34010 **shift-register-transfer (SRT) cycles**, and the FPGA
  core implements none of them. Autoerase-the-mechanism is irrelevant;
  autoerase-the-*function* (software page erasure via SRT) is the missing piece.

**Mechanism** (every display IRQ, `nba-hangtime/SRC/MAIN.ASM:614-735`):
DIRQ saves DPYCTL, sets `NIL|DXV|SRT|>10` (0x6810, SRT=bit11, GSP.EQU:70),
latches blank rows 510/511 via `pixt *a2,a2` (a2=510*>1000), and on flip+erase
frames runs `FILL L` (CONTROL=0x0c, PSIZE=16, DPTCH=2 rows, DYDX=[127,1]) —
127 word-writes that MAME reroutes to `from_shiftreg` (memcpy of 1024 VRAM
entries = 2 rows each) = the whole 254-row hidden page erased to index 0.
Palette entry 0 = `@IRQSKYE` (copied at MAIN.ASM:741): the erase IS the
sky/black background. Erase is ON in gameplay and nearly all UI/attract/select
screens (`dpageflip=1`; encoding at MAIN.ASM:109); OFF only in test menus,
brief page-build windows, FMV (-1). MAIN.ASM:638 is the game's only SRT site.

**Gospel**: `docs/mame-ref/34010gfx.hxx:1809-1814` (FILL's own DPYCTL bit-11
check -> `shiftreg_w`), `:223-230` (data operand discarded), `tms34010.cpp:941-947`
(PIXT/DRAV/LINE reroute), `34010ops.hxx:242-251` (PIXT_IR), `midtunit_v.cpp:330-339`
+ `midwunit.cpp:636-637` (Wolf callbacks). TI UG: SRT p114, PSIZE=16 p252,
bulk-init recipe p217-218. 34010gfx.hxx/34010ops.hxx now vendored (pristine
mame0280) in `docs/mame-ref/`.

**RTL gap (verified)**: no logic anywhere reads DPYCTL bit 11. FILL/PIXT are
unconditional plain-memory ops (`tms34010_core.sv:2933-2951`, `:1432-1478`).
The DIRQ erase executes as 127 stray COLOR1 words down column 0 (invisible,
window starts col 56) and the hidden page is NEVER cleared.

**Why every prior gate passed**: MAME's `from_shiftreg` is a memcpy — invisible
to Lua VRAM write-taps. No capture ever contained the erase, so DMA replays and
VRAM-preloaded frame tests were structurally blind to it. `30191AD0` stays
perfect while the page beneath is stale. The old startup-oracle DPYCTL tap also
logged zero lines (broken) — do not trust it.

**Explains**: purple UI remnants (never-cleared hidden page), page-parity
alternation, absent/obscured startup screens, UMK3 sky/foremost losses.

**Does NOT explain the gameplay stand strip** (measured 2026-07-19, frame 2685
last-writer replay cross-validated against nbahangt_gameplay_f2685_vram.hex):
the 12,312-px stand rect is 53.36% stand pixels (6,570), 45.97% other objects
(5,215 EARLIER crowd/facade draws showing through the stand's transparent
holes + 445 later overdraws), and only 82 px (0.67%) erase-provided background
(all 0x0000 in the MAME capture). With erase alone broken, the gameplay band
would look nearly intact. The missing-stands gameplay symptom therefore needs
a separate mechanism; the cab's short acceptance ledger (06E403AE = 1,764
reads / 942 writes, a mid-job cut) remains the live lead there — premature
DMA termination, not page hygiene.

**Implementation requirements** (from the verification, for the fix build):
reproduce TMS SRT semantics — do NOT enable the Y-unit autoerase engine as-is,
do NOT substitute a generic zero-fill (the primitive is copy-latched-SR-row,
1024 entries = 2 rows per transfer — double the AE engine's row unit), do NOT
model it as "fill with COLOR1" (B9 is uninitialized garbage in the game).
Word-serial reuse of the A-lane is bandwidth-marginal (~10-20 ms/frame vs
16.7 ms): needs a 1024x16 row-buffer + burst write form. Keep auto screen
refresh (SRE) inert during the SRT window. Live replays must synthesize SRT
erase events from DPYCTL-window captures or they pass charitably.

**Decisive test — BUILT AND RUN 2026-07-19. The old core FAILS it exactly as
predicted.** Blind dual-transcription: `sim/golden_srt_page_erase.py`
(transcribed only from the vendored MAME gospel + TI UG) vs
`rtl/tms34010/sim/tb/tb_srt_page_erase.sv` (real `tms34010_core`, transcribed
only from MAIN.ASM + UG + existing TB conventions). Sequence: PIXT-with-SRT
latch of distinct row-510/511 patterns; 127 hidden-page SRT writes; both
alternating pages across two frames; transparent DMA sprite after each; VRAM +
scanout-window dumps. Run on ModelSim ASE 17.0 (license-safe alongside the
NARC Questa FSE process; work lib per scripts/sim.sh conventions).

Measured verdicts (`sim/build/srt_tb/` vs `sim/build/srt_golden*/`):
- (a) old core vs baseline golden: FAILS, localized EXACTLY to the erase
  regions — vram_final diff rows [0-253, 256-509] (508 lines / 122,696 words);
  rows 254/255 + 510/511 intact; both 254-line scan windows fully diverge.
  Total 305,840 differing tokens. The erase simply never happens.
- (b) mutation kills (all discriminate, verified independently twice):
  --no-srt 1016 lines/305,840 tokens; --sr512 508/153,102 (odd rows);
  --wrong-page 72/15,990 (exactly the overlay rows 303-338 / scan_p1 47-82);
  --zero-fill 1016/306,206 (a zero-fill "fix" CANNOT pass this test).
- (c) old-core TB output vs golden --no-srt mutation: **byte-identical, 0
  differing tokens across all three files** — the blind MAME-minus-SRT model
  predicts the real RTL's behavior exactly (including the stray 0xDEAD COLOR1
  column and PIXT side effects). The harness is sound; the divergence is
  precisely and only the missing SRT semantics.

Acceptance for the fix: the SAME TB against an SRT-implementing core must go
byte-identical to the BASELINE golden. Tier 2 after the core fix:
wolf_mem/entry-level integration (palette-high bytes + real wolf_dma + real
scanout vs MAME) before any Quartus build.
