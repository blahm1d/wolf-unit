# UMK3 (Wolf-unit) — FIRST DIAG FLASH handoff

Built overnight 2026-07-08/09. This is the **plumbing-validation** flash, exactly like the Smash T.V.
bring-up: prove the ROM download → SDRAM → TMS34010 fetch chain works on silicon, with the P0019/P0022
silicon fixes baked in, **before** investing in gfx/DCS. Video will be a **diagnostic overlay** (hex
rows), not the game — that is expected. No audio yet.

> **✅ FULL 4 Mbit RAM — now lives in SDRAM.** The Wolf unit's main RAM doesn't fit the DE10's on-chip
> BRAM, so it was moved to the SDRAM (a new `ram_sdram` field-access engine; MAME-measured demand ~4.3
> MB/s — trivial). The **full 0x40000-word RAM is present** — no reduced-RAM caveat. **Verified:** the boot
> smoke with RAM served from a latency-6 SDRAM model matches all 8000 golden :maincpu PCs (field math
> correct), the fitter now closes (the ~512 M10K freed), and the CPU / RAM / memsys paths all meet timing.
> **Expect a HEALTHY boot to the io-poll** (row 1 = `FF8178E0`, PC cycling in `FFBBExxx`, GREEN). A derail
> would now be a REAL issue to report, not a RAM limitation.

## What to flash
1. **Core:** `releases/Arcade-UMK3.rbf` → copy to the SD `_Arcade/cores/` folder. The MRA references
   `<rbf>Arcade-UMK3</rbf>`, so keep the name `Arcade-UMK3.rbf` (no rename needed).
2. **MRA:** `releases/Ultimate Mortal Kombat 3.mra` → `_Arcade/`.
3. **ROM zip:** a legal `umk3.zip` (MAME 0.280, the `umk3` parent = rev 1.2 "Ultimate") in your ROM
   path (`/games/mame/`). Only `u54` (CRC 712b4db6) + `u63` (CRC 6d301faf) are read; gfx/DCS parts are
   ignored this flash.

## What you'll see: the DIAG_BOOT overlay
Four hex rows + a status color. This is the SAME overlay as Smash T.V. (`smashtv_diag2_overlay`),
reading generic CPU/boot taps. The make-or-break value:

- **ROW 1 = reset-vector the CPU read (first acked read).**
  - **`FF8178E0` = SUCCESS** — the program ROM landed in SDRAM and the CPU fetched its reset vector
    through the whole chain (download FIFO → arbiter → SDRAM → cpu_gfx read path). This is the
    ground-truth value from `sim/build/umk3_maindata.hex` (rom[0x7FFFE]=78E0, rom[0x7FFFF]=FF81).
  - **`00000000` or garbage = the ROM did NOT reach the CPU** — a download/SDRAM/read problem (same
    class as the Smash T.V. P0022 black-screen). Rows 2/3 then tell us where it broke (below).
- **STATUS color / live PC (bottom):**
  - **GREEN + the live PC advancing within `FF8xxxxx`** = the CPU is booting and running real code.
    That is the win — plumbing is good; next phases are gfx + DCS.
  - **RED / derail rows populated** = the CPU jumped OUT of the ROM region (derailed). Row 3 = the bad
    target address, row 2 = the last good code PC before the jump. That localizes a CPU/decode issue.
- **ROWS 2 & 3 (download audit, when not derailed):**
  - Row 2 ≈ **words ACCEPTED into the download FIFO / 16.** The full program is 0x100000 byte-lane
    writes, so this should climb to about `10000`. `0` here + garbage row 1 = the FIFO never got the
    ROM (upstream of the FIFO — index/wiring), the P0021/P0022 disambiguation.
  - Row 3 = `{reset-was-high-during-download, emit-count}`. A leading `8` = RESET was held high across
    the download (the P0022 bug) — but P0022 is fixed here, so this should NOT be set.

## Decision tree (what to report back)
- **Row 1 = `FF8178E0`, status GREEN, PC cycling in `FFBBExxx`** → 🎉 **FULL FIRST-FLASH SUCCESS.**
  Plumbing validated (ROM→SDRAM→CPU works on silicon — the #1 risk, retired) AND the CPU booted to the
  factory io-poll — exactly where sim + MAME's virgin-CMOS boot idle. It SPINS there waiting for CMOS to
  init/persist (0 blits / no game render on a first-ever boot is CORRECT — like MAME's boot 1). Next
  step: main RAM → SDRAM (for post-io-poll gameplay), then gfx/DCS.
- **Row 1 = `FF8178E0` but status RED / derails** → plumbing is GOOD, but the CPU derailed. Since the
  reduced RAM is sim-proven to reach the io-poll, this would be a REAL divergence (NOT the reduced RAM).
  Report rows 2+3 (culprit PC + derail target); I diff against the MAME boot trace (measure-then-fix).
- **Row 1 = `0000`/garbage** → ROM NOT landing — a real plumbing fault, NOT the reduced RAM (row 1 is
  captured before any RAM access). Report row 2 (FIFO accepted count) + row 3 (rst bit + emit count):
  that forks it to download-index vs FIFO vs SDRAM (STV P0021/P0022 playbook).
- **Totally blank / no sync** → video-timing/HDMI issue (not boot). Tell me and I'll check the pixel
  clock/`arcade_video` path (the timing totals match Smash T.V.'s 506×289, so this is unlikely).

## What's baked in (so this flash is trustworthy)
- **P0019** — CPU runs on `clk_sys` + a 1-in-4 clock-enable (no async `clk_cpu` CDC that STA can't
  time). **P0022** — the SDRAM/download capture path resets on `sdram_por` (2-FF-synced `~locked`),
  not core reset, so a framework RESET held high across the download can't freeze it. **P0020** — a
  512-deep download FIFO so fast hps_io can't drop ROM words. **P0017** preserved (BTST 1's-comp).
- The core-top was **rebased on the cab-proven Smash T.V. `yunit_top`** to inherit all of the above
  verbatim; a pre-flash adversarial review then caught + fixed a live autoerase sweep (would have
  wiped VRAM every frame).

## Timing (why the rbf is valid despite one violation)
The CPU, memory/field-engine, video scanout, palette, and ROM-download paths **all close timing**. The
only failing paths are entirely inside the **scaling blitter (`wolf_dma`)** — a long combinational chain
`ix → o_r` (the draw-loop address computation, ≈ -90 ns). But the blitter is **IDLE during this DIAG
boot** (0 blits at the io-poll — sim + MAME confirmed), and a timing violation only matters when a path
*toggles*, so it does **not** affect the boot or the plumbing validation. It IS a real fix (pipeline the
`wolf_dma` scaler, or a verified draw-loop multicycle) needed before the gfx phase drives the blitter —
tracked in STATUS.md. (This mirrors how Smash T.V. shipped with off-active-path HQ2x-scaler violations.)

## Known-deferred (NOT bugs this flash)
Blank/garbage game video (gfx deferred), no audio (DCS deferred), inputs inactive (real MK map
deferred until boot is confirmed), single display buffer (double-buffer deferred). See `STATUS.md`.
