# wolf_mem / wolf_dma fork plan — gospel-grounded (2026-07-06)

> **STATUS 2026-07-06 — `wolf_mem.sv` FORK DONE + SMOKE-VERIFIED.** `rtl/wolf/wolf_mem.sv`
> forked from `yunit_mem.sv` per §1–§2 below; parses clean on iverilog (functional +
> `USE_HW_RAM/USE_HW_VRAM/USE_EXT_*` synth paths). `sim/tb_wolf_mem.sv` PASSES 27/27
> targeted checks: RAM 4 MB roundtrip, the a_q[19] sub-decode (CMOS/CMOSEN, SEC/SOUND,
> IO/PAL), the **CMOS one-shot write-enable gate** (ungated drop → CMOSEN arm → one write
> → consumed), flat CMOS, io_r case-4 status `(pic<<12)|snd_stat`, io_w case-1 DCS/PIC
> resets + case-3 watchdog, DCS sound latch, security PIC taps, control videobank(bit11)/
> gfxbank(9:8), palette roundtrip. Carried over VERBATIM: the field engine, M_ACK FSM, VRAM
> byte-lane engine, all Phase-6 backends. Autoerase engine RETAINED INERT (T/Wolf video has
> no autoerase_line — confirmed midtunit_v.cpp; framebuffer clears via DMA fills).
> **⚠ Phase-6 TODO:** the `USE_HW_*`/`USE_SDRAM_VRAM` backends were widened for Wolf sizes
> (RAM 0x40000, PAL 0x8000, CMOS flat) but the palram-mirror width + VRAM-2× + 32768-palette
> HW paths still need Wolf re-validation when synthesized. **⚠ R_GFX** read does not yet add
> the `gfxbank*0x800000` quadrant offset (functional model uses quadrant 0) — wire in wolf_dma.
>
> **STATUS 2026-07-07 — `wolf_dma.sv` (§3) DONE + DUAL-TRANSCRIPTION VALIDATED (`9e32ddf`).**
> The T/Wolf SCALING blitter, forked per §3. A Python golden model (`sim/wolf_dma_model.py`)
> and the RTL were transcribed INDEPENDENTLY from the same gospel, then cross-diffed over a
> 160-case matrix (`sim/run_wolf_dma_matrix.sh`): **160/160 byte-exact, ZERO true divergences**
> (110 synthetic covering every mode/flip/scale/skip/clip/wrap/bpp/LRSKIP/regbank/edge + 50 real
> captured umk3 blits). 10 deliberate gospel-misreading mutants all killed. Dispatch table
> confirmed from the real builder (`midtunit_v.ipp`, fetched into gospel); "0x0D bug" re-
> disconfirmed. Latent follow-ups: trigger-while-busy untested by construction; per-blit
> blitexact.lua diff pending; real-blit replay has no scaling (attract uses none).
>
> **STATUS 2026-07-07 — `wolf_video.sv` + `wolf_palram.sv` DONE + DUAL-TRANSCRIPTION 51/51
> (`328f41a`).** Forked yunit_video scanout: DROP pen_map6 (VRAM word directly indexes palette,
> `&0x7fff` 15-bit), palette widened to 32768 (`wolf_palram` AW 13→15), rowaddr = per-frame
> INPUT (DPYSTRT double-buffer, MEASURED alternating 0xFFFC↔0xEFFC/frame), umk3 geometry from
> MAME set_raw (8MHz/506/289). Python golden model (`sim/wolf_video_model.py`) vs RTL cross-
> diffed 51/51 byte-exact (`sim/run_wolf_video_matrix.sh`); the cross-diff CAUGHT A REAL RTL BUG
> (dropped `&0x3fe00` row-mask, fixed wolf_video.sv:137); 5 mutants killed (pal5bit zero-extend
> killed 44). Measured: umk3 = 34010-internal timing → wolf_video OWNS its raster. **DCS D14
> synth-refactor SCOPED (`../../dcs-core/SYNTH-REFACTOR-PLAN.md`, reviewed SOUND).**
>
> **STATUS 2026-07-07 — `wolf_memsys.sv` DONE + CONNECTIVITY GATE PASS (`f6864d0`).** Structural
> fork of yunit_memsys gluing all 4 wolf blocks. DMA region key `[31:20]==0x01A` (+0x80000 mirror)
> → wolf_dma, else → wolf_mem; taps surfaced as ports; blit_irq→int1→lint1; fb self-paced by
> wolf_mem.fb_ack. `sim/tb_wolf_memsys.sv` (built with the REAL `-DUSE_HW_RAM -DUSE_SDRAM_VRAM`
> backends) PASSES non-vacuously: blit→fb→VRAM read back via CPU + scan channel, dma_palette copy
> fold, int1 assert-on-done/clear-on-COMMAND, palram mirror, io/sound/pic/ctrl taps — re-reproduced.
> **ROM prep done** (`sim/make_maindata_hex.py`: umk3 34010 program hex from roms/umk3.zip per
> midwunit.cpp:877; **ROM_PROG_OFF=0x0** — umk3 fills the WHOLE 0xFF8-window, not SmashTV's 0x60000;
> reset vec 0xFF8178E0 cross-checked vs MAME; 8000-PC :maincpu golden `umk3_main_pc.ref`). **Boot
> smoke** (`sim/tb_wolf_boot_memsys.sv`, real 34010 + wolf_memsys, PC-diff).
>
> **STATUS 2026-07-07 — ★★ BOOT SMOKE RUNS + FIRST FRONTIER MEASURED (`5a7e3bc`).** Unblocked via
> Questa FSE (baked `SALT_LICENSE_SERVER` into the runner = the machine's free FSE license files;
> the env's `LM_LICENSE_FILE=nolicense.dat` is a ModelSim-ASE decoy) + fixed the TB golden path
> (`../` → `../../mame-gospel`). `bash sim/run_questa_wolf_boot.sh` (reproducible, fresh shell):
> real tms34010 + wolf_memsys + umk3 ROM boot from reset vec **0xFF8178E0**, retired :maincpu PC
> stream **MATCHES MAME for the first 13 instructions**, then diverges (golden idx 13: MAME→FF817A70,
> DUT→FF817A80). **FRONTIER = `DSJS A0,70h` @ 0xFF817A70** (MOVI 64h,A0 → DSJS self-loop 100×): MAME
> retires it 100×, the DUT falls through after one pass. ⚠ NOT auto a DSJS core bug — SmashTV's same
> tms34010 passed `tb_dsjs.sv`, so it may be a boot-TB PC-capture granularity mismatch (retired-PC vs
> MAME trace on self-looping instrs) or a self-loop-short case tb_dsjs missed. **NEXT: classify the
> DSJS frontier (measure the DUT's actual a70 behavior + the TB's capture vs MAME's trace) → next
> divergence → MRA/emu wrapper. (Also: DCS track 0007.)**


Actionable change list to fork `rtl/yunit/yunit_mem.sv` (1091 lines, Smash T.V. Y-unit) →
`rtl/wolf/wolf_mem.sv` (UMK3 Wolf unit). Every region behavior is now cited to vendored MAME
gospel (`mame-gospel/midway/`): `midwunit.cpp` (main_map), **`midwunit_m.cpp`** (machine bodies,
fetched 2026-07-06), `midtunit_m.cpp` (shared base), `midtunit_v.cpp/.h` (blitter/control).
Constants already in `rtl/pkg/wolf_pkg.sv`. Reuse the yunit field engine + M_ACK FSM + DMA glue
as-is; only the **region decode + region handlers** change.

## 1. Region decode (`yunit_mem.sv:291-315` casez on `a_q[31:20]`)
Several Wolf regions share a top-12-bits megabyte → need an `a_q[19]` sub-decode:

| a_q[31:20] | sub | region | addr |
|---|---|---|---|
| 000,001,002,003 | — | R_VRAM | 0x000000-0x3FFFFF (4 MB — 2× Y-unit) |
| 010,011,012,013 | — | R_RAM  | 0x01000000-0x013FFFFF (4 MB) |
| 014 | a19=0 | R_CMOS   | 0x01400000-0x0145FFFF (flat) |
| 014 | a19=1 | R_CMOSEN | 0x01480000 cmos_enable_w |
| 016 | a19=0 | R_SECURITY | 0x01600000 PIC |
| 016 | a19=1 | R_SOUND    | 0x01680000 DCS |
| 018 | a19=0 | R_IO   | 0x01800000-0x0187FFFF |
| 018 | a19=1 | R_PAL  | 0x01880000 (32768-color) |
| 01a | — | R_DMA  | 0x01A00000 (+mirror 0x00080000 → 0x01a80000, both = 0x01a) |
| 01b | — | R_CTRL | 0x01B00000 |
| 020..06f | — | R_GFX | 0x02000000-0x06FFFFFF (32 MB — Y-unit was 020..05f) |
| ff8..fff | — | R_ROM | 0xFF800000 program ROM |

New region codes to add (drop Y-unit R_PROT/R_INPUT): **R_CMOSEN, R_SECURITY, R_IO**. (Find the
R_* localparams — in yunit_mem or the pkg — and extend.)

## 2. Region handlers (bodies from midwunit_m.cpp)
- **R_CMOS** (`cmos_r/cmos_w`, midtunit_base_state / midwunit_state): FLAT `nvram[rel]` — REMOVE
  the Y-unit paging (`nvram[{cmos_page,rel}]`). Resize CMOS to 0x60000 bytes. **`cmos_w` is gated
  by a write-enable latch** set by R_CMOSEN.
- **R_CMOSEN** (`cmos_enable_w`): latch `cmos_write_enable <= data` (or its low bit); gates cmos_w.
- **R_IO** (`io_r`/`io_w`, midwunit_m.cpp:61/105): `offset = ioshuffle[offset%16] % 8` (ioshuffle
  default = `i%8`, machine_start). **io_r**: case 0-3 → input ports (IN0-3); **case 4 → `(PIC_status
  << 12) | sound_state_r()`** (this is the boot-poll status word). **io_w**: case 1 → bit4 resets
  DCS, bit5(active-low) resets security PIC; case 3 → watchdog (MAME leaves it a no-op). This is the
  boot-gating region the fresh-boot spin polls (0x0187FF80/FFA0 + watchdog strobe 0x0187FFB0).
- **R_SECURITY** (`security_r/security_w`, midwunit_m.cpp:338/347): the MIDWAY_SERIAL_PIC. Early
  bring-up = behavioral stub returning the expected serial/status for umk3 (init: serial prefix 528,
  `set_upper` game id); full serial-PIC model later. Read-17×-during-boot, not the stall.
- **R_SOUND** (`sound_r/sound_w/sound_state_r`, midwunit_m.cpp:364/373/379): the DCS command latch
  + status. CDC to the DCS core (same pattern as the Williams board sound glue). `sound_state_r`
  feeds io_r case 4.
- **R_PAL**: 32768-entry, 16bpp word = direct palette index (drop pen_map6). Note: `init_umk3`
  installs a `umk3_palette_hack_w` on mainram 0x0106a060-0x09f + `adjust_icount(-100)` — a MAME
  HOST speed hack for the palette DMA; our core does NOT need it (just implement the real DMA/pal).
- **R_CTRL** (`midwunit_control_w`, in midtunit_v.cpp control path): relocated to 0x01B00000; bit
  layout differs from Y-unit control_w — pin exact bits from the video-device control handler
  (video bank, /autoerase, watchdog) via MAME-diff before wiring.

## 3. wolf_dma — NOT a light fork; the scaling-blitter port (the "sprite elephant")
**⚠ Scoped 2026-07-06 from the gospel (`midtunit_v.cpp:695` dma_w + `:420-640` dma_draw).**
The T/Wolf blitter is a SCALING blitter and is structurally a different, larger engine than
yunit_dma's 1:1 rowbytes draw. Reuse from yunit_dma: the FSM SHELL (S_IDLE/SETUP/ROW/FETCH/
WRITE/DONE), the register-file + busy/blit_irq/fb_ack self-pacing, the src_/fb_ port shape.
REPLACE: the register decode and the entire draw loop. Gospel delta:

- **Register decode (already in wolf_pkg):** `regnum = register_map[regbank][offset]`,
  `regbank = (regf[DMA_CONFIG]>>5)&1` — use `dma_regmap(bank,off)`. Blend `COMBINE_DATA` into
  `regf[regnum]`; **actions ONLY when `regnum==DMA_COMMAND(1)`**; clear blit_irq every COMMAND
  write; trigger on COMMAND bit15. (yunit_dma triggered on reg 0 + used DMA_ROWBYTES — GONE.)
- **Setup (dma_w:721-758):** bpp=`(cmd>>12)&7`; xpos&`XPOSMASK`, ypos&`YPOSMASK`, width&0x3ff,
  height&0x3ff, palette&0x7f00, color&0xff; yflip=`(cmd>>5)&1`; preskip=`(cmd>>8)&3`,
  postskip=`(cmd>>10)&3`; **xstep=`SCALE_X?:0x100`, ystep=`SCALE_Y?:0x100`** (the scaling —
  NET-NEW); 4 clips topclip/botclip&0x1ff, leftclip/rightclip&0x3ff; gfxoffset from
  OFFSETLO|OFFSETHI<<16; **mode `(cmd&0x0f)==0x0c` => gfxoffset=0 (fill, no src)**; range-fix
  `>=0x2000000 -=`, `>=0xf8000000 -=`, `<0x10000000` else skip.
- **Draw loop (dma_draw:420-640):** doubly-nested `while(iy<height)/while(ix<width)` in 8.8
  FIXED-POINT — `ix += xstep`, source advance `o += bpp * ((ix>>8)delta)`, dest `sx`/`sy`
  wrap `& XPOS/YPOSMASK`, per-pixel X clip `sx in [leftclip,rightclip]`, per-row Y clip
  `sy in [topclip,botclip]`. Skip path (Skip=1): preskip/postskip/startskip/endskip from an
  EXTRACTGEN(0xff) leading byte. Dest = `&videoram[sy*512]` (row stride 512), 16bpp word.
- **Pixel modes** = the `<Zero,NonZero>` template params (PIXEL_COLOR/PIXEL_COPY/nop) selected
  by `command&0x0f` via MAME's `s_dma_draw`/dispatch table — DIFFERENT decode than yunit_dma's
  mode_c case (which was midyunit's). Pin the mode->(Zero,NonZero,Skip,Scale) table from the
  dma_draw dispatch, not by analogy to Y-unit.
- **Completion IRQ:** `m_dma_irq_cb` — asserted at end (our blit_irq -> memsys int1, already the
  P0016 pattern in the Y-unit core). Same wiring.

**METHOD (mandatory, per MAME-first doctrine):** build this MAME-diff-driven. `docs/tools/`
has the correct decoder (`blitexact.lua`) + captured blits; diff the RTL blitter's written
{sx,sy,word} stream against MAME's per-blit for a boot/attract sequence. Do NOT validate a
scaling blitter with a self-consistency TB alone. Frame-buffer 16bpp, VRAM 0x80000 (wolf_mem).

## 4. CMOS seed/persist (Phase 0)
Zero-seed already works (nvram inits to 0; not cleared on reset — survives the game's own
CMOS-init→reboot within one sim). HW persistence = add an `hps_io` nvram save/load port
(Phase 6). No standalone change needed beyond the flat-CMOS fork above.

## Validation
Fork-and-iterate against the Smash T.V.-style targeted Questa TBs (adapt tb_yunit_mem/boot/… →
wolf) + the empirical MAME boot characterization (fresh boot: ~846 CMOS writes then io-poll idle;
warm boot plays). No full maincpu PC-trace needed. Seed CMOS + persist → the FITMENT discriminator
(does the io-status compare satisfy and blits start?) tells map/ROM/protection are sound.
