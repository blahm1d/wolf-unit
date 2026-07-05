# PHASE 6 · W1 — SDRAM controller + arbiter (integration spec)

**Why:** the full-core Quartus synth OOMs (100 GB) building `yunit_mem`'s `gfx`
(1.5 MB) and `vram` (512 KB) as on-chip RAM — they're too big AND multi-ported, so
Quartus can't infer BRAM and explodes into a giant mux. Fix per the roadmap Cut B:
move those two arrays to SDRAM behind an arbiter; keep the small/hot stores (prog
ROM 256 KB, main RAM, palette 8 KB, CMOS 32 KB) in BRAM.

## Foundation laid (committed)
- **Controller vendored:** `rtl/sdram/sdram.sv` (darfpga MT48LC16M16, lifted from the
  in-repo joust2 tree — reuse, don't invent). Single port: `addr[24:0]` byte addr,
  `we`, `di[7:0]`, `rd`, `init`, `clk` (≤128 MHz); SDRAM pins `sd_*`; read data timed
  off `sm_cycle[4:0]` (burst-2 read / single-8b write). DE10-Nano SDRAM part/width to
  confirm from `sys/sys.tcl` before locking the adapter.
- **Access map (measured from yunit_mem.sv):**
  | store | size | ports | dest |
  |-------|------|-------|------|
  | gfx   | 1.5 MB (0x180000 B, 1 B/pixel) | CPU gfx-window read @0x02000000 (read_word R_GFX, **read-only**, boot-checksum only) + blitter src read (**already external** via yunit_memsys `src_*`) | **SDRAM** |
  | vram  | 512 KB (0x40000 × 16b) | CPU RMW (read_word R_VRAM byte-lane + write), blitter `fb_we` write, autoerase copy, video scanout read (W3) | **SDRAM** |
  | rom/ram/pal/cmos | ≤256 KB ea | hot / small | **stay BRAM** |

## Design
- **`rtl/sdram/sdram_arbiter.sv` (new):** 4 requesters → 1 controller port. Priority:
  refresh (bypass) > CPU gfx read (A, on-demand, rare) > video scanout read (D,
  guaranteed slot, hide latency behind a small line FIFO) > blitter src read (B) /
  blitter fb write (C) round-robin. 2-FF sync all req/ack across the 40 MHz CPU /
  ~128 MHz SDRAM / 8 MHz video domains.
- **`rtl/sdram/sdram_field_adapter.sv` (new):** the field-access bridge. `yunit_mem`
  already isolates `word_idx = mem_addr[31:4]`, `bit_off = mem_addr[3:0]` and does a
  3-word RMW window; the adapter fetches the (≤3) SDRAM words for a straddling field
  and reuses the EXISTING merge logic. **This is the A0005 straddle risk zone — the
  field contract in `yunit_mem` (win_s/merged_s, read_word) is the byte-exact spec the
  adapter must preserve.**
- **`yunit_mem.sv`:** guard `gfx[]`/`vram[]` array decls + their `read_word` cases +
  `fb_we` write + autoerase behind ``` `ifndef SYNTHESIS ```; under ``` `ifdef
  SYNTHESIS ``` route those accesses to new external req/ack ports (the arbiter). Keep
  the *decode* + field logic unchanged. Sim keeps the internal arrays (TBs unchanged).

## Implementation order (each SIM-GATED before the next)
1. **gfx first (read-only, simplest).** Add an external gfx-read port; route the R_GFX
   CPU-window read through it (FSM waits for ack). Behavioral SDRAM model in the TB
   returns the same bytes the array did → `tb_yunit_boot` byte-identical. Re-run
   `quartus_map` (full core) → the gfx OOM should vanish (vram may still OOM).
2. **vram next (read+write+autoerase+scanout).** Route all 4 vram ports through the
   arbiter. Gate on `tb_yunit_frame` producing a **byte-identical** VRAM/palette dump
   vs the current BRAM baseline (the roadmap's W1 gate). Then `quartus_map` OOM gone.
3. **arbiter worst-case sim:** CPU + blitter + video contending → no video tearing,
   measured latency.
4. **wire real SDRAM pins** through emu (W2) + SDC false-paths (W6); `quartus_fit`.

## Sim-regression strategy (measure, don't theory-fix)
- Behavioral `sim/sdram_model.sv` (25-bit byte array, honors `sm_cycle` timing) stands
  in for the chip. The GATE at every step: the existing `tb_yunit_frame` /
  `tb_yunit_boot` / `tb_yunit_state` dumps are **byte-identical** to the pre-SDRAM
  baseline. Any divergence = the adapter broke the field contract → fix before Quartus.
- Only after byte-identical sim do we trust `quartus_fit`/`quartus_sta` timing.

## PROGRESS (2026-07-05) — memory subsystem is now fully synthesizable

**Root-cause refinement (measured, not theorised):** the blocker was NOT just array
size. The functional model reads a *combinational 3-word window* (`read_word` called
3×/access) = 3+ async reads per region per cycle. That is un-inferrable as BRAM →
`quartus_map` register-explodes (yunit_mem alone hit >18 GB RSS, killed). EVERY region
had to go clocked, not just the big ones. Per-region access distribution was measured
with a `+define+MEASURE_ACCESS` instrument in tb_yunit_frame (VRAM reads NEVER straddle;
RAM needs the general 3-word window; no region ever needs word+3).

**Architecture change vs the original plan above:** VRAM stays in **BRAM** (2-port,
inferred), NOT SDRAM. VRAM-in-SDRAM would need the brittle 3-domain arbiter + scanout
line-FIFO. Only the read-only ROMs (gfx 1.5 MB + program ROM 256 KB) go to SDRAM.

**Four clocked engines built + committed, each byte-identical verified:**
| commit | guard | what | gate |
|--------|-------|------|------|
| 8dfacb2 | USE_EXT_GFX | gfx CPU read → external 6-byte SDRAM fetch | tb_yunit_gfx 7/7 |
| 8743a1d | USE_EXT_ROM | program ROM CPU read → same external port (gfx@0, ROM@0x180000) | tb_yunit_rom 8/8 |
| 821db6b | USE_HW_RAM  | RAM/PAL/CMOS → true-dual-port BRAM + multi-cycle window RMW | tb_yunit_hwram 10/10 |
| c73fcc7 | USE_HW_VRAM | VRAM → 2-port BRAM + arbiter (CPU>fb_we>autoerase), byte-lane exact | tb_yunit_hwvram 9/9 + tb_yunit_autoerase full-VRAM |

`SYNTHESIS` auto-defines all four (top of yunit_mem.sv). The functional default path is
**100% untouched** — every existing sim TB still green. Field MATH (win/merge/byte-lane)
is copied verbatim; only *how the window is filled* changed (combinational → clocked).

**Verify harness:** `quartus/memtest/` maps yunit_mem in isolation (via `sv2v -DSYNTHESIS
rtl/pkg/yunit_pkg.sv rtl/yunit/yunit_mem.sv > build_syn/yunit_mem_syn.v`). Pre-engines it
exploded >18 GB; post-engines it maps bounded (BRAM inferred).

**Perf note (watch in frame/timing):** the field engine adds 3–4 cyc/access. Counts that
look scary are per-RUN not per-frame (MEASURE ran 5.5 M cyc ≈ 7.5 frames). Likely fine at
40 MHz (34010 effective ~6 MHz); if the frame/timing gate shows a budget problem, optimise
(single-word RAM-read shortcut, 1–2 cyc autoerase pipeline, or faster memory clock).

## W1f/W1d CONCRETE DESIGN (2026-07-05, research-validated — VRAM→SDRAM)

**Confirmed the way** (see the research conclusion in the memory topic file): VRAM is
genuinely 4Mbit (MAME midyunit_v.cpp:47 `0x80000/2` uint16; 6-bit pen uses both bytes),
848 M10K > 553 measured, and this repo's own roadmap always planned VRAM→SDRAM. Use
DEDICATED SDRAM not shared DDR3 (the vector cores proved RMW-over-DDR drops ~75% of
pixels). RAM/PAL/CMOS STAY BRAM (fit; templates infer). No RAM right-size needed.

**Target: the 128 MB SDRAM module (standard MiSTer; user confirmed standard setup).**

**Controller: adapt srg320/Saturn_MiSTer `rtl/sdram1.sv` (studied — the reference for a
demanding CPU+video-shared SDRAM).** It's a MULTI-CHANNEL, time-sliced 16-bit controller
with arbitration BUILT INTO the state machine (a free-running `st_num` 16-cycle super-frame,
2 banks, RASCAS=2, CAS=2/3, 128 MHz) — NOT the vendored darfpga 8-bit sdram.sv (too coarse).
Its `ch2` port — `addr[21:1] / din[15:0] / wr[1:0] / rd / dout[15:0] / rdy` with a READY
handshake (`rdy = ~(rd_pend|wr_pend)`; requester waits) — is the exact clean 16-bit word
interface for my VRAM/CPU field access; the a/b banked-burst ports model row-burst scanout.
srg320's core is open (GPL) → adapt with attribution (fits this anti-paywall core).
KEY VALIDATION: srg320 keeps his SMALLER VDP1 framebuffer (352×256×16 = 1.44 Mbit) in BRAM
because it fits; the big VDP VRAM goes to SDRAM. My 4 Mbit VRAM is over the BRAM line → SDRAM,
exactly his big-memory→SDRAM / small→BRAM partition.

**SDRAM contents:** gfx (1.5MB, RO) + program ROM (256KB, RO) + VRAM (512KB, R/W). ~2.25MB
of the 128MB. Byte map: gfx@0, ROM@0x180000, VRAM@0x1C0000 (all word-addressable).

**Arbiter — 4 requesters onto 1 SDRAM port** (`rtl/sdram/yunit_sdram_arb.sv`, new):
| ch | who | pattern | priority |
|----|-----|---------|----------|
| A | CPU field engine (yunit_mem ext port) | R_GFX/R_ROM read + VRAM RMW read/write, random, 16-bit | med |
| B | blitter src read (yunit_memsys src_*) | gfx read, streaming | med |
| C | video scanout | **ROW BURST** read (MAME:173 shift-reg: whole row 512-1024 words at once) → BRAM line-buffer, shift out per-pixel | HIGH (guaranteed slot, real-time) |
| D | ioctl loader | boot-time write of gfx+ROM (VRAM starts cleared) | boot-only |
2-FF sync across clk domains (CPU ~40MHz / SDRAM ~100MHz / video pixel-clk).

**VRAM engine change (USE_HW_VRAM):** keep the byte-lane FIELD MATH + FSM SHAPE, but the
backing 2-port BRAM → SDRAM req/ack (latency-tolerant, like the proven gfx M_GFX fetch).
The current engine assumes 1-cyc 2-port BRAM (reads e0+e1 same cycle); SDRAM is 1-port
multi-cycle → SERIALIZE the 2 entry reads + WAIT on ack (adopt the gfx req/ack-with-gap
so ANY latency works). Scanout moves from per-pixel to ROW-BURST + line-buffer (matches
the 34010 shift register — burst-friendly, hides latency).

**Build order (each sim-gated byte-identical before the next):**
1. `sim/sdram_model.sv` — behavioral 16-bit SDRAM (word array, req/ack, param LATENCY) +
   `rtl/sdram/sdram16.v` (real controller, synth) sharing the same req/ack contract.
2. `rtl/sdram/yunit_sdram_arb.sv` — the 4-channel arbiter; unit TB (contention, no starve).
3. VRAM engine → SDRAM req/ack (serialized entry reads, latency-tolerant). Re-run
   tb_yunit_hwvram + tb_yunit_autoerase against the behavioral model at LATENCY=1 AND
   LATENCY=6 → both byte-identical (proves latency tolerance).
4. Scanout row-burst line-buffer (`yunit_video` read side) → burst from arbiter ch C.
5. Wire gfx/ROM external ports + blitter src through the arbiter (they already req/ack).
6. Integrated tb_yunit_frame (all HW guards + behavioral SDRAM) → byte-identical VRAM/pal
   dump vs the BRAM baseline = THE W1 gate. Then full-core quartus_map/fit/sta.

**Reliability ladder note:** comparable cores fit on the same DE10 (Coin-Op Collection's
paywalled Y/Z/T-unit) — external VRAM is a solved problem; this is the open version.
