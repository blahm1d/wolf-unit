# FINDINGS — Motaro flashing: the video page fence HOLDS (2026-07-30)

Continues `HANDOFF-2026-07-30-motaro-flashing.md`. No Quartus, no RTL edits, no
build. All numbers from iverilog + MAME on branch `crt-retime`.

## Update: now on the GENUINE Motaro scene (not a proxy)

The first pass used a generic heavy fight as a render-load proxy (it was not
Motaro -- snapshot-refuted). The GENUINE UMK3 Motaro fight has since been reached
live (cheat harness: P1 held invincible + P2 auto-KO'd up the ladder;
snapshot-proven "KITANA vs MOTARO"), and his real GO stream captured live:
**299 GOs/frame, 251,171 modeled px** (heavier than the 250-GO/199,556-px proxy).
The conclusion is unchanged and now rests on the real scene:

| DDR read latency | frame-budget margin (REAL Motaro) | flip commits | queue high-water | physical vs CPU-model |
| ---: | ---: | :--- | ---: | ---: |
| 10 | 580,842 | 16/16 | 76 | +52,951 |
| 20 | 461,416 | 16/16 | 132 | −140,653 |
| 30 (conservative) | 283,762 | 16/16 | 178 | −354,467 |

Write oracle stable at `blits=299 writes=136001 fnv64=500e91d0ff8ae88f`; flip
offline cross-check 16/16 COMMIT, 0 STARVED at both latency 10 and 30. The page
fence holds under the real Motaro load. Note the conservative (latency-30) frame
margin for REAL Motaro is **283,762 clocks -- BELOW the 500k target** and tighter
than the proxy's 475k, so the margin work (handoff item 4) is still owed and is
now quantified against the real scene. The tables below are the original
proxy-based pass, retained for the method trail.

## Headline (proxy pass, superseded by the table above)

**The leading theory did not reproduce.** A page-publication regression built
from REAL Motaro data shows the displayed video page is **never published while
its render is outstanding**, at DDR read latencies from 10 to 30 core clocks.
The physical render of the heaviest real Motaro fight frame fits inside the
native frame budget at every tested latency, and the flip FSM commits on every
frame at the measured VSBLNK phase with the double-buffer base row alternating
correctly. So the flash is **not** a stale-page / early-publish event at the
video fence.

What the same data DOES confirm is the early-completion asymmetry the handoff
described — but it lands on the CPU-visible completion cadence and the DMA
queue, not on the page fence.

## What was measured

New, committed, reusable:
- `sim/capture_umk3_motaro_flip_phase.lua` + `sim/run_umk3_motaro_flip_phase.sh`
  — navigates a real UMK3 match to a live heavy fight and records the phase
  anchor (exact VSBLNK edges, DPYADR page flips, every DMA GO) plus the full
  18-word register image of every GO, for a window of consecutive live frames.
  Arming is condition-based (>=20 GOs/frame for 5 consecutive frames); two
  earlier frame-count cuts were snapshot-refuted (one landed on the attract bio
  page, one on the round-intro freeze — both zero-blit).
- `sim/run_wolf_motaro_page_regression.sh` — replays the heaviest captured frame
  (250 GOs, 199,556 px) through the real `wolf_dma` + gfx-DDR + arbiter + faithful
  DDR3 model, and drives the real `wolf_video` flip FSM with that frame's real
  render_busy at the real phase.

Captured window: 12 consecutive live frames, 221–250 GOs each, DPYADR alternating
`FFFC`/`EFFC` (base row `00000`/`00100`) once per frame — genuine double buffering.
Scene identity is snapshot-proven (`sim/build/motaro_phase_snaps/`).

## The two claims, separated

### A — PAGE FENCE HOLDS (render fits the frame budget)

Real 250-GO Motaro frame, latency sweep (`WRITE ORACLE` stable at
`blits=250 writes=109412 fnv64=692fc07399ae3f81`, `overflow=0` throughout):

| DDR read latency | frame-budget margin | flip FSM at measured phase |
| ---: | ---: | :--- |
| 10 | 757,622 | commits every frame |
| 15 | 711,556 | commits every frame |
| 20 | 653,414 | commits every frame |
| 25 | 573,230 | commits every frame |
| 30 (conservative) | 475,322 | commits every frame |

Frame budget = 1,462,340 clocks (506 × 289 × 10, native 54.7 Hz). The render
drains with the frame budget to spare at every latency; the flip commits with
`base_row` alternating. A stretched-busy mutation flips the FSM gate to STARVED,
so the gate is discriminating.

### B — EARLY-COMPLETION LEAD (CPU-visible done runs ahead of physical)

Same runs, the `WOLF TIMER` (MAME 105/32 clk/px model that paces
`TIMED_IRQ_PUMP`'s CPU-visible command-done + `blit_irq`) vs physical render, and
the DMA queue high-water:

| DDR read latency | physical vs CPU-model | DMA queue high-water |
| ---: | ---: | ---: |
| 10 | +22,405 (keeps up) | 108 |
| 15 | −49,159 | 126 |
| 20 | −138,880 | 145 |
| 25 | −234,332 | 161 |
| 30 | −332,240 | 182 |

At the realistic latency (~10) physical keeps up. As modeled DDR read latency
rises, physical rendering falls behind the CPU-visible completion by up to
~332k clocks per frame and the queue high-water climbs toward 200. This is the
early-completion the handoff flagged — it is real and latency-driven — but it is
a property of the **command/IRQ cadence and the queue**, not the display fence.

## Interpretation (disciplined)

- The video page-publication path is **not** the fault. The fence
  (`wr_busy || blit_busy` gating the DPYADR commit) holds under real Motaro load.
  This is a NEGATIVE result on "the flash is a page published mid-render."
- The early-completion asymmetry is confirmed, but its **visible consequence is
  not demonstrated** by this regression. Per the handoff's own "Do not claim"
  list: early completion is NOT yet a proven visual root cause of the flash.
- Two mechanisms remain open that this gate does NOT exercise:
  1. the DMA queue growing under sustained load (high-water 182 at latency 30,
     no overflow yet — but the real fight is longer than a 12-frame window);
  2. any consumer that reads VRAM/gfx state on the strength of the early
     CPU-visible done (e.g. an SRT erase, already `blit_busy`-fenced, or a
     follow-on blit sourcing a region whose write is still in flight).

## Recommended redirect (decision, vetoable)

The handoff's item 3 (gate `TIMED_IRQ_PUMP` for UMK3) was premised on early
completion causing a publish violation. Since the fence holds, gating
`TIMED_IRQ_PUMP` may not change the flash at all — it should not be the next
build. Before any RTL change or Quartus slot:

1. Extend the capture window to a full sustained Motaro exchange and watch
   whether the queue high-water reaches overflow (dropped GOs WOULD corrupt a
   frame — a concrete, gateable failure).
2. Instrument a source-read-after-early-done hazard: does any GO issued after an
   early CPU-visible done source a gfx/VRAM region whose prior write is still in
   flight? That is the read-your-own-write class the flash would fit.
3. Only if (1) or (2) reproduces a real corruption does an RTL change (queue
   depth, or withholding CPU-visible done to physical completion) become
   justified — and then it is gated by the mutation-killed regression here plus
   the ≥500k conservative-margin target (open; note the heavier synthetic
   peak-fight frame has only ~48k margin at latency 30, so the margin work is
   still owed regardless).

Standing constraints from the handoff remain in force: no multi-beat Avalon gfx
reads without new hardware qualification; existing `wr_busy` fence, video page
gate, and SRT-hold must not regress; output hashes stay bit-exact; native raster
unchanged; no build without explicit user authorization.
