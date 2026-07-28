# HANDOFF — Open Ice "black ice" (Wolf unit)

**State 2026-07-27.** Commit `2204d0c`. Not fixed-and-confirmed; one credible root cause,
five eliminated, and a build flow that can now refuse a bad image. **Not flashed.**

## Symptom (cabinet, user-reported)

> "only the rink ice sprites are missing. everything else in the game draws fine."
> "it is an empty ice rink at the start of the deterministic face off."

Every Open Ice / Wolf-unit build has shown this.

## Leading root cause — NOT CONFIRMED

**The rink is the only 8-bpp blit in the game.**

- `midtunit_v.cpp:665` — `image bpp (0=8)`. Rink command `0x8023` → bpp field `0` → **8 bpp**.
  Sprites are `0xC002`/`0xC082` → field `4` → 4 bpp.
- `wolf_dma.sv:847` — `assign src_stream = src_active && (bpp_c == 4'd8);`
  The source-streaming path is enabled **only** at 8 bpp, so the rink is its **sole consumer**
  in the whole game. Every sprite bypasses it.
- `wolf_gfx_ddr_top.sv:395,436` — `src_stream` drives `stream_prefetch_w` and raises the
  prefetch threshold (`src_stream ? 3 : 2`).
- **The defect fixed there this session:** `cg_safe_w` could remain false for an entire source
  run (measured: never acked in 5,000 cycles; 25 cycles after the fix). Fourth instance in this
  family of *a predicate that a legal transition makes permanently false* (NARC B_DRAIN livelock,
  Wolf flip-drain discard, this, Open Ice DMA queue-count underflow).

This is the only mechanism found that makes **exactly one object class** fail while the rest of
the frame renders normally. **Confirming evidence would be a cabinet showing ice — nothing less.**

`dcs_safe` in the same module carries the **same structural exposure** and is deliberately
UNCHANGED: its starvation has never been measured. Flagged for a separate, gated fix.

## Eliminated — do not re-investigate (all by direct gospel diff, no cabinet, no Quartus)

| Suspect | Verdict | Evidence |
|---|---|---|
| Width-clamp arithmetic | cleared | identical to `midtunit_v.cpp:492-493`; signed both sides, so negative width draws nothing in MAME too |
| Large `endskip` blanking the rink | cleared | measured `LRSKIP=0x01CC`(460), width 860 ⇒ `we_lim = +400` visible, 192 rows |
| LRSKIP start/end split decode | cleared | matches `:789/:790/:794/:795`, all four assignments |
| DMA register enum ordering | cleared | `wolf_pkg.sv:42` — LRSKIP=0, COMMAND=1 (T-unit/Wolf order, **not** Y-unit's) |
| Control-register bit layout | cleared | `videobank = bit 11` on Wolf vs **bit 5** on T-unit; already correct in `wolf_mem.sv:23` |
| bpp `0 ⇒ 8` conversion | cleared | `wolf_pkg.sv:104-110 dma_bpp()` |
| Y-unit `sel_front` scanout defect | closed | absent from Wolf's 856-line copy of `stv_vram_ddr_top.sv`; also retracted by Y-unit |

## Dead hypotheses I published and had to retract — read before reviving one

1. **"Per-page background / page-flip"** (`YSTART` alternating 506/252). **REFUTED BY MY OWN DATA.**
   I read `head -12` of a 200-record log and generalised. `YSTART` takes many values
   (101, 114, 129, 135, 136, 144, 164, 169, 181, 187…).
2. **"`HHD.ASM:384 do_rink` is the routine that draws it."** It is not. `do_rink` issues 192
   separate `[1,400]` blits at cmd `0x8022`; MAME executes **one** `860×192` blit at `0x8023`
   via the generic dispatcher at `pc=FF808260` (that pc also issues 14×19 sprites, so it does
   **not** identify the rink — geometry and command do).
3. **"`cmd==0x8023` identifies rink blits"** was a *guess* off the literal `0x802301CC` in the
   source. It happened to be right, but I could not show it at the time and briefly retracted a
   correct result. Register indices 6/7 were later validated against a known case
   (a `400×2` fill reading `w=400 h=2`).

## Reproduce the gospel

```bash
OPENICE_SECONDS=150 bash sim/run_openice_rink_lrskip.sh
```
`sim/probe_openice_rink_lrskip.lua` triggers on the rink's **source-derived signature**, and
carries vacuity guards that distinguish "no DMA writes", "no command triggers" (wrong register
ordering) and "never reached the draw" — none may read as a negative result.

## BUILD FLOW — the half that would have shipped a bad image

**`quartus_sta` exits 0 when timing fails.** It reports slack; it does not judge it. Its exit code
answers *"did I run"*, not *"does this close"*.

`RC-20260727-1509` was assembled at **setup −0.031, TNS −0.231, on the core clock**
(`emu|pll…gpll…divclk`) and passed **every** freshness and provenance check —
`SHA256 c67b56f7…`, RBF 78 ms after its own assembler log, `VERDICT: FRESH`.

> Provenance answers *"is this image what we built"*. It cannot answer *"should we have built it"*.

Fixed in `2204d0c`:
- `quartus/check_timing.sh` — judges the STA log on two independent signals. Validated three ways
  against the **real failing log** (FAIL), a clean log (PASS), and a 5-byte log (**INCONCLUSIVE** —
  an empty log must never read as clean).
- `build_hw.sh` runs it **between sta and asm**, so a timing failure yields **no RBF at all**.
  Protection by ordering, not by remembering.
- `run_stage()` reads `${PIPESTATUS[0]}`. All four stages previously returned *tail's* status, so a
  dead stage could still produce an image.

## Next steps, in order

1. **Re-fit** (needs the shared box; Wolf is third by commitment behind T-unit and NARC):
   ```bash
   bash ./quartus/build_hw.sh OPEN_ICE=1,USE_DDR3_GFX=1,USE_DDR3_VRAM=1 Arcade-OpenIce-RC2-20260727
   ```
   −0.031 should close on a re-fit. **If it does not, that is a real constraint problem — do not
   widen a constraint to make it green.**
2. `bash quartus/verify_rbf.sh releases/Arcade-OpenIce-RC2-20260727.rbf` → then flash.
3. **On the cabinet: does the rink draw?** That is the confirming measurement; there is no
   simulation substitute.
4. **If still black** — instrument `src_stream` / `cg_safe_w` on silicon via a screen-as-LA
   overlay (latch whether `cg_safe_w` ever asserts during the 8-bpp run). Build the overlay
   **only then**, and against the flashed tree, or it cannot explain that image's behaviour.

## POST-SHIP: `no_rw_check` on a video-read palette RAM (Gladiator, 2026-07-27)

**Deliberately NOT fixed before the cab test** — changing it would invalidate the image
under test and confound the ice measurement. Do it after the rink question is answered.

`(* ramstyle = "no_rw_check" *)` is a PROMISE to the fitter that no address is read and
written in the same cycle. Break it and Quartus selects
`READ_DURING_WRITE_MODE_MIXED_PORTS = DONT_CARE`, whose output it documents as
**UNDEFINED** — while Verilog models it as deterministic old-data.

> **No Verilog bench can exhibit this, because the language defines what the hardware
> leaves undefined.** You only see it by reading what the FITTER chose.

That makes it a silicon-only class alongside CDC-the-STA-never-timed (P0019) and
reset-held-across-`ioctl_download` (P0022). Every sim gate here is structurally blind.

19 hits in this tree. Most are safely single-ported (jt51 FIR, sound ROM, DCS program/data,
prefetch line cache). The live one:

- **`rtl/wolf/wolf_palram.sv:38`** — a DEDICATED VIDEO READ PORT (`raddr`/`rdata`) and a
  CPU write path into the SAME `mem` array. Video reads a palette entry every pixel; the
  CPU writes palette during active display (fades, colour cycling). Same address, same
  cycle, reachable.
- **`rtl/wolf/wolf_mem.sv:325`** (`pal`) — carries the hint justified as *"the field engine
  never reads+writes the same entry in one cycle"*. That is an argument about the **DMA
  only**; the video read port is not mentioned.

**The process defect is the more transferable one** (Gladiator's refinement): a
justification was written against ONE consumer and silently inherited when a SECOND
consumer was added. That recurs in cores where the attribute is currently correct. So run
the audit as **"list every port on this array and name the one the justification covers"**,
NOT as `grep no_rw_check`.

STATUS: candidate, NOT confirmed. Gladiator has reachability (36,705 text writes during
active display), the fitter's documented-undefined choice, and a matching symptom layer —
but no cab measurement showing garbage returned. Their cab test settles it, and a REFUTATION
is worth as much here: it would mean `DONT_CARE` is benign on Cyclone V for this access
pattern and all 19 hits can be left alone rather than churned.

## Shared-resource protocol (learned the hard way today)

- The Quartus revision is named `Arcade-SmashTV` in **three** sibling trees. **The command line
  carries zero ownership information.** Identify a build by walking to the PARENT pid, or by the
  owner file at `/tmp/fpga_quartus.lock/owner`.
- **Read the owner file, confirm it is yours, THEN delete — as two separate calls.** I ran
  `cat owner ; rm -rf lock` as one command and deleted T-unit's live lock; the check printed after
  the delete it was meant to gate. Restored in 46 s, disclosed immediately.
- `stv_vram_ddr_top.sv` is **2111 / 1464 / 856** lines in NARC / Y / Wolf. Cite `file:line` **plus
  the tree plus the quoted line text**, or the reference is noise.
- Liveness ≠ existence: sample CPU-time delta to prove a fit is *progressing*, not merely alive.
