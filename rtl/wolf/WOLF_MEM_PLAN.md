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
> **NEXT: wolf_dma (§3), then wolf_video / wolf_memsys, then the wolf boot TB (§Validation).**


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

## 3. wolf_dma (fork yunit_dma.sv)
Use the corrected T-unit register decode already in wolf_pkg (`DMA_COMMAND=1`, WIDTH=6, HEIGHT=7,
`dma_regmap(bank,off)`, CONFIG bit5 = regbank, blit fires on regnum==1 + bit15). Framebuffer 16bpp.
Diff `midwunit_video::dma_w` control-bit semantics vs Y-unit via MAME-diff.

## 4. CMOS seed/persist (Phase 0)
Zero-seed already works (nvram inits to 0; not cleared on reset — survives the game's own
CMOS-init→reboot within one sim). HW persistence = add an `hps_io` nvram save/load port
(Phase 6). No standalone change needed beyond the flat-CMOS fork above.

## Validation
Fork-and-iterate against the Smash T.V.-style targeted Questa TBs (adapt tb_yunit_mem/boot/… →
wolf) + the empirical MAME boot characterization (fresh boot: ~846 CMOS writes then io-poll idle;
warm boot plays). No full maincpu PC-trace needed. Seed CMOS + persist → the FITMENT discriminator
(does the io-status compare satisfy and blits start?) tells map/ROM/protection are sound.
