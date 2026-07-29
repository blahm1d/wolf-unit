# HANDOFF C — CRT/PVM RTL complete; Quartus measurement required

This supersedes `HANDOFF-2026-07-28-B-crt-bram.md` for CRT work only. Read
`HANDOFF-2026-07-28-wolf-and-crt.md` for the shared-box protocol and the
Wolf-wide do-not-repeat list.

**Status: the licence-free gates are green. Two queued Quartus measurements
produced no RBF and released/dequeued normally. The second proved the remaining
blocker is RAM inference, not the retimer's logic cost. The RAM shape has now
been rewritten; verify it with map-only before spending another fit.**

## First queued map attempt

Commit `82acb52` reached Quartus map on 2026-07-28 and stopped after 40 seconds:

```
Error (10028): Can't resolve multiple constant drivers for net "wbeat_q[...]"
Error (10029): Constant driver at smashtv_core.v(...)
Error (12152): Can't elaborate ... crt_fb_ddr:u_crt_fb
```

Cause: the registered `wline` read owned `wbeat_q`, but the sequencer reset
block still assigned the same register. Icarus accepted the two `always_ff`
drivers; Quartus correctly rejected them. The fix moved reset into the RAM-read
block and removed the sequencer assignment, restoring a single owner. All
licence-free gates and the generated production wrapper pass again. No RBF was
created or copied.

## Second queued attempt: map passed, fit exposed the real area

Commit `10639a7` passed map, then fit stopped after 12 minutes with device
capacity exceeded:

```
Fitter ALMs needed: 47,927 / 41,910 = 114%
crt_retime:             222 ALUTs,   164 registers
crt_fb_ddr:          21,551 ALUTs, 19,567 registers, 0 memory bits
```

The report still said it could not infer `wline`, `lbuf0`, or `lbuf1`. This is
why the fit was worse than the original 99% result: once the retimer made the
read buffers live, all three intended memories became logic.

The next revision makes both storage structures match the Quartus template:

- `wline`: one 64-bit write port plus one unconditional registered read port;
  no reset on the RAM output, correct bounded address width.
- display line store: one combined 200x64 ping/pong array instead of two
  400x16 arrays. Each DDR beat is now one RAM write, not four simultaneous
  pixel-address writes; the display read registers one 64-bit word and selects
  its delayed pixel lane.
- both arrays use `ramstyle = "no_rw_check, M10K"`.

All pixel-identity, frame-fencing, timing, geometry, DDR-gap, and queue gates
pass after this structural rewrite.

## What changed

- `crt_fb_ddr.wline` now has a single registered M10K read/FWFT head. The old
  two-register pipe repeated beats because the DDR agent can accept one beat
  every clock.
- The framebuffer reader latches one source-frame selection for a complete
  output frame. A writer swap can no longer splice source frames between
  output scanlines.
- The retimer prefetches each source line during blanking, promotes a completed
  line buffer only at a line boundary, repeats an old complete line if DDR is
  late, and counts that event.
- Native mode is the default and produces no CRT framebuffer traffic. Enabling
  PVM mode waits for a clean source-frame boundary and one complete resident
  frame before changing raster, avoiding an uninitialized-frame flash.
- Top-level PVM timing is:

  ```
  400 active + 16 fp + 38 sync + 54 bp = 508 pixels
  240 active +  3 fp +  3 sync + 17 bp = 263 lines
  8.000 MHz / 508 / 263 = 59.878 Hz progressive
  horizontal = 15.748 kHz
  ```

  The 254-line Wolf image is cropped to the centered 240-line window
  (`crop_y=7`). Core timing remains the native 54.707 Hz.
- `tools/prebuild_check.sh` now validates the exact synthesis source list and
  binds the Quartus-native wrapper to the sv2v-generated core. It no longer
  calls the stale Questa/golden-tree elaboration script.

## Motaro/MK3 measurement, not a claimed fix

The known peak-fight trace does **not** reproduce a DMA queue overflow:

- DCS contention: high-water 125/256, overflow 0, 150,546 exact writes,
  hash `0bc2983e86e3a0ea`
- silicon-latency model: high-water 124/256, overflow 0, same exact output

Therefore queue overflow remains a cabinet hypothesis, not a root-cause claim.
`DIAG_QUEUE` now exposes the exact telemetry on the composite game overlay:

- row 1: `{22'd0, overflow_sticky, queue_highwater}`; overflow is hex bit 9
- row 2: queue high-water again as an unambiguous low-9-bit value
- row 3: CRT lines that missed their DDR fetch deadline (when `CRT_RETIME`)
- status bar: red only after a real sticky queue overflow

The overlay composites onto the selected native/PVM stream, so the same
diagnostic image can compare Motaro in both timing modes.

## Green gates

```
sim/run_crt_fb_ddr.sh
  P1-P6: exact pixels, replay accounting, no uncontended late line,
  distinct frame buffers, no cross-frame splice, no native-mode writes

sim/run_crt_retime.sh
sim/run_crt_geometry.sh
sim/run_crt_ddr_retime_e2e.sh
  P11-P15: blanking-only prefetch, exact DDR round trip, atomic line
  promotion, read-gap tolerance, output-frame fencing

sim/run_wolf_dma_queue_overflow.sh
sim/run_wolf_dma_normal_queue_wrap.sh

SV2V_EXTRA="-DCRT_RETIME=1 -DUSE_DDR3_GFX=1 -DUSE_DDR3_VRAM=1 -DDIAG_QUEUE=1"
quartus/build_sv2v.sh
sim/elab_synth_top.sh
```

The only elaboration warning is pre-existing:
`wolf_video_top.active_row0_diag` expects 19 bits and receives 18.

## Next action: Quartus build boundary

Before claiming the box, run:

```bash
bash tools/prebuild_check.sh \
  'CRT_RETIME=1,USE_DDR3_GFX=1,USE_DDR3_VRAM=1,DIAG_QUEUE=1' \
  Arcade-WolfUnit-CRT-PVM-QDIAG
```

After answering its ASK items and following the shared-box claim protocol, the
measurement build is:

```bash
bash quartus/build_hw.sh \
  'CRT_RETIME=1,USE_DDR3_GFX=1,USE_DDR3_VRAM=1,DIAG_QUEUE=1' \
  Arcade-WolfUnit-CRT-PVM-QDIAG
```

Do not call the feature complete from simulation. The fit must prove:

1. `wline` inferred M10K RAM instead of 12,800 flip-flops.
2. ALMs fell materially from the failed 41,483/41,910 (99%) fit.
3. `crt_retime` has real fitted hierarchy/logic, not declaration-only map hits.
4. Block-memory growth is consistent with only the staging and display line
   buffers (roughly 25.6 Kbits total payload), not a full on-chip frame.
5. Timing passes the existing gate; a timing failure must produce no RBF.

Golden tree and existing release images remain untouched.
