# HANDOFF — C-lane burst FIFO (throughput re-arch, piece 2)  ✅ BUG FIXED

**State (2026-07-10, updated):** the C-lane multi-beat write-burst bug is **ROOT-CAUSED + FIXED +
verified entry-exact** by the authoritative oracle (`tb_wolf_replay_contend` f200, `cfg_write_lat=255`
posted writes: **0 mismatches across all 524288 VRAM entries**, was 2033 with the bug). The fix was
**NOT in the model or the C-lane top** (the handoff's earlier "candidate a" guess) — the WIP C-lane top
(`docs/WIP-clane-burst.sv`) turned out to be CORRECT as written. The bug was TWO bugs in the arb/agent
**seam** the isolated agent+model gate never exercised. Measured, not theorized — see below.

## The two real root causes (both at the arb/agent seam)

1. **`wolf_ddr3_arb.sv` released the grant after beat 0 of a write BURST.** The arb was written when
   only single-beat writes existed; its release was `if (a_we) if (!ddram_busy) gnt<=G_NONE` — correct
   for one beat, but a burst holds `we` across N beats and streams one per `!busy` cycle. After beat 0
   the arb de-granted → `ddram_din`/`ddram_we` fell to the ungranted default 0 while the slave was
   still in `M_WSTREAM` → beats 1..N-1 committed **0000** and the beat counters desynced (trailing
   zeros + shifted data). **Fix:** hold the grant for the whole burst, released on `we` DEASSERT (the
   agent's own "burst done" signal), tracked by a latched `gnt_wr` flag. (A first cut counted `!busy`
   beats via `beats_left`, but the agent drops `we` ON the last beat's accept cycle so the counter came
   up one short and wedged the grant in `G_A` — the `we`-deassert form has no off-by-one.)

2. **`stv_vram_ddr_agent.sv` `ST_WRB` phantom-accepted a beat in its first cycle.** The single-beat
   path `ST_WR` gates its accept on `ddram_we && !ddram_busy`; the burst path `ST_WRB` gated on
   `!ddram_busy` ALONE. In the first `ST_WRB` cycle `ddram_we` (registered) is still 0, so `a_req=0`,
   so `wolf_ddr3_arb` reports `a_busy = a_req = 0` (its ungranted-idle behavior) → the agent counts a
   PHANTOM beat0, runs one beat ahead of the slave, and tears down early → the slave's final beat
   commits stale `din`. The bare `ddr3_avalon_model` hid this (it holds `busy=1` when idle); the arb
   seam exposed it. **Fix:** gate the `ST_WRB` accept AND `tst_wnext` on `ddram_we && !ddram_busy`,
   matching `ST_WR` and the Avalon "transfer on `we && !waitrequest`" contract.

Both are load-bearing: replay mismatches went old-arb **2033** → arb-fix-only **1872** → both fixes **0**.

## Why the isolated gate missed it (the lesson)
`tb_ddr_burst_write` (agent↔model DIRECT, no arb) passed 20-beat bursts the whole time and STILL does.
The bug lived only where the two proven modules meet — the arb. Classic seam bug
([[lessons_gate_fsm_not_output]] "test the seams / never sequence on a busy you don't own",
[[lessons_diagnostic_layer_scope]] "measure what the real consumer RECEIVES"). The reproduction that
found it was the full contention replay, not the unit gate.

## Files changed
- `rtl/sdram/wolf_ddr3_arb.sv` — write-burst grant held to `we`-deassert (`gnt_wr`).
- `rtl/sdram/stv_vram_ddr_agent.sv` — `ST_WRB` accept + `tst_wnext` gated on `ddram_we`.
- `sim/tb_wolf_ddr3_arb.sv` — NEW discriminating burst-write-through-arb test (the coverage gap:
  the arb gate had only ever issued single-beat writes). Fails on the old RTL, passes on the new;
  covers each fix independently.
- `sim/tb_clane_burst.sv` — NEW targeted 2-beat C-lane burst gate (top→agent→model, `+wlat=` knob).

## Verification (all green)
- `tb_wolf_replay_contend` f200 (WIP top + both fixes, posted writes): **PASS, 0/524288**.
- `sim/tb_wolf_ddr3_arb.sv`: PASS; reverting either/both fixes → FAIL (discriminating).
- `sim/run_ddr_burst_write.sh` (+ MUTATE), `sim/run_wolf_vram_hirow.sh` (+ MUTATE): PASS/kill.
- `sim/run_wolf_ddr3_contention.sh` frames=10 vs original RTL: BOTH PASS (no regression).
- `sim/tb_clane_burst.sv` `+wlat=0` and `+wlat=255`: PASS.

## Open / next — DO NOT promote the burst top (it is a throughput REGRESSION)
- The WIP C-lane top (`docs/WIP-clane-burst.sv`) is now UNBLOCKED and proven bit-exact, but a clean
  same-config throughput comparison on the f200 contention replay says **it is SLOWER than the
  current single-beat W-THRU2 top**, so it must NOT be promoted:
    - current single-beat `rtl/sdram/stv_vram_ddr_top.sv` + these fixes: **12.69 clk/px** (0/524288)
    - WIP burst top + these fixes:                                        **13.78 clk/px** (0/524288)
  The burst re-arch aimed at the wrong bottleneck. The DMA state profile (blit window) is dominated
  by **GFX-SRC reads: state[14]=26% + state[15]=46% ≈ 72%**; the fb-write artery the burst targets is
  ~7% (state[5]), and the stage-then-flush burst adds latency there without touching the 72%. Handoff's
  earlier "flat 13.78 vs 13.72" was a mis-comparison (fixed-burst vs BROKEN-burst, both the WIP top);
  the real baseline is the single-beat top at 12.69.
- Net: the write-burst CORRECTNESS bug is fixed (keep the arb+agent fixes — they are inert-but-correct
  for the single-beat top and load-bearing if the burst path is ever revived). The next real throughput
  lever is a **GFX-SRC read burst** (the 72% term), not the write artery. Only revisit the C-lane burst
  if a gfx-read burst frees enough DDR3 that the write artery becomes the bottleneck.
- Shipping build uses the current single-beat top: `SV2V_EXTRA="-DUSE_DDR3_VRAM -DUSE_DDR3_GFX"
  ./quartus/build_hw.sh "" <name>` (config recovered from the last build's sv2v blob).
- The earlier "GFX-SRC deadlock" the contention rig flagged: not reproduced after these fixes.

## Sizing / constraints (unchanged, rung-1 gospel-checked)
32-beat cap (STV P1.4 `BMAX`), 128-beat FIFO (1 M10K), be=FF full-beat (P1.5), same-beat posted-write
forward (P1.6), agent on `sdram_por`/clk_sys/no-CDC, base `{4'd3,...}`. Single-OUTSTANDING bursts
suffice. Blit rows: p50=11 / p90-99=100 beats; 32-cap = 77% single-shot; write artery → ~7% of frame.
