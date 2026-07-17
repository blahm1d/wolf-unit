# UMK3 Wolf Unit inherited stack

This is the current state another agent inherits. Do not restart from first
principles. The core already boots, renders, accepts inputs, and has a large
amount of proven Wolf-unit video plumbing. The remaining work should be
measured against this stack.

## Working premise

UMK3 should stay the lead target until DCS sound is integrated. NBA Hangtime is
valuable as a Wolf-unit software oracle because its assembly is available, but
it should be used to explain hardware rules and timing contracts, not to replace
UMK3 as the primary bring-up target yet.

The correct near-term order is:

1. Stabilize UMK3 video enough to keep testing useful.
2. Integrate DCS sound into UMK3.
3. Use NBA Hangtime assembly to clarify Wolf-unit DMA/page/sprite-list behavior.
4. Bring any learned hardware rules back to UMK3.

## Current best hardware build

Known latest usable RBF:

- `releases/Arcade-UMK3_ordered_fifo96.rbf`
- SHA256: `53B7FB9DC298F99D5BB792F77D197D02B604374B8B11618B8627D5A361A5333D`
- Size: `3,898,860` bytes
- Build command used:
  `bash quartus/build_hw.sh USE_DDR3_GFX=1,USE_DDR3_VRAM=1 Arcade-UMK3_ordered_fifo96`
- Quartus completed map/fit/sta/asm.
- STA was positive in the checked summary:
  - worst setup slack about `+0.215 ns` on HDMI PLL domain
  - about `+0.278 ns` on emu PLL domain
  - hold was positive

Earlier useful comparison builds:

- `releases/Arcade-UMK3_ordered_fifo32.rbf`
- `releases/Arcade-UMK3_ordered_fifo16.rbf`
- `releases/Arcade-UMK3_fifo16.rbf`
- `releases/Arcade-UMK3_3fd3a7cf.rbf`

## Main RTL state

Primary changed file:

- `rtl/wolf/wolf_dma.sv`

The normal busy-time command queue is currently depth 96:

```systemverilog
localparam integer NORMAL_Q_DEPTH = 96;
localparam integer NORMAL_Q_PTR_W = $clog2(NORMAL_Q_DEPTH);
localparam integer NORMAL_Q_CNT_W = $clog2(NORMAL_Q_DEPTH + 1);
```

Why depth 96 exists:

- FIFO32 reproduced dropped setup traffic in timed fight/attract stress.
- FIFO64 reduced but did not eliminate peak attract loss.
- FIFO128 passed the stress but was painful for fitter/routing.
- FIFO96 passed the measured stress and built successfully.

Important state-ordering behavior is also intentional. `S_DONE` routes through
`S_TRIG` for queued or back-to-back launch cases, and busy-time normal GO writes
are preserved in the normal queue. Do not simplify this unless the replacement
has an equivalent timed ledger proof.

## What is proven about sprites/blits

The isolated blitter math is not the current primary suspect.

Proven or strongly checked:

- X-flip mirrored real UMK3 gfx pairs matched the Python/MAME transcription.
- DDR gfx path for those mirrored pairs also matched.
- Basic clipped/offscreen entry behavior passes:
  - clipped rows still advance source state
  - clipped columns still advance source pixels
  - wrapped/offscreen pieces that become visible still preserve source alignment
- Newly added diagnostic cases passed:
  - `clip_left_wrap_skip_visible`
  - `clip_left_wrap_xflip_visible`
  - `clip_top_wrap_skipscale_visible`
- Targeted DMA cases also pass:
  - `clip_top2rows`
  - `clip_top_skip`
  - `wrap_x_right`
  - `wrap_x_xflip`
  - `skipscale_xzoom`
  - `skipscale_xshrink`
  - `skipscale_both`
  - `lr_split_xflip`

The symptom seen on cab is therefore probably not a crude “drop any sprite whose
origin is offscreen” bug inside `wolf_dma.sv`.

## What remains suspect in video

User-visible symptoms still reported:

- Some large character bio images miss vertical portions.
- Kitana/Jax/Jade/Reptile have missing left portions of idle sprites on select.
- Background parallax layers have improved incrementally but still have missing
  pieces.
- Some moving background pieces appear to sort/pop into place only after enough
  of the piece becomes visible.
- Choose-your-destiny tower pieces can disappear as they scroll off the top.
- Smearing tends to occur where background sprite layers are missing.

Current interpretation:

The remaining issue is probably one layer above isolated blitter arithmetic:

- live command timing/order
- launch queue pressure in specific scene shapes
- page publish timing
- VRAM write drain versus scanout
- overdraw order when moving layers overlap
- a class of blits not represented by the current frame-200 replay

Do not assume more FIFO depth is the next fix. FIFO96 retired the obvious
busy-time command loss seen in the existing ledgers.

## Scene replay evidence

Frame-200 replay under DDR contention passed:

```text
replayed 137 blits (2740 reg writes); ddr-protocol errs=0
PASS: tb_wolf_replay_contend -- frame-200 replay UNDER CONTENTION entry-exact
```

That means at least one captured scene can be replayed through:

- DMA register feed
- `wolf_dma`
- gfx DDR path
- VRAM DDR path
- DDR arbitration/contention

and still match the MAME final VRAM oracle exactly.

Important limitation:

The existing f200 replay is not the same as live-timed gameplay command issue.
If the cab still misses layers, the next video diagnostic should be a live-timed
scene replay for a visibly bad fight/background, not another isolated blitter
test.

The next useful video classification is:

1. Was the missing background blit never launched?
2. Was it launched too late?
3. Was it written with wrong pixels?
4. Was it written correctly but overwritten?
5. Was it written correctly but not visible when scanout/page publication used it?

## Timed ledger evidence

`sim/tb_wolf_peak_fight_timed_ledger.sv` and
`sim/tb_wolf_dma_select_timed_ledger.sv` are the current important timing
oracles.

FIFO96 results:

- Attract rank 1 passed:
  - requested `198`
  - xflip `72`
  - trigger entries `198`
  - setup entries `198`
  - max queue `72`
  - max setup lag around `11344`
- Fight rank 2 passed:
  - requested `170`
  - xflip `9`
  - trigger entries `170`
  - setup entries `170`
  - max queue `40`
  - max setup lag around `10973`
- Select 100 passed:
  - requested `100`
  - trigger entries `100`
  - setup entries `100`
  - max queue `25`

Historical contrast:

- FIFO32 lost setup entries in fight and attract stress.
- FIFO64 still lost attract entries.
- FIFO128 passed but was less practical for hardware fit.

## DCS should come next for UMK3

The user is right to prioritize DCS integration before a major NBA Hangtime
pivot.

Reasons:

- UMK3 is now far enough into gameplay that sound is the next major missing
  subsystem.
- DCS timing/traffic may affect global memory/bus pressure and therefore can
  change the video symptom profile.
- A no-sound core makes cab testing less representative; attract/gameplay
  pacing and service diagnostics are harder to judge.
- NBA Hangtime can help explain Wolf-unit behavior later, but integrating DCS
  in UMK3 first prevents two moving targets.

Known DCS clue already in tree:

- `rtl/wolf/wolf_top.sv` has DCS-related status-latch comments.
- `rtl/wolf/wolf_dcs_stub.sv` references NBA Hangtime diagnostic behavior for
  revision request bytes.
- The separate DCS work may live in or near `D:/deck/fpga/umk3/dcs-core`
  according to comments in `wolf_top.sv`.

Next DCS track:

1. Inventory existing DCS stub and any external `dcs-core` worktree.
2. Identify UMK3 ROM/MRA DCS region mapping and download layout.
3. Replace or extend the stub with a minimally functional DCS command/status
   path.
4. Verify the game no longer hangs on sound-version/status screens.
5. Add a small DCS regression gate before making new video timing changes.

## How NBA Hangtime should be used

NBA Hangtime should be a reference agent after UMK3 DCS is moving.

Good Hangtime questions:

- How does the game wait for DMA completion before flipping/publishing pages?
- Does the assembly deliberately submit partially offscreen sprites?
- Does it rely on hardware clipping rather than software culling?
- How are large background objects split into left/right or mirrored chunks?
- What order are moving background layers submitted in?
- How does it sequence DCS command/status handshakes?

Bad Hangtime use:

- Rebuilding the whole investigation from scratch.
- Treating Hangtime behavior as automatically identical to UMK3 art stress.
- Ignoring the existing UMK3 ledgers and f200 replay evidence.

## Files a new agent should read first

Read these before editing:

- `rtl/wolf/wolf_dma.sv`
- `rtl/wolf/wolf_top.sv`
- `rtl/wolf/wolf_video_top.sv`
- `rtl/sdram/stv_vram_ddr_top.sv`
- `rtl/sdram/wolf_gfx_ddr_top.sv`
- `rtl/sdram/wolf_ddr3_arb.sv`
- `sim/tb_wolf_peak_fight_timed_ledger.sv`
- `sim/tb_wolf_dma_select_timed_ledger.sv`
- `sim/tb_replay_lat.sv`
- `sim/run_wolf_dma_matrix.sh`
- `sim/gen_wolf_dma_vectors.py`
- `sim/wolf_dma_model.py`
- `STATUS.md`

## Practical warning

The worktree is intentionally dirty with many diagnostic files, RBFs, traces,
and testbenches. Do not clean, reset, or delete unknown files. Treat existing
changes as user/agent state unless a specific file is proven irrelevant.

The correct habit is:

1. Prove the current behavior with a small targeted gate.
2. Make one narrow change.
3. Re-run the same gate plus one adjacent regression.
4. Build an RBF only after the sim says the change attacks the observed class.

