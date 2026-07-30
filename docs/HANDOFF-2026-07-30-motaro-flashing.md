# HANDOFF — Wolf / UMK3 Motaro flashing investigation (2026-07-30)

## Scope and authority

This handoff covers only the reported UMK3 Motaro sprite-flashing problem.

- There is **no Wolf build queue**.
- Do **not** start Quartus, generate an RBF, replace an MRA, or publish a
  release from this work without a separate user instruction.
- Preserve the existing working tree and the untracked `c5_pin_model_dump.txt`.
- The user wants a conservative physical-render margin of **500k–700k core
  clocks per native frame**. This is an acceptance range, not a requirement
  to hit one exact number.

## User-visible symptom

During a Motaro fight in UMK3, sprite content flashes badly. The prior
"stale-sprite" change did not solve it. The fault is not an input-latency
issue: it is a graphics-render/DDR-read timing problem that heavy Motaro
scenes expose.

## Current tree

- Workspace: `D:\deck\fpga\wolf-crt`
- Branch: `crt-retime`
- Current HEAD at handoff: `d55af6a` (`release: Wolf master RBF with 8 MB DCS
  window + TW-unit support`)
- Existing published GitHub release `wolf-crt-adjust-2026-07-29` predates the
  later local NVRAM/DCS work. It is out of scope here.

## Confirmed evidence

The Motaro-class trace is deliberately captured by
`sim/capture_umk3_stress_scenes.lua`; its `motaro` scene is the Winner Fights
Motaro sequence (Kombat Kode 969-141). The default trace for the peak replay
is `sim/traces/umk3_peak_fight_regs.txt`, candidate/rank 1:

- 163 blits
- 148,678 framebuffer writes
- 282,854 modeled pixels

At the production-style replay settings (`CBUSY=2`, `CGAP=7`), the completed
pixel/write hash is stable:

```
WRITE ORACLE: blits=163 writes=148678 fnv64=91b0c6cfb9fb159a
```

The present renderer has two different notions of completion:

1. `wolf_dma.busy` and the video page fence track physical rendering plus
   framebuffer-write drain.
2. With `TIMED_IRQ_PUMP=1`, the CPU-visible DMA command bit and `blit_irq`
   can complete at MAME's modeled 105/32 clocks per pixel before physical
   rendering has completed. Subsequent GOs are retained in `normal_q`.

For Motaro at DDR response latency 30, the trace produces:

```
render approximately 1,437,590 cycles
frame budget       1,462,340 cycles
physical margin       24,750 cycles
MAME-model completion   927,825 cycles
physical lead behind model about 509,306 cycles
queue high water 51; overflow 0
```

This is enough to demonstrate that the game can be told a command is complete
while the private renderer is still substantially behind. The existing
timeout-pair handling avoids killing queued work; it does not make the
software-visible completion match physical completion.

The latency sweep below uses the identical Motaro trace and output hash:

| Modeled DDR response latency | Physical margin |
| --- | ---: |
| 5 core clocks (~52 ns) | 536,094 clocks |
| 10 core clocks (~104 ns) | 528,162 clocks |
| 15 core clocks (~156 ns) | 430,402 clocks |
| 20 core clocks (~208 ns) | 297,774 clocks |
| 30 core clocks (~313 ns) | 24,750 clocks |

These are DDR **read-response** core-clock delays, not controller/input
latency. Motaro is simply the first workload that makes accumulated graphics
read delay visible.

## Existing protections that must remain intact

- `rtl/wolf/wolf_dma.sv` waits for `wr_busy` to clear before physical final
  completion. Do not regress this accepted-versus-committed framebuffer-write
  fence.
- `rtl/wolf/wolf_video_top.sv` supplies the video page gate with
  `wr_busy || blit_busy`.
- `rtl/wolf/wolf_memsys.sv` holds SRT access while `blit_busy` is high. This
  prevents a logically later page erase from being overtaken by queued DMA.
- Existing output hashes must remain bit-exact.
- Native raster total/refresh must not be changed to manufacture margin.

## What was tried and rejected

An uncommitted experiment broadened `wolf_dma.src_stream` from only unscaled
8-bpp runs to every forward unscaled run, attempting to make Motaro's packed
sprite formats use deeper ROM look-ahead. It preserved the write hash but made
the latency-30 result worse (about 1,437,131 busy cycles / 24,750 clocks of
margin). The source was restored; do not revive this exact change without a
new cache-traffic explanation and regression.

## Required next work

1. Build a full timing/page-publication regression that consumes the Motaro
   `render_busy` waveform and real Motaro DPYADR/VSBLNK phase data. The current
   peak-fight TB proves render timing but does not model the game’s display-page
   sequence. Reuse/adapt these existing components where practical:
   - `sim/tb_wolf_peak_fight_budget.sv`
   - `sim/tb_render_busy_probe.sv`
   - `sim/tb_wolf_video_flip_replay.sv`
   - `sim/run_wolf_flip_replay_gate.sh`
   - `sim/capture_wolf_flip_phase.lua`
2. Decide, from that regression, whether `TIMED_IRQ_PUMP` may remain enabled
   for UMK3. A likely safe direction is to withhold CPU-visible command-done
   and IRQ completion until the physical renderer has finished for the UMK3
   profile, while retaining the existing actual page fence. Do not make that
   change blind: it can alter game pacing and must be measured across frames.
3. Improve physical graphics-read throughput or prove a hardware-latency bound
   such that the **conservative** configuration achieves at least 500k clocks
   of margin. Do not use multi-beat Avalon gfx reads without new hardware
   qualification: `rtl/sdram/wolf_gfx_ddr_top.sv` documents a prior cab failure
   from a four-beat post-reset fill. Single-beat reads are the established safe
   transaction shape.
4. Add an automated release gate for the chosen conservative Motaro case:
   - exact output hash above;
   - no DMA queue overflow;
   - physical page is never published while its rendering is outstanding;
   - physical frame margin >= 500,000 core clocks;
   - a mutation that restores early CPU-visible completion must fail.
5. Only after all offline gates pass, report the result to the user and ask for
   explicit authorization before any Quartus build.

## Reproduction commands

Run from the Wolf repository under Git Bash. The normal peak regression is:

```bash
sim/run_wolf_peak_fight_budget.sh
```

For the Motaro trace under a specific modeled DDR response latency, compile
the peak-fight bench as its existing scripts do, then run it with:

```bash
vvp sim/build/tb_wolf_peak_fight_budget.vvp \
  +TRACE=sim/traces/umk3_peak_fight_regs.txt +RANK=1 +TIMED_REPLAY=1 \
  +CBUSY=2 +CRLAT=10 +CGAP=7
```

Use `CRLAT=30` for the existing conservative upper-latency stress. The test
prints `DEADLINE:` and `WRITE ORACLE:`. Note that the current bench can print
`RESULT: FAIL` while its process exits successfully; gate on log content, not
only the process exit code.

## Do not claim

- Do not claim Motaro is fixed.
- Do not call the early-completion theory a fully proven visual root cause until
  the Motaro page-phase regression reproduces the flash/publish violation.
- Do not claim a Quartus build is running, queued, or authorized.
