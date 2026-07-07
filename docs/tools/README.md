# UMK3 MAME measurement tools (Lua autoboot scripts)

Run with: `mame umk3 -rompath <roms> -autoboot_script <tool>.lua -autoboot_delay 0 \
  -video none -sound none -skip_gameinfo -nothrottle -seconds_to_run <N>`

Blitter DMA registers live at `0x01a00000` (mirror `0x01a80000`); decode `reg=(addr>>4)&0xf`.
A blit fires on a write to reg 0 (COMMAND) with bit-15 set; `WIDTH`=reg5&0x3ff, `HEIGHT`=reg6&0x3ff.

- **taponly.lua**   — reliable blit/DMA counter. Writes counters *from the memory tap* (a
                      frame-notifier writer silently freezes the file — do NOT use one).
- **blithist.lua**  — per-register write histogram + reg-0 (COMMAND) data samples. Use this
                      to see whether the game is actually triggering blits (reg-0 bit-15).
- **inputtest.lua** — verifies `field:set_value()` moves the port (coin→IN2 bit0, start→bit2).
- **fight2.lua**    — `emu.wait()`-timed coin→start→select injection + per-frame PEAK blit
                      sampler (uses `emu.wait(~1 frame)` as the frame clock).
- **blitbw.lua**    — original DMA-tap bandwidth counter (frame-hook writer; kept for ref).

KNOWN STATE (2026-07-06): on blank NVRAM headless, UMK3 prepares the DMA block hard
(~1.4M writes/95s, real gfx offsets + w/h) but never asserts COMMAND bit-15 → 0 blits.
Getting live blit traffic needs a mid-fight savestate or the exact NVRAM+menu sequence.
See ../../ARCHITECTURE-FITMENT.md "Measurement status".
