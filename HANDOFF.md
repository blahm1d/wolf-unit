# HANDOFF — Arcade-SmashTV_MiSTer (for the next instance)

Read `STATUS.md` first (source of truth), then this. Entry order:
`STATUS.md` → `docs/HARDWARE-REFERENCE.md` (Y-unit chip/mem/video/sound spec) →
`docs/pram0d/NOTES.md` (methodology + MAME-first rule) → this handoff.

**Methodology rule (load-bearing): MAME is the source of truth. Read the driver
(`docs/mame-ref/`), build to spec. Sim probing is to VERIFY against MAME, not to
DISCOVER behavior. Don't spin out reverse-engineering in sim.**

---

## ★★★ FIRST FRAME RENDERED (2026-07-05)

The integrated core — **real birdybro TMS34010 + yunit_memsys (blitter) + fast-forward** —
boots and **draws the Smash T.V. "CHECKING ROMS" attract screen into VRAM**;
`sim/tb_yunit_frame.sv` dumps VRAM+palette and `sim/render_frame.py` renders it. It
**matches MAME's reference** on box-grid layout, tile positions, and colors (green/gray/red).
Getting here took **four real TMS34010 core bugs found+fixed+verified against MAME** (the
"first shakedown" STATUS.md predicted). All are documented in `rtl/tms34010/PATCHES.md`
and committed on the core branch `yunit-local-patches`:
- **P0003** — `ANDI` immediate is one's-complemented (`ALU_OP_AND`→`ALU_OP_ANDN`). Every ANDI was wrong.
- **P0004** — `JRP` condition code `0001` is P (`~N&~Z`), was mislabeled `CC_LO`/`st_c`.
- **P0005** — `SRL/SRA` **K-form** encodes count as `32-K` (2's-comp); core passed raw `k5`.
- **P0006** — `PIXBLT` with `ΔX=0`/`ΔY=0` must no-op; core underflowed → 65536-row hang (blank tiles).
- **P0007** — `MOVK`/`ADDK`/`SUBK` constant field 0 encodes **32** (was treated as 0). `SUBK 20h`
  (subtract 32) in the char→glyph lookup subtracted 0 → wrong glyph index. Fixed the glyph
  *lookup* (SADDR matches MAME's `fff55ab8`).
- **yunit_mem VRAM write fix (wrapper, not core)** — the R_VRAM write always wrote a full 2-pixel
  34010 word, ignoring the field bit-offset/size. The PIXBLT binary color-expand writes ONE 8-bit
  pixel per mem op (psize=8), so it corrupted the neighbouring pixel (rendered ≈ `src[N] | src[N+1]`).
  Solid fills (boxes) hid it; text was garbled. Fixed: `sz<=8` writes only the addressed pixel.
  **After P0007 + this fix the attract text renders CRISPLY and matches MAME's font/layout exactly.**

**Method that found each:** run the fast-forwarded boot in Questa → hit a hang/wrong output →
disasm the loop (unidasm) → trace the same code in MAME with `tracelog` register annotations →
diff our sim's regs against MAME's golden values → the divergent instruction is the bug. Repeat.

**Open follow-ups:**
1. **`CUSTOM CHIP U99 BAD` next gate** — TEXT IS NOW CORRECT (P0007 + the yunit_mem VRAM fix);
   this is the LAST delta from MAME and it's game-state, not rendering. Our self-test reads
   `CUSTOM CHIP U99 BAD` where MAME (real POST) shows `CHECKING ROMS`. U99/U33 = the Williams custom
   DMA/video chip; the game's self-test exercises it and our blitter/DMA emulation doesn't pass
   (or the fast-forward's faked POST leaves inconsistent state). The game then (`fff48ee0`) checks
   SP and, if OK, `JA FFE0F8A0h` → **proceeds to the main code** (`fff48fd0` reads inputs
   `@0x01C00000`). NEXT: diagnose the custom-chip check vs MAME (MAME-diff method) — likely a
   blitter-output detail or a fast-forward artifact — then run past the delay loops (they're
   `MOVI big,B6; DSJS B6` — patchable like the POST fast-forward) to reach attract/gameplay.
2. **Palette fold:** MAME addresses palette pens as `(write_offset & 0x0FFF)` (4096 pens);
   `yunit_mem` stores the palette **unfolded** (0x2000 words), so the game's writes to
   `0x01810000+` (offset `0x1000`) don't alias to pens 0+. `render_frame.py` folds in
   software; **fix properly** by masking the palette write index (or the video read index)
   with `0x0FFF` (i.e. PAL_WORDS effectively 0x1000). Then a hardware render is faithful.
3. **Wire `yunit_video` at the system level:** add VRAM + palette READ ports to `yunit_mem`
   (like the `fb_*` write port) and connect `yunit_video`; today the frame is dumped + rendered
   offline. Then real streaming RGB.
4. More core bugs may surface further into attract/gameplay — keep using the MAME-diff method.

---

## TL;DR — where we are (2026-07-04, updated PM)

The open TMS34010 (birdybro, MIT) + my Y-unit wrapper **boots real Smash T.V. code
under Questa**. **The "stall" was a MISDIAGNOSIS — there is no hang.** The loop at
`0xfff4edd0–0xfff4f150` is the normal **power-on RAM/VRAM test** (23 descriptors) +
**GFX-ROM checksum**. It is finite; MAME sails through it into attract mode; our sim
marches through the **identical descriptors, in the same order, with the same counts.**
The TB just never ran long enough — the full memory test is ~140M cycles and the TBs
cap at 0.1–2M. `max_pc` "stuck" at `fff4f150` is exactly the signature of a
*progressing-but-unfinished* test (the exit `fff4f160` is reached only once, at the end).

**What the MAME debugger session established (2026-07-04):**
- MAME **is installed now** (`C:\tools\mame\mame.exe`, 0.280; `unidasm.exe` too).
  The HANDOFF's "neither installed" note is stale.
- Disassembled the loop with `unidasm -arch tms34010`: it's LFSR-fill + read-back-verify
  over a descriptor table (`A14 += 0x90`/entry; `A9 = (end-start)/stride + 1`).
- **Golden descriptor list from MAME** (start `A12` / count / stride):
  `01800008/0x1000/16`, `01800000/0x1000/16` (palette), then `00000018,10,08,00,…/0x10000/32`
  (main RAM), `01000000..0100000C/0x10000/16` (VRAM), etc. Our sim matches all measured.
- **Found + fixed + verified a real CPU bug** while measuring: **ANDI immediate was
  not complemented** (see below / P0003). It does NOT cause the (non-)stall, but it
  corrupts every `ANDI` → wrong field sizes, and would wreck in-game palette/blitter/
  sprite field ops. Now fixed and MAME-matched.

**MAME recipe (non-interactive, works headless):**
```
mame smashtv -rompath "D:\deck\fpga\smash tv\roms" -debug \
  -debugscript dbg.txt -seconds_to_run N -nothrottle -video none -sound none -window
# dbg.txt:  trace out.tr,0,,{tracelog " ;A9=%08X A11=%08X",a9,a11}
#           go
```
`-seconds_to_run N` auto-exits cleanly (no GUI interaction). Loop-collapse keeps the
trace tiny. Register names: `pc a0..a14 b0..b14 st sp`; memory `w@<bitaddr>`.

---

## THE REAL NEXT STEP — Phase 2 (the stall is closed)

The RAM test/checksum is normal boot POST; it passes on hardware in a fraction of a
second (full clock). It is only a *sim-time* nuisance. Two ways to get integrated sims
past boot quickly (pick one; don't burn 140M Questa cycles):
- **Fast-forward the POST in sim:** shrink the tested region in a sim-only descriptor,
  or add a TB hook that force-advances past `fff4f150`/the checksum. HW keeps the real test.
- Or just accept it and gate Phase-2 work on the *targeted* TBs (`tb_yunit_ramtest`
  proves the march; you don't need the whole test to finish to build video/IRQ).

Then proceed to **Phase 2** exactly as the section below ("After the stall is cracked")
describes — DPYINT/LINT1 wiring, DMA, video scanout, first frame vs MAME. The MAME
debugger recipe above is now your golden-reference generator for every phase.

**The ANDI fix (P0003) is the headline core result** — re-verify it survives any
`git -C rtl/tms34010 pull` (grep `P0003`). Consider upstreaming to birdybro.

### Debug artifacts left in sim/ (reusable)
- `tb_yunit_ramtest.sv` — logs each fill sweep's [start..end]/count/stride; diff vs
  MAME's golden descriptor list. `+MAX_CYCLES=<n>`.
- `tb_yunit_fsprobe.sv` — field-size / EXGF / regfile probes (has hardcoded cycle
  windows; it's a scratch probe, keep for reference).
- `tb_yunit_boot.sv` — fixed a pre-existing declare-after-use (`gfx_reads`) that broke
  it under 25.1std; PASSES again.

---

## What is BUILT and VERIFIED

| Block | File | Status |
|-------|------|--------|
| TMS34010 CPU | `rtl/tms34010/` (vendored birdybro MIT, commit 39c7aaf) | boots + runs 2.8M instrs, 0 illegal ops |
| Reset-vector read (**P0001**) | `rtl/tms34010/PATCHES.md` | ✅ verified (boots to 0xFFE0F5C0) |
| Decl-hoist for FSE 25.1std (**P0002**) | `PATCHES.md` + `patches/hoist_p0002.py` | ✅ compiles clean |
| Memory controller | `rtl/yunit/yunit_mem.sv` | ✅ Icarus `tb_yunit_mem` 9/9 (field RMW). Backs ROM+RAM+**VRAM(byte-lane)+palette+CMOS**; CONTROL videobank captured. DMA/INPUT/PROT/SOUND regs still stubbed. |
| Sprite DMA blitter | `rtl/yunit/yunit_dma.sv` | ✅ Icarus `tb_yunit_dma` 6/6 (not yet wired into the integrated core) |
| Boot integration TB | `sim/tb_yunit_boot.sv` | ✅ PASS (boots, escapes delay loop, runs clean) — the stall is beyond its gate |
| CVSD sound board | `rtl/sound/williams_cvsd/` (darfpga) + `rtl/sound/jt51/` | vendored, NOT wired (see below) |

**yunit_mem VRAM note:** implements MAME `vram_r/vram_w` byte-lane exactly
(midyunit_v.cpp:134-161): each 34010 word = 2 pixels (`offset*2`), videobank
(CONTROL bit5) selects pixel vs palette-base plane; `dma_palette` tied 0 until the
blitter is wired. `vram` is 0x40000 pixels; `pal` is **0x2000** words (region size,
not the 4096 color count — sizing it 4096 dropped upper-half writes). NOTE: the
array named `nvram` (not `cmos` — `cmos` is a reserved Verilog gate-primitive
keyword; this bites you if you re-add it).

---

## Toolchain / environment (critical)

- **Integrated core sim = Questa FSE 25.1std** (Questa 2025.2) at
  `/c/altera/25.1std/questa_fse/win64`. Wrapper unit tests = **Icarus 12**
  (`sim/run.sh <tb>`). Icarus CANNOT compile the core (SV struct-literals).
- **Questa compile flags (mandatory on 25.1std):** `vlog -sv -svinputport=var`
  (typed ANSI ports) + the **P0002 decl-hoist** baked into the core (re-apply after a
  `git -C rtl/tms34010 pull`; see PATCHES.md). No `-suppress`.
- **License:** free FSE license at `C:\altera\LR-175212_License.dat` (fuller eval) and
  `LR-175213`. `SALT_LICENSE_SERVER` must point at them; the bogus
  `LM_LICENSE_FILE=C:\nolicense.dat` was removed (User scope). ⚠️ **License is
  dated 04-Jul-2026** — `vsim` fails "start date in the future" if the system clock is
  before 04-Jul. Set the clock ≥ 04-Jul (needs admin) to run Questa sims.
- **Run the boot sim:**
  ```
  export SALT_LICENSE_SERVER='C:\altera\LR-175212_License.dat;C:\altera\LR-175213_License.dat'
  cd sim; rm -rf work; $Q/vlib work
  $Q/vlog -sv -quiet -svinputport=var <pkg> <all rtl/tms34010/rtl/**/*.sv> \
          ../rtl/pkg/yunit_pkg.sv ../rtl/yunit/yunit_mem.sv ../rtl/yunit/yunit_dma.sv tb_yunit_boot.sv
  $Q/vsim -c -do "run -all; quit -f" tb_yunit_boot
  ```
  (or `sim/run_questa.sh tb_yunit_boot`, which finds Questa + sets flags + unsets the
  bogus license var). `sim/build/smashtv_maindata.hex` is generated from the user's
  `smashtv.zip` (regen script in the git history of the sim dir; ROM data is gitignored).

---

## Phase 2/3 path — CORRECTED BY MEASUREMENT (2026-07-04 MAME session)

⚠️ **The old "DPYINT/LINT1 interrupt-first" plan is WRONG for Smash T.V.** Measured
in MAME (18 s of attract, whole trace):
- **Zero `EINT`, one `DINT`** — the main 34010 **never enables maskable interrupts**.
- It **never programs** DPYINT / INTENB / the video-timing regs (HESYNC..VTOTAL). The
  only 34010 I/O regs touched are **CONVDP (`@C0000140`, 332×)** and CONTROL (`@C00000B0`,
  1×) — both blitter/setup, not timing.
- `midyunit.cpp` asserts **no interrupt line on the main CPU** (only the *sound* CPU
  gets an NMI from the sound latch). The Y-unit uses **external video timing**, and the
  game loop is a **poll-driven blitter draw loop**, not interrupt-driven.
- **Frame/blitter sync = poll `DMA_COMMAND` bit 15.** The game writes a blit command
  (bit 15 set = go/busy), then polls `dma_r` (`0x01A80000`, the `0x01A00000` mirror)
  until bit 15 clears. MAME: `midyunit_v.cpp:372` `m_dma_register[DMA_COMMAND] &= ~0x8000`.
  **`yunit_dma` already implements this exactly** (`reg_rdata` returns `{busy_r, cmd[14:0]}`
  for DMA_COMMAND; set on trigger, cleared on done). Its `blit_irq`/LINT1 output exists
  but the game ignores it. So **no CPU interrupt wiring is needed to render.**

So the real Phase 2/3, in order:

0. **Sim fast-forward past the ~140M-cycle POST** (Task #5) so an integrated TB reaches
   the draw loop (`~0xFFF4FC40`, the sprite-list walker) quickly. HW keeps the real POST.
1. **Wire `yunit_dma` into the integrated core** — ✅ **BUILT + Icarus-verified 2026-07-04**
   as `rtl/yunit/yunit_memsys.sv` (wraps `yunit_mem` + `yunit_dma`, presents the CPU mem
   interface): routes DMA region (`0x01A00000`, mirror `0x01A80000`) → blitter regs with a
   2-cycle ack FSM; `yunit_dma.fb_*` → new VRAM write port on `yunit_mem`; `DMA_PALETTE` →
   `yunit_mem.dma_palette`; `src_*` exposed as ports (external gfx ROM). `tb_yunit_memsys`
   (bus-driver, no core → Icarus) PASSES: programs a blit, triggers via COMMAND bit15,
   polls to done (the game's exact sync), verifies VRAM — solid fill (mode 0xF) + gfx copy
   (mode 0x3). **Remaining for this step:** (a) swap `yunit_mem`→`yunit_memsys` in the
   integrated boot TB (Questa) so the REAL CPU drives it; (b) a gfx-ROM source (extract +
   1-byte/pixel unpack from the user's smashtv.zip); (c) handle CPU reads of the gfx window
   `0x02000000` (`gfxrom_r` packing) for the boot checksum — currently returns 0.
2. **`yunit_video` scanout** — ✅ **BUILT + Icarus-verified 2026-07-04** (`rtl/yunit/yunit_video.sv`,
   `tb_yunit_video`): VRAM word → `pen_map6 {w[11:8],w[15:14],w[5:0]}` → palette (xRGB1555) →
   `pal5bit` RGB888, in raster order, with external video timing (ours). 3-stage read pipeline
   (vram_rdata + pal_rdata + output reg); de/sync delayed to match. Geometry parameterized —
   **Smash T.V. = SLOW/stdres** (midyunit.cpp:1238 "slow==smashtv"; VRAM 512 cols, coladdr wraps
   `0x1ff`; set_raw stdres visarea). Test proves the pen/palette/RGB pipeline (white/black/RGB).
   **Remaining for the first-frame gate:** add a VRAM + palette READ port to `yunit_mem` and wire
   `yunit_video` to them at the system level; get the real game to draw an attract frame into
   VRAM (needs the fast-forward + gfx source above); dump the frame and diff vs a MAME
   `-seconds_to_run` attract screenshot. Display start = VRAM row 0 (game leaves DPYSTRT at reset).
**★ PROGRESS 2026-07-04 (fast-forward + current blocker):**
- ✅ **Sim fast-forward WORKS** (Task 0 above): one-word sim-only ROM patch — word @`0xfff4ebf0`
  (RAM-test/checksum routine entry, normally `0x0550` SETF) → **`0x0135` EXGPC B5** makes the
  POST return immediately with B0=0 (no errors). `sim/build/smashtv_maindata_ffwd.hex` +
  `sim/tb_yunit_ffwd*.sv`. Boot now reaches palette-init (`fff4f6f0`) @cyc 2094 and VRAM-clear
  (`fff505xx`) @cyc 2694 instead of ~140M cycles. The POST routine is called via `EXGPC B5`
  (`fff47ef0: MOVI FFF4EBF0h,B5; fff47f20: EXGPC B5`), caller `CLR B0` first — so the skip is clean.
- ⛔ **NEXT BLOCKER (pinned): a line-draw routine at `fff4fa60` gets garbage endpoints.** After
  the VRAM clear the game reaches a DRAV/CMPXY line loop (`fff4fa60: DRAV A2,A0` / `fff4fa70:
  CMPXY A0,A1` / `JRNN`+`JRNE`) that never terminates (PC pinned cyc 1M–3M, 0 blits). MAME draws
  **144 lines** here fine. Golden vs ours at `fff4fa70`: A1=`000F0186` (both ✅); **A0=`000F0006`
  (MAME) vs `000FFDBC` (ours)** — A0.Y ✅ but **A0.X garbage**; **A2=`00000001`/+1 (MAME) vs
  `0000FFFF`/−1 (ours)** — step negated (a *consequence* of CVXYL(garbage A0)→wrong CMP/NEG at
  `fff4f9c0–fa10`). So the root is **upstream**: the caller computes A0.X wrong. **Two hypotheses
  to check next (MAME method, like the ANDI P0003 hunt):** (a) a 3rd core bug in the A0.X
  computation — trace MAME back to where A0 is set for these lines and diff vs our sim; (b) the
  fast-forward skipped a POST side-effect the coords depend on — validate by a *shrink-descriptor*
  fast-forward (run the test on tiny regions instead of skipping) and see if A0.X comes out sane.
  This is the gate before "first frame": once the game draws correctly, wire `yunit_video`'s
  VRAM+palette reads to `yunit_mem` and dump a frame vs a MAME attract screenshot.
  - **REFINED root cause (strong lead): A0 is read from a ROM coord table via MIXED field
    sizes.** MAME's line-setup caller (`fff4dbb0`): `MOVI FFF50620h,A9` then
    `MOVE *A9+,A2,0` (FS0=**16-bit** → A2=`0x0202`, A9+=16), `MOVE *A9+,A0,1` (FS1=**32-bit**
    → A0=`0x000F0005`, A9+=32), `MOVE *A9+,A1,1` (FS1=32 → A1=`0x000F0186`). The ROM table
    @`0xFFF50620` (verified: words `0202 0005 000f 0186 000f ...`) is correct and shared, and
    A1 reads right in our sim — but A0.X is garbage. So the suspect is the **16-bit A2 read's
    pointer post-increment or the FS0/FS1 field size** (if A9 advances by the wrong amount
    after the FS0=16 read, the FS1=32 A0 read lands at the wrong bit offset → wrong low-16).
    This is the SAME field-size family as the ANDI bug (P0003) — the `*Rs+,Rd,F` field-load
    pointer step is `A0005` (STATUS.md high-risk #2). **BUT one clue complicates the simple
    pointer-step theory: A1 reads CORRECTLY (`0x000F0186`) from the table, and A0.X=`0xFDBC`
    is NOT any value in that ROM region** (`0202 0005 000f 0186 000f 0202 0186 000f`). So A0's
    low-16 comes from a *different* source — either our sim reaches the line-setup via a
    different path/caller than MAME's `fff4dbb0`, or A0 is a stale/miscomputed value. **Next
    (working probe): confirm whether our sim even fetches `fff4dbb0`/`fff4dc00`; if yes, dump
    A9+mem_size+mem_rdata for the three table reads and diff vs MAME (16@..620, 32@..630,
    32@..650); if no, trace where our A0 actually gets `0x...FDBC`.** (Scratch probe TBs
    `tb_yunit_ffwd2`/`tb_yunit_tblread` had a finicky inject that printed nothing — the
    heartbeat not firing suggests the injected always-block was malformed; re-do cleanly.)

3. Inputs (`0x01C00000` `input_r`) / CMOS (`0x01400000`), then **sound**:
   `rtl/sound/williams_cvsd/williams_cvsd_board.vhd` (6809+jt51+hc55564+PIA; map == Y-unit)
   — adapt ROM banking to Smash T.V.'s `sl2` sound ROMs, wire the sound latch
   (`0x01E00000`) → `sound_select`/`sound_trig`. ⚠️ GPL.
4. Template_MiSTer `emu` wrap + SDRAM + MRA, Quartus build, DE10-Nano hardware.

**Y-unit peripheral map (from `midyunit.cpp:186-194`, the build-to spec):**
`0x00000000` VRAM · `0x01000000` mainram · `0x01400000` CMOS · `0x01800000` palette ·
`0x01A00000`(+mirror `0x080000`) DMA blitter · `0x01C00000` inputs · `0x01C00060`
protection/cmos-enable · `0x01E00000` sound · `0x01F00000` control · `0x02000000` gfx ROM ·
`0xFF800000` maindata ROM.

## Licensing summary
birdybro TMS34010 = MIT; jt51/darfpga/6809 = GPL → **whole core is GPL** (open, fine
for the anti-paywall goal). MAME behaviour only (no MAME code copied). No ROM data shipped.
