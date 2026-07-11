# HANDOFF — UMK3 blit throughput ("sprites not drawn deep enough")

## Symptom (cab, 2026-07-10)
Game **speed is correct** (frame-locked to DPYINT at ~54.7 Hz — confirmed: sprite fades / insert-coin
blink are right; Wolf-unit 8 MHz video counter matches `midwunit.cpp` `pixels_per_clock=1`, cross-
checked against NBA Hangtime `SRC/DISP.EQU:36 TSEC=53`). But **sprites don't draw to full depth** on
heavy frames. Mechanism: the game flips the DPYSTRT double-buffer every frame regardless; a too-slow
blitter shows a **half-finished back page** rather than slowing the game. The blit queue doesn't drain
before the flip.

## The budget
Frame budget = 96 MHz / 54.7 Hz ≈ **1.755M cycles**. Median attract frame ≈ 179k px. At the pre-fix
12.69 clk/px that's ~2.27M cycles — **~30% over budget**. Target: **< ~9.8 clk/px** median, lower for
peak-fight frames. Real Wolf hardware blits ~41 ns/px ≈ **4 clk/px** at 96 MHz — the ceiling.

## What the blit window actually is (measured, `sim/tb_replay_instr.sv`, f200 replay)
`wolf_dma` per-pixel loop `S_PIX -> (S_PXB0/S_PXB1 read) -> S_WR (write)`. At 12.69 clk/px:
- **46% memory stall** (waiting on `fb_ack`/`src_ack`) — split 23% write + 23% read
- **54% FSM execution** (compute / accept / row-advance) — the floor even with instant memory

**KEY FINDING — it is per-pixel serialized *latency*, not bandwidth.** Idealizing the DDR3 model
(min backpressure, no gaps, unlimited burst, instant commit) moved 12.69 -> 11.70 (only 8%). The stall
is the *handshake pipeline* (combiner -> L2 -> agent -> arb -> DDR3 -> back), not the chip. Per-cause
decomposition (by `wolf_ddr3_arb` grant during the stall):
- WRITE stall: **0% cross-lane contention**, ~50% own-round-trip, ~50% combiner/L2 pipe.
- READ stall: ~35% vram-contention, ~28% own-gfx-inflight (misses), ~35% gfx-cache/pipe (3-cyc serve).

The C-lane burst re-arch and "faster memory" both failed because they targeted bandwidth. Confirmed twice.

## DONE 1: C-lane write-FIFO (`fe8c8ac`) — 12.69 -> 10.86 clk/px
8-deep FIFO of completed beats between the fb combiner and the flush FSM. Combiner pushes a completed
beat and immediately accepts the next pixel (`fb_ack`); the `cst` FSM drains in the background. Blit only
stalls if the FIFO fills (bandwidth-bound — which we are NOT). **Write stall 23% -> 9%.** In the shipped
top `rtl/sdram/stv_vram_ddr_top.sv`.

## DONE 2: GFX source next-line prefetch (`<pf>`) — 10.86 -> 9.45 clk/px (UNDER median budget)
Fill-path-only prefetch in `wolf_gfx_ddr_top`'s owner FSM: after a src line fills, read the NEXT
sequential line into a 1-beat buffer in the background; a src miss PROMOTES it (no DDR3 round-trip).
**Read stall 28% -> 16% (own-gfx-inflight/misses 29% -> 11%).** The timing-critical serve pipeline,
its address-guard, and the single-beat fill shape are ALL UNCHANGED — avoids all three documented
gfx-path cab-death modes. Gates: replay entry-exact 0/524288, gfx roundtrip, realgfx bit-exact vs
MAME, ddr3_contention with-gfx (scanout deadline met).

**RESULT: 12.69 -> 9.45 clk/px (-25%). Median frame (179k px) now FITS the 1.755M budget** -> sprites
draw to full depth on most scenes. The ARB-HINT idea (defer fb-writes to gfx reads) was TRIED and is a
DUD (0.02 clk/px): the read-side contention is scanout (rightly prioritized) or grant-held, not
arbitration-reducible. Reverted.

## REMAINING — heaviest frames only (peak ~250k-px fight scenes need ~7 clk/px)
At 9.45 the stall is 11% write + 16% read; the zero-stall FSM floor is ~6.9 clk/px (which WOULD fit
peak). The residual reducible stall is small and lives in the two hardest places:
1. **Serve-pipeline latency** (gfx-cache/pipe, ~0.6 clk/px) — collapsing the 3-cyc serve is the
   pipeline-collapse timing death (-1.332ns). HW-GATED; a small-buffer byte-stream (STV perf1 shape)
   might be timing-safe but must be cab-validated.
2. **Blitter FSM pipelining** (the 54% execution floor -> the path to ~6.9 for peak). In `wolf_dma`
   (NOT the death-prone gfx serve, so different risk), but a major change to the MAME-faithful blit FSM
   (overlap read+write per pixel). Gateable by entry-exact + realgfx, but big.
3. Scanout contention on reads (~0.7 clk/px) is mostly irreducible (real-time deadline).
Net: 9.45 is roughly the safe sim-provable limit. Peak-frame coverage needs #1 and/or #2 = cab-in-loop.

## Method / tools
- `sim/tb_replay_instr.sv` — per-cause stall decomposition (write/read stall × arb grant). Reusable;
  point it at any top variant. Build vs the replay module `tb_wolf_replay_contend`.
- Idealized-DDR3 A/B: `sed` the model `cfg_*` in a build copy (see the throughput-oracle commits).
- Every RTL change MUST pass the f200 replay entry-exact (0/524288) before it ships.
