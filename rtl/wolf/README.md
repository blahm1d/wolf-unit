# rtl/wolf — Wolf-unit video (FORK of rtl/yunit, to be adapted)

UMK3's video is the **Wolf unit** — the third generation of Midway's TMS34010 custom
blitter/framebuffer video (**Y-unit → T-unit → Wolf-unit**). In MAME, `midwunit_video_device`
*inherits from* `midtunit_video_device` and reuses its VRAM/scanline/shiftreg code, and the
CPU-side memory map is nearly identical to Y-unit's. So this is a **fork-and-adapt** of the
proven `rtl/yunit/` block, not a from-scratch video engine.

## Fork basis (from `rtl/yunit/`)
- `yunit_dma`        — the blitter (PIXBLT engine, gfx→VRAM)      → **wolf_dma**
- `yunit_video(_top)`— VRAM → line buffer → palette → RGB          → **wolf_video**
- `yunit_memsys`     — CPU ↔ memory ↔ DMA glue + memory map        → **wolf_memsys**
- `yunit_palram`     — palette mirror                              → **wolf_palram**
- `yunit_scanline`, `yunit_gfx_unpack`, `vram_sdram`               → reuse / adapt

## Wolf-unit adaptations (what changes vs Y-unit)
1. **CPU memory map** (from `midwunit.cpp` main_map):
   - VRAM      `0x00000000-0x003fffff`  (rw)
   - DMA/blit  `0x01a00000-0x01a000ff`  mirror `0x00080000`
   - control   `0x01b00000-0x01b0001f`
   - palette   `0x01800000-0x0187ffff`
   - gfx ROM   `0x02000000-0x06ffffff`  (read window into the 32 MB sprite ROM)
2. **Palette depth** — Wolf palette is up to **32768 colors (15-bit RGB)**, larger than
   Y-unit's `pen_map6`. Wider palette BRAM + raster read path.
3. **Blitter register set** — `midwunit_video::dma_w` has Wolf-specific control bits vs
   Y-unit `midyunit`. Diff the DMA register semantics via the MAME-diff method.
4. **gfx ROM size** — 32 MB region (~20 MB data) → SDRAM; the blitter is the dominant
   SDRAM bandwidth consumer. See `../../ARCHITECTURE-FITMENT.md`.
5. **Throughput** — match Wolf-unit blitter speed; SDRAM arbiter gives the blitter top
   priority (DCS ROM moved to DDR3 to free bandwidth).

## Method
Same as the CPU port: run the fork under Questa, diff blitter/VRAM/palette behavior against
MAME 0.280 (`midwunit_video`/`midtunit_video`), patch to bit-exact. Gospel:
`../../mame-gospel/midway/midwunit.cpp` + `midtunit.cpp`.

Status: stub — port not started (gated behind finishing the DCS core first, per roadmap).
