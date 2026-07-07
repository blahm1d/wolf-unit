# UMK3 fitment architecture — planning for the sprite/VFX elephant

UMK3 is a *far* bigger core than Smash TV in one dimension that dominates everything:
**graphics data volume.** Smash TV's Y-unit gfx is a few MB; UMK3's Wolf-unit gfx is a
declared **32 MB region (~20 MB of actual digitized-actor sprite data)**. That, plus the
**8 MB DCS sound ROM**, is what this document plans around — up front, before the port,
so the memory architecture is right the first time instead of hitting a wall at Quartus.

## ⚠️ WIDE-BERTH DOCTRINE — isolate, measure, and over-provision the sprite path
The sprite/gfx system is the single highest-risk part of UMK3 (massive digitized-actor
sprites; SDRAM bandwidth is the #1 predicted wall). We deliberately give it a **wide
berth** so it can never become a project-killer:

1. **Decouple.** The blitter/video is a clean, *swappable* module behind a stable
   interface (CPU blit-command bus in, RGB out). The CPU, memsys, and DCS sound do NOT
   depend on the sprite implementation being final — the sprite engine can be rebuilt or
   re-strategized without touching the rest of the core.
2. **Stub-first.** Bring up the whole core (CPU boot → sound → chassis) with a **stub
   blitter** that accepts + ACKs the CPU's DMA/VRAM writes and renders a placeholder
   (or nothing). The core is validatable — and partially demoable — with NO real sprite
   engine. The real sprites land **last**, in isolation.
3. **Measure before building.** Characterize UMK3's *actual* per-frame gfx-read + VRAM
   R/W bandwidth from MAME (instrument `midwunit_gfxrom_r` / `dma_w` via the Lua-tap
   method during real gameplay — the busiest fights). Design the sprite path to a
   **measured worst-case number + margin**, never to a guess or a fear.
4. **Over-provision.** SDRAM reserved for gfx alone (DCS → DDR3, decided); widest SDRAM
   burst the controller allows; deep blitter fetch pipeline; **target a 64/128 MB board
   as the safe default**. Leave headroom on purpose.
5. **Fallback ladder** (pick from data, not panic): (a) gfx → DDR3 as well, (b) sprite /
   line-run caching, (c) reduced blitter clock + frame-skip, (d) restrict scope. Multiple
   escape routes, all pre-identified.

**Consequence for sequencing:** CPU boot (with a stub blitter) → DCS sound → *then* the
real sprite engine, built in isolation against a measured bandwidth budget. Sprites are
the last thing integrated and the most instrumented (bandwidth counters in sim + HW).

## Memory inventory (measured from MAME `midwunit.cpp` ROM_START(umk3))
| region | size | access pattern | natural home |
|---|---|---|---|
| gfx ("video") sprite ROM | **32 MB region, ~20 MB data** | blitter random reads, HEAVY per frame | **SDRAM** |
| DCS sound ROM | **8 MB** | ADSP-2105 sequential-ish reads, LOW bandwidth | **DDR3 (HPS)** ← key call |
| 34010 program ROM | 1 MB | CPU fetch | SDRAM or BRAM |
| VRAM (framebuffer) | ~512 KB | blitter R/W + raster read | SDRAM (Smash TV pattern) |
| palette | 32768 colors (~64 KB) | CPU write, raster read | **BRAM** |
| DCS internal PM/DM/iram | ~a few KB | ADSP internal | BRAM |

**The crunch:** ~20 MB gfx + 1 MB prog + 0.5 MB VRAM + 8 MB DCS = **~29.5 MB on a single
32 MB MiSTer SDRAM (MT48LC16M16).** It *fits* — with ~2.5 MB headroom — but only if
everything is on that one chip, and then *all of it shares one memory's bandwidth.*

## Bandwidth budget — the number to design around ("fit sprites early")
Per the WIDE-BERTH doctrine we measure, not guess. The measurement method is built and
**validated** (`mame-gospel/trace/blitbw.lua`): a MAME Lua tap on the Wolf blitter's DMA
register window (`0x01a00000` + mirror `0x01a80000`) tracks `DMA_WIDTH`/`DMA_HEIGHT` and,
on each `DMA_COMMAND` write with bit-15 set (blit trigger), accumulates `width*height`
per frame → gfx-read = VRAM-write pixel volume.

**Measurement status (MAME headless) — instrumented, live number pending.** Reliable
tap-driven measurement (counters written *from the memory tap*, not a frame hook — the
frame-notifier writer froze the output file, so an earlier "~12 writes / 0 blits" reading
was a ~0.8 s artifact and is retracted): the CPU runs (PC sweeps `0xFF81CA60–0xFFBBEC80`)
and drives the DMA register block **extremely hard** — ~1.4 M register writes / 95 s,
actively loading gfx offsets (e.g. `0xC002`), width/height (`125×12`), palette, etc. **But
the COMMAND register's bit-15 blit trigger is never asserted** (histogram: every reg-0
write is `0x0000`), so **0 blits fire** — even with *verified* coin+start+select injection
(confirmed: `set_value` clears the right IN2 bits — `coin→FFFE`, `start→FFFB`).
Interpretation: UMK3 on **blank NVRAM, headless** sits in a boot/attract/setup state that
*prepares* blits but never *fires* them; blind menu-injection didn't reach true gameplay.
The live peak number needs UMK3 at a genuine rendering state (a mid-fight savestate, or the
exact NVRAM-init + menu-nav sequence). Tooling is in place (`docs/tools/`): tap-driven
counter, `emu.wait` input sequencer, per-frame peak sampler.

**Two findings that carry into the core build:**
1. **CPU bring-up will hit the same boot gating** — our sim will also sit in a prepare-but-
   -don't-fire state until NVRAM is initialized and the boot is scripted to a rendering
   state. Plan for it; don't expect blitter traffic from a cold headless boot.
2. **Measure the blitter at its own ports, not the CPU bus.** The blit *trigger* (COMMAND
   bit-15) is CPU-visible, but the blitter's actual gfx-ROM reads and VRAM writes are
   *internal* to the video device — invisible to a CPU-space tap. In our RTL the blitter is
   a separate module with its own SDRAM port, so bandwidth counters belong *there* (sim
   probes on the gfx-read / VRAM-write ports), which is where the FITMENT budget matters.

**First-order budget (grounded, pending the live refinement):**
- screen ~400×254 @ 54.5 Hz = ~102 K px/frame full redraw.
- UMK3 overdraw (big overlapping digitized sprites + backgrounds + VFX) ≈ 3× → ~305 K
  px/frame → ~16.6 M blit-px/s.
- SDRAM traffic: each blit px = 1 gfx-ROM read (8bpp ≈ 1 B) + 1 VRAM write (1 B) = 2 B →
  **~33 MB/s blitter**, + raster VRAM read (~102 K × 54.5 × 2 B) ≈ 11 MB/s = **~44 MB/s**
  video-path SDRAM demand (peak fights higher — the live number sets the real ceiling).
- A single MT48LC16M16 (16-bit @ ~100 MHz) sustains ~100-120 MB/s effective → the video
  path is **~40 % of one SDRAM.** Feasible with CPU headroom **only if the DCS 8 MB ROM
  is OFF this SDRAM (on DDR3)** — which is exactly the decided partition. ✅ the plan holds.

## Where the fitment issues WILL reside (predicted)
1. **SDRAM bandwidth, not capacity, is the wall.** UMK3's sprites are enormous and the
   blitter reads them constantly; at Wolf-unit resolution/refresh that's a large sustained
   read rate. Put the DCS 8 MB ROM on the same SDRAM and its reads steal blitter cycles →
   dropped frames / blitter stalls. **This is the #1 predicted problem.**
2. **VRAM placement.** ~512 KB. DE10-Nano (Cyclone V) has ~690 KB of M10K BRAM *total*,
   shared with palette, DCS RAMs, TMS34010 internal, line buffers, FIFOs. VRAM in BRAM
   would consume most of the budget and likely not fit alongside everything → VRAM stays
   in SDRAM (as Smash TV Phase 6 does), which *adds* to the bandwidth problem in #1.
3. **Blitter throughput.** The Y-unit blitter (`yunit_dma`) may not sustain UMK3's sprite
   volume. Wolf-unit's blitter is faster/wider; the fork must match its throughput AND the
   SDRAM arbiter must give it top priority.
4. **Palette depth.** 32768-color Wolf palette vs Y-unit's smaller `pen_map6` — bigger
   palette BRAM + a wider raster read path.
5. **Two big consumers on one bus.** gfx (blitter) and sound (DCS) are the two heavy memory
   users. On one SDRAM they serialize; the fix is to split them across two memories.

## The plan (decided up front)
**Split the two heavy consumers across SDRAM and DDR3:**
- **gfx sprite ROM (~20 MB) → SDRAM.** The blitter gets a (nearly) dedicated SDRAM;
  arbiter priority: blitter > CPU-prog > VRAM > refresh.
- **DCS sound ROM (8 MB) → HPS DDR3** (via `sys/ddr_svc` + `f2sdram`). DCS reads are
  low-bandwidth (audio sample rate), so DDR3's higher latency is fine, and it frees ~8 MB
  of SDRAM capacity AND its bandwidth for the blitter. **This is the decisive move.**
- **VRAM (~512 KB) → SDRAM** (Smash TV `vram_sdram` pattern) with a BRAM line-buffer for
  the raster read; revisit BRAM-resident VRAM only if the budget allows after the port.
- **palette (~64 KB), 34010 prog (mirror), DCS PM/DM/iram → BRAM.**

**Result:** SDRAM holds ~20.5 MB (gfx + VRAM + prog) — comfortable in 32 MB, and the
blitter no longer fights the DCS for bandwidth. Works on a stock 32 MB MiSTer board.

## Contingencies
- **If VRAM-in-SDRAM bandwidth is still tight:** target a 64 MB / 128 MB SDRAM board (keep
  DCS on SDRAM there since capacity is no longer a concern), or move VRAM to BRAM if the
  final budget permits.
- **If DDR3 latency hurts DCS:** a small BRAM cache/prefetch window over the DCS ROM (its
  access is largely sequential within a track), or fall back to DCS-on-SDRAM on 64 MB+.
- **Blitter bursts:** use the widest SDRAM burst the controller supports for gfx fetch;
  the Smash TV `yunit_sdram_arb` already batches — tune burst length for UMK3's sprite runs.

## Inherited from Smash TV Phase 6 (don't re-solve)
- gfx-ROM-in-SDRAM + VRAM-in-SDRAM with clocked BRAM line buffers is already proven.
- The combinational-multi-word-read → clocked-BRAM lesson (`vram_sdram`, `yunit_mem`).
- The SDRAM arbiter multiplexing gfx/prog/VRAM/ioctl onto one word port.
UMK3 scales these up and adds the SDRAM↔DDR3 split for the DCS ROM.
