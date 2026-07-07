# Arcade-UMK3_MiSTer — STATUS (entry point)

**Ultimate Mortal Kombat 3 (Midway Wolf unit, 1995) open MiSTer core.** Forked from
the proven **Smash T.V. (Williams Y-unit)** core — same TMS34010 CPU family and a
directly-descended custom blitter/video block (Y-unit → T-unit → Wolf-unit). Kicked
off 2026-07-06. Historic: no UMK3 (Wolf-unit) core exists on MiSTer, blocked for years
precisely on the **DCS sound board**, which we are building from scratch (`rtl/dcs/` +
`../dcs-core/`).

Provenance: cloned from `smashtv-base` (`D:\deck\fpga\smash tv\Arcade-SmashTV_MiSTer`
@ `8302e68`, self-contained). All committed Smash TV work came with it. Smash TV's own
STATUS preserved at `docs/SMASHTV-STATUS-reference.md`.

## What we BORROW from Smash TV (the win)
Smash TV = Y-unit, UMK3 = Wolf-unit — same lineage, so most of the core transfers.

| block | reuse | notes |
|---|---|---|
| **`rtl/tms34010/`** (birdybro core + 16 patches) | **AS-IS** | UMK3's main CPU IS a TMS34010 @ 50 MHz. The 16 hard-won patches (ANDI/SUBI 1's-comp, PIXBLT, MMTM/MMFM mask, LINT1…) all apply. The CPU is essentially done. |
| **`rtl/sdram/`** (ctrl + `yunit_sdram_arb` + adapter) | **AS-IS / extend** | memory backbone; must scale for UMK3's far larger gfx (see FITMENT). |
| **`sys/`** (hps_io, arcade_video, audio_out, ddr_svc, osd…) | **AS-IS** | Template_MiSTer chassis. |
| top / emu wrapper (`Arcade-SmashTV.sv`) | **adapt** | ioctl ROM download, clock domains, video/audio wiring. |
| **`rtl/yunit/`** video/blitter/palette/memsys/scanline/gfx-unpack | **FORK → `rtl/wolf/`** | Wolf-unit video descends from `midtunit_video` (which `midwunit_video` inherits); same architecture, adapt memory map + palette depth + DMA regs. |
| Methodology: Questa sim, **MAME-diff method**, `PATCHES.md`, Phase-6 synth-memory | **AS-IS** | the discipline that shipped Smash TV. |

## What is NET-NEW (the hard part, already underway)
- **`rtl/dcs/` — the DCS / ADSP-2105 sound board.** Smash TV's sound is Williams
  6809+CVSD (`rtl/sound/`, kept only as the sound-integration/CDC reference). UMK3 is
  DCS — a from-scratch ADSP-2105 soft-core. **★★ F19 ACHIEVED (2026-07-07): real UMK3
  tracks decode to BIT-EXACT PCM in sim** (host command over IRQ2 → SPORT1 autobuffer →
  DCSExplorer golden WAV, tracks 046a 1920/1920 + 526c 4080/4080; Gate-1 full 2.6M PC
  match intact). The sound chip is PROVEN. **Synthesizable-refactor (D14) SCOPED + reviewed
  SOUND** (`../dcs-core/SYNTH-REFACTOR-PLAN.md`; execution model = instruction-atomic multi-
  cycle FSM, empirically confirmed cycle-accuracy is NOT needed). Next: corpus sweep + the
  refactor. Detail in `../dcs-core/` (entry STATUS.md).
- **`rtl/wolf/` — the Wolf-unit video** (fork of `rtl/yunit/`). **DONE: `wolf_pkg.sv` +
  `wolf_mem.sv` (27/27, `tb_wolf_mem`) + `wolf_dma.sv` (T/Wolf SCALING blitter, dual-
  transcription 160/160) + `wolf_video.sv`+`wolf_palram.sv` (scanout: 32768 direct palette,
  DPYSTRT double-buffer, dual-transcription 51/51 by `sim/run_wolf_video_matrix.sh` — the
  cross-diff caught a real `& 0x3fe00` row-mask bug). Next: `wolf_memsys` (wire the wolf_mem
  DCS/PIC/IO/control taps + wolf_dma + wolf_video/palram), then the wolf boot TB.**

## Roadmap
0. ✓ Fork Smash TV core; DCS core in progress (`../dcs-core`).
1. **Finish the DCS core** — ✓ autobuffer (2.6M match) ✓ F19 (real tracks bit-exact) ✓
   **synth-refactor SCOPED (D14, reviewed SOUND)** → corpus sweep → the refactor. (See dcs-core.)
2. **Fork yunit → wolf video** — ✓ `wolf_pkg` ✓ `wolf_mem` (27/27) ✓ `wolf_dma` (160/160)
   ✓ **`wolf_video`+`wolf_palram` (51/51 dual-transcription)** → **wolf_memsys → boot TB (next)**.
3. **Memory architecture for UMK3's scale** — ✓ DECIDED (measured): **Partition C —
   VRAM/framebuffer → dedicated SDRAM (w/ a burst controller replacing sdram_stock);
   gfx ROM + DCS ROM → HPS DDR3.** See `ARCHITECTURE-FITMENT.md`. Open: pin the true
   running-fight peak (decides if 2×-clock is mandatory vs reserve).
4. **Integrate**: TMS34010 (as-is) + wolf video + DCS sound + memsys; new memory map.
5. **MRA + ROM loading** for the UMK3 romset (`../roms/umk3.zip`).
6. **Quartus build → timing → DE10 HW**.

## Files
    rtl/tms34010/   TMS34010 CPU (reused as-is, +16 patches)  ← the free win
    rtl/sdram/      SDRAM controller + arbiter (extend for UMK3 scale)
    rtl/yunit/      Y-unit video (FORK BASIS for rtl/wolf/)
    rtl/wolf/       Wolf-unit video (NEW — wolf_mem.sv done; WOLF_MEM_PLAN.md = fork spec)
    rtl/dcs/        DCS ADSP-2105 sound core (NEW — WIP, see ../dcs-core)
    rtl/sound/      Williams CVSD (reference only — DCS replaces it)
    sys/            MiSTer chassis (reused as-is)
    ARCHITECTURE-FITMENT.md  ← forward-looking gfx/SDRAM/bandwidth plan (READ THIS)
    docs/SMASHTV-STATUS-reference.md  ← Smash TV's STATUS (borrow reference)
