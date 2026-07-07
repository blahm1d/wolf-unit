# UMK3 MAME measurement tools (Lua autoboot scripts)

Run with: `mame umk3 -rompath <roms> -nvram_directory <dir> -autoboot_script <tool>.lua \
  -autoboot_delay 0 -video none -sound none -skip_gameinfo -nothrottle -seconds_to_run <N>`

## Blitter DMA decode (CORRECTED 2026-07-06 — the earlier decode was off by one)
DMA registers live at `0x01a00000` (mirror `0x01a80000`); the CPU addresses register *offset*
`(addr>>4)&0xF`. MAME maps offset→regnum via `register_map[regbank][offset]`, `regbank =
(reg[DMA_CONFIG]>>5)&1`. **The enum's index 0 is `DMA_LRSKIP`, NOT `DMA_COMMAND`** — so the real
indices are:

    DMA_LRSKIP=0  DMA_COMMAND=1  DMA_OFFSETLO=2  DMA_OFFSETHI=3  DMA_XSTART=4  DMA_YSTART=5
    DMA_WIDTH=6   DMA_HEIGHT=7   DMA_PALETTE=8   DMA_COLOR=9  ...  DMA_CONFIG=15

A blit **fires** on a write whose `regnum == DMA_COMMAND (1)` with **bit-15** set — i.e. offset 1
(`0x01A00010` / mirror `0x01A80010`), NOT offset 0. `WIDTH=reg6&0x3ff`, `HEIGHT=reg7&0x3ff`.
An offset-0 tap sees `DMA_LRSKIP` (always `0x0000`) and misreads a working blitter as dead.

- **blitexact.lua** — ★ CORRECT exact-MAME decoder (tracks all regs, regbank from DMA_CONFIG,
                      go-bit = DMA_COMMAND reg1 + bit15). USE THIS. Warm boot = ~57k blits/45s.
- **taponly.lua / blithist.lua / fight2.lua / blitbw.lua** — earlier tools; their `reg==0`
                      blit detection is the OFF-BY-ONE bug (they count DMA_LRSKIP, always 0).
                      Kept for the reliable-tap-writer + emu.wait-injection patterns only.
- **inputtest.lua** — verifies `field:set_value()` moves the port (coin→IN2 bit0, start→bit2). OK.

## Reliability lessons
- Write measurement output from INSIDE the memory tap (or an `emu.wait` loop), NEVER from
  `emu.add_machine_frame_notifier` — it silently stops firing ~0.8s in and FREEZES the file.
- `field:set_value(1/0)` input injection works; `emu.wait(s)` sequences it in the autoboot coroutine.

## KNOWN STATE (RESOLVED 2026-07-06)
MAME runs UMK3 perfectly. The earlier "prepares blits but never fires" was the off-by-one decode
above PLUS a virgin-CMOS boot. CMOS/NVRAM-init is a real boot gate:
  - boot 1 (fresh `-nvram_directory`, no input) = **0 blits** (factory CMOS-init io-poll idle).
  - boot 2 (same dir, CMOS now persisted by MAME on exit) = **57,089 blits** — the game plays.
  - `snap/umk3_verify.png` = a fully-rendered SELECT YOUR FIGHTER screen (warm boot + coin/start).
It is NOT a failing ROM/RAM checksum and NOT a reset loop. See ../../ARCHITECTURE-FITMENT.md.
