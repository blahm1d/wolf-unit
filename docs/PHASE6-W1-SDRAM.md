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

**Status:** controller vendored + access map + design locked. Next chunk = step 1
(gfx externalization) — a careful FSM change on the proven core, sim-gated. Not
rushed: the field-access contract is the crown jewel of the working core.
