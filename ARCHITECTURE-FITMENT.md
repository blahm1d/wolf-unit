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
Per the WIDE-BERTH doctrine we measure, not guess.

**Measurement status (MAME headless) — RESOLVED 2026-07-06. MAME runs UMK3 perfectly; the
earlier "prepares blits but never fires" reading was a DECODE BUG, now fixed + re-verified.**
With initialized NVRAM UMK3 reaches character-select and fights; the exact-MAME blit decoder
counts **57,089 blits / 45 s** on a warm boot (`mame-gospel/trace/snap/umk3_verify.png` =
a fully-rendered SELECT YOUR FIGHTER screen — 20+ digitized portraits + an animated sprite,
every pixel a blit). Two things had been conflated:

1. **OFF-BY-ONE REGISTER DECODE (root cause of the phantom "0 blits").** The DMA register
   enum's index 0 is **`DMA_LRSKIP`**, not `DMA_COMMAND` — every prior read (and the scoping
   summary) silently dropped it. Correct indices: **`DMA_COMMAND=1`, `DMA_OFFSETLO=2`,
   `DMA_XSTART=4`, `DMA_YSTART=5`, `DMA_WIDTH=6`, `DMA_HEIGHT=7`, `DMA_CONFIG=15`.** A blit
   fires on a write where `register_map[regbank][offset]==1` (`regbank=(reg[DMA_CONFIG]>>5)&1`)
   with bit-15 set — i.e. **offset 1** (addr `0x01A00010` / mirror `0x01A80010`), NOT offset 0.
   Our old tap checked offset 0 (`DMA_LRSKIP`, always `0x0000`) and dismissed the *real*
   command writes at offset 1 as "OFFSETLO false positives." Correct decoder = exact MAME
   replication in **`docs/tools/blitexact.lua`** (use it everywhere; a base+reg0 tap misreads
   a working blitter as dead — as it did here). LESSON (add to donor-constant audit): a fork
   inherits the donor's ENUM ORDERING too — verify index-by-index against the header.

2. **CMOS/NVRAM-INIT BOOT GATE (real + benign — the part of the POST hypothesis that holds).**
   On a **virgin-CMOS first boot** UMK3 runs a factory CMOS-init/attract pass that legitimately
   does NOT blit: it spins an io/video-status busy-wait (reads `0x0187FF80/FFA0`, compares vs
   expected values in mainram, strobes the watchdog at `0x0187FFB0`), then expects the
   initialized CMOS to persist across a reboot. Proven causally — same script, same fresh
   `-nvram_directory`, no input, MAME persisting nvram between runs: **boot 1 (virgin) = 0 blits;
   boot 2 (persisted) = 57,089 blits**, the nvram file the ONLY changed variable. It is NOT a
   failing RAM/ROM checksum and NOT a reset loop (PC never near the `0xFFFFFExx` reset vector;
   security PIC read 17×, DCS sound 1× — neither is the stall).

**Two findings that carry into the core build:**
1. **CMOS is a hard boot gate — the core MUST seed + persist it.** Provide default-initialized,
   reset-persistent CMOS (MAME's nvram is DEFAULT_ALL_0 + persists on exit). Without it the core
   reproduces the virgin-CMOS io-poll idle and *looks* like it never boots. AND: a genuinely
   wrong ROM-load / memory-map / protection implementation would FAIL the self-test and present
   **identically** to this benign idle — so bring-up needs a discriminator (with seeded CMOS,
   does the io-status compare ever satisfy and blits start? yes → memory/ROM/protection sound;
   no → audit map constants). This is the user's POST instinct, correctly scoped.
2. **Measure the blitter at its OWN ports, not the CPU bus.** The trigger (DMA_COMMAND bit-15)
   is CPU-visible, but the blitter's actual gfx-ROM reads and VRAM writes are *internal* to the
   video device — invisible to a CPU-space tap. In our RTL the blitter is a separate module with
   its own SDRAM port, so bandwidth counters belong *there* (sim probes on the gfx-read/VRAM-write
   ports). CPU-side we can only count blit *commands* (57k/45s attract ≈ ~23 blits/frame, avg
   sprite small e.g. 16×15 — an ATTRACT floor; a fight is materially higher; peak still wants a
   mid-fight capture).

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

## N64_MiSTer strategy — mined 2026-07-06 (challenges the SDRAM/DDR3 split)
The N64 core (Robert Peip) is the canonical "impossible" MiSTer port; its memory playbook bears
directly on ours (sources: `N64.sv`, `DDR3Mux.vhd`, `SDRamMux.vhd`, `n64top.vhd` + Peip interviews).

**⚠️ It INVERTS our class-assignment.** N64 puts its bandwidth-critical main RAM (RDRAM) in **HPS
DDR3** and its write-once cartridge ROM in **SDRAM** — because RDRAM's per-frame demand exceeded the
16-bit SDRAM ceiling. By that logic UMK3's **32 MB gfx** (blitter re-reads huge sprites every frame)
is the **RDRAM analog** → candidate for DDR3; the **8 MB DCS ROM** (loaded once, read at audio rate)
is the **cartridge analog** → SDRAM. Our current plan is the reverse (gfx→SDRAM, DCS→DDR3). **This is
NOT a mandate to flip — it is a flag to decide EMPIRICALLY:**
- DDR3 is **shared** with Linux/ARM + the HDMI scaler, so it is NOT free bandwidth — N64 still hits
  random stalls (a few games crash) even after mitigation. Our ~44 MB/s must be discounted for
  scaler/Linux bus-theft.
- **If UMK3's real blitter demand fits under the DEDICATED, non-shared SDRAM ceiling, SDRAM is the
  safer, more deterministic home** (no scaler contention). N64 went to DDR3 only because it *didn't*
  fit. The deciding number is blitter bytes/frame (peak fight) vs SDRAM sustained vs DDR3-minus-scaler
  — which we still owe (needs a mid-fight capture; attract floor now measured at ~23 blits/frame).

**Patterns to adopt wholesale (documented in N64 RTL):**
- **One central arbiter, fixed strict priority, one write FIFO per producer** with nearfull
  backpressure; reads burst up to **255 beats**; **no data cache**. UMK3 priority: blitter sprite-fetch
  (deadline: finish before scanout) > DCS audio DMA (soft-real-time) > CPU/CMOS/service.
- **Run the external-memory interface at 2× the functional clock** to absorb shared-bus contention
  (proven N64 countermeasure).
- **BRAM only for tiny scratchpads + DEEP rate-matching FIFOs**, never a sprite/texture working-set
  cache (won't fit ~690 KB; N64 streams textures from RDRAM per-primitive with a 4 KB TMEM). Our BRAM:
  palette + VRAM line-buffer + a deep FIFO on every external producer/consumer (currently under-budgeted).
- **Pack gfx for the bus width + fetch in long contiguous bursts** (a 64-bit DDR3 beat = 8 useful bytes
  only if the burst returns contiguous pixels; burst efficiency often dominates achievable bandwidth).
- **9th-bit split trick** (park an odd-width side-channel in SDRAM with its own FIFO) — hold in reserve
  IF the Wolf gfx word has a separately-timed priority/attribute/Z channel (check at the video fork).

(N64 dev-methodology mining — reference-emulator state-diffing, staged bring-up — was requested but that
agent returned stub output; re-mine separately. Our MAME-diff method is the same family.)

## ★ MEMORY PARTITION DECISION (2026-07-06 — measured demand + RTL ceilings, adversarially verified)
This SUPERSEDES the speculative "gfx→SDRAM, DCS→DDR3" plan below. Grounded in a measured MAME blit
profile + a cycle-level read of the core's actual SDRAM RTL.

**DEMAND (measured, exact Wolf `dma_w` decode):** peak heavy full-screen scene ≈ **145 MB/s** SDRAM
traffic, **framebuffer-dominated**: VRAM write **97** (16bpp, 1 word/px, *write-only* — confirmed, not
RMW) + raster read **11** + gfx-ROM read **37** (bpp 4–6). Verify pass found **autoerase adds ~28 MB/s**
the tap didn't count → **real heavy demand ≈ 170 MB/s**. Running-fight peak still uncaptured (bounded by
the same full-screen-redraw physics; a fight only *raises* it, which strengthens this decision).

**CEILINGS (from the RTL, verified):**
- One **MT48LC16M16, 16-bit @ 96 MHz** (`pll.v`, `yunit_top.sv`) → raw **192 MB/s**.
- **As wired today = ~18–21 MB/s.** The stock `sdram_stock.sv` is `BURST_LENGTH=3'b000` (single-access,
  line 45) through a grant-held arbiter + sequential adapter ≈ 10–11 clk/word, zero pipelining. **8× short
  — must be replaced regardless of partition.** (SmashTV survives it only because it keeps VRAM in BRAM
  and puts just cold ROM on SDRAM.)
- **With a proper bank-interleaved page-burst controller ≈ ~120 MB/s** realistic on this short-burst,
  3-stream, RMW-contended, scale-strided workload (defensible; the 130–155 top end is optimistic).
- **HPS DDR3:** 64-bit core port, ~600 MB/s reliable for *bursted sequential* reads (up to ~950 with an
  N64-style 2× clock + deep FIFO) — but only **~150–350 MB/s for short-random RMW, and this repo already
  measured RMW-over-DDR dropping ~75% of pixels**. Shared with the HDMI scaler (~250–400 MB/s) + Linux.

**VERDICT — one 16-bit SDRAM cannot host everything** (170 MB/s demand vs ~120 MB/s best-case ceiling =
deficit). **Split by PERSONALITY, not size → Partition C:**

| Region | MB/s | Pattern | HOME | Why |
|---|---|---|---|---|
| **VRAM / framebuffer** | ~108 (+28 erase) | short, per-pixel, latency-critical, per-frame deadline | **dedicated SDRAM** | zero scaler/Linux contention, deterministic; it's the hog AND latency-critical → keep it on the private low-latency bus |
| **gfx sprite ROM** | ~37 (read) | read-only, row-contiguous (flat unpack), burst-friendly, cold | **HPS DDR3** | <5–10% of DDR3's reliable budget; contention-tolerant; frees SDRAM |
| **DCS ROM** (8 MB) | low | cold read | **HPS DDR3** | already planned; trivial alongside gfx |

**Key insight (opposite of the naive N64 reading):** the bandwidth *hog* is the **framebuffer**, not the
gfx ROM — and the framebuffer is *also* the latency-critical one, so it KEEPS the dedicated SDRAM and the
small, cold, burst-friendly **gfx emigrates to DDR3**. Putting the frame-critical framebuffer on the
shared DDR3 (Partition B) is the one mistake this architecture cannot absorb (75%-pixel-drop RMW risk).

**MANDATORY companions (not optional):** (1) replace the stock controller with a bank-interleaved burst
controller (21 → ~120 MB/s); (2) **widen gfx fetch to 2 B/word** — `G_SRC`/`G_CGFX` read a word and use 1
byte (`yunit_sdram_arb.sv:117-118`) = 50% waste; (3) line-buffer the raster read + deep write-FIFO the
blitter writes to keep the SDRAM path burst-shaped. **Reserve:** 2×-clock the dedicated SDRAM (N64 play)
→ ~2× ceiling, if C + (1)-(3) still can't hold the framebuffer.

**Cheapest next measurement (do before controller effort):** re-run the existing deterministic `dma_w`
tap over a *captured 2-player fight* (large scaled sprites, fatality, Shao Kahn stage) — resolves the one
open variable (true peak = 145 or 200+?) and decides whether the 2×-clock becomes mandatory vs reserve.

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
