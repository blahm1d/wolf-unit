# Reference notes — pram0d guidance + the MAME-first principle

## Methodology (the load-bearing rule)

**Answers for hardware behaviour live in MAME — read the source, build to spec.**
Do NOT reverse-engineer the Y-unit by sim trial-and-error. Sim probing is for
*verifying* our RTL against the MAME spec, not for *discovering* the spec.
Authoritative sources, mirrored under `docs/mame-ref/`:
- `midyunit.cpp` / `midyunit_v.cpp` / `midyunit_m.cpp` — Y-unit memory map, DMA
  blitter, VRAM/videobank, palette, scanline output, protection.
- `tms34010.cpp` — the CPU's video timing, DPYINT, external interrupts, bus.
- `williamssound.cpp` — the CVSD sound board.

## pram0d (Pramod Somashekar) — built the closed Z/Y-unit core

Videos (transcripts not machine-fetchable — YouTube blocks scraping, no Chrome
extension connected; ask user to connect Chrome or paste text if the detail is
needed): "Midway Z and Y Unit FPGA Core Overview", "Investigating & Resolving
Timing Issues in FPGA Cores", "Schematic Modeling & the Role of Schematics".

Blog (`pram0d.com/2022/12/29/...`) — concrete advice, **already followed**:
- The 34010's local data bus is **triple-multiplexed** (address+data-in+data-out
  on the same 16 pins). For FPGA, split it: **32-bit out, separate 16-bit in and
  out**. → birdybro's core already exposes a clean req/valid bus (not the muxed
  pins), so this is done.
- **Write-masking for bit-addressed writes**: a field write must NOT clobber all
  16 bits of a word; fields straddle words. → exactly what `yunit_mem`'s 1–32-bit
  field RMW implements (verified in `tb_yunit_mem`). Done.
- Internal 32-bit / 1-bit(bit) addressing needs conversion to 16/8-bit. → the
  `mem_addr` bit-address model (word = addr>>4) handles this. Done.
- General: model from **schematics**; timing issues need methodical isolation.

## Phase 2/3 spec, straight from MAME `tms34010.cpp` (no guessing)

- **DPYINT (display interrupt):** a per-scanline timer updates `VCOUNT`; when
  `enabled && VCOUNT == DPYINT` register → set `INTPEND.DI` (tms34010.cpp:1022-1026,
  `scanline_callback`). This is the frame heartbeat the game waits on.
- **External LINT1/LINT2:** asserting them sets `INTPEND.INT1/INT2`
  (tms34010.cpp:826-835). The Y-unit DMA raises LINT1 on blit-complete.
- **check_interrupt:** `irq = INTPEND & INTENB` gated by ST.IE (tms34010.cpp:652);
  the display-interrupt path at :663.

**So Phase 2 =** wire birdybro's video-timing block (VCOUNT off a pixel clock +
the HTIM/VTIM registers, its Task 0097) to raise `INTPEND.DI` on VCOUNT==DPYINT,
and add an external LINT1 input (P0003) fed by `yunit_dma.blit_irq`. Then the
game leaves its wait loop and runs its per-frame main loop.
