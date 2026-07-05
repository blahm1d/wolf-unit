# HANDOFF — Arcade-SmashTV_MiSTer (for the next instance)

Read `STATUS.md` first (source of truth), then this. Entry order:
`STATUS.md` → `docs/HARDWARE-REFERENCE.md` (Y-unit chip/mem/video/sound spec) →
`docs/pram0d/NOTES.md` (methodology + MAME-first rule) → this handoff.

**Methodology rule (load-bearing): MAME is the source of truth. Read the driver
(`docs/mame-ref/`), build to spec. Sim probing is to VERIFY against MAME, not to
DISCOVER behavior. Don't spin out reverse-engineering in sim.**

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

## After the stall is cracked — the remaining Phase 2/3 path (build-to-MAME-spec)

The interrupt/video-timing wiring I researched but did NOT build (it was premature —
the game stalls before arming interrupts). When you get past the stall, this is next:

1. **DPYINT** (frame heartbeat): instantiate `rtl/tms34010/rtl/video/tms34010_video.sv`
   (standalone; ports read — feeds timing regs → `dpyint_pulse`). Wire its timing-reg
   inputs from io_reg[HESYNC..VTOTAL,DPYINT], clock it (functional: core clk; real:
   pixel clk), route `dpyint_pulse` → a new `di_set` on `tms34010_io_regs` that sets
   `INTPEND.DI` (bit 10), mirroring the existing `wvp_set`. Also feed video `vcount`/
   `hcount` back so VCOUNT/HCOUNT reads are live. MAME spec: `tms34010.cpp:1022-1026`
   (VCOUNT==DPYINT → set DI); `:826-835` (LINT1/2 → INT1/2); `:652` (INTPEND & INTENB).
2. **LINT1**: add an external interrupt input to the core (P0003) → `int1_set` → INTPEND.INT1,
   fed by `yunit_dma.blit_irq`.
3. **Wire yunit_dma** to the DMA register region (0x01A00000, R_DMA in yunit_mem) +
   gfx-unpack→`src_*` + `fb_*`→VRAM. Feed its DMA_PALETTE reg to yunit_mem's `dma_palette`.
4. **yunit_video** scanout: VRAM (pixel plane) → pen_map6 → palette (xRGB1555) → RGB →
   **first rendered frame vs MAME** (Phase-3 gate). Compare against a MAME attract-mode
   frame dump.
5. Inputs/CMOS, then **sound integration**: `rtl/sound/williams_cvsd/williams_cvsd_board.vhd`
   (darfpga: 6809+jt51+hc55564+PIA; map == Y-unit) — adapt ROM banking to Smash TV's
   `sl2` sound ROMs, wire the sound latch (0x01E00000) → `sound_select`/`sound_trig`.
   ⚠️ GPL — the finished core is GPL (fine for a free/open release).
6. Template_MiSTer `emu` wrap + SDRAM + MRA (`mra/Smash TV.mra` provisional), Quartus
   build, DE10-Nano hardware.

## Licensing summary
birdybro TMS34010 = MIT; jt51/darfpga/6809 = GPL → **whole core is GPL** (open, fine
for the anti-paywall goal). MAME behaviour only (no MAME code copied). No ROM data shipped.
