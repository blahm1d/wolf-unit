# Williams / Midway Y-Unit — Conclusive Hardware Reference (Smash T.V.)

**Scope:** every chip on the Williams/Midway **Y-unit** main + sound boards, the
memory map, clocks, video/DMA/palette pipeline, the CVSD sound board, protection,
the on-board PLDs, and the ROM manifest — with the **T-unit** (Mortal Kombat / NBA
Jam) and **Z-unit** (NARC) deltas noted at the end.

Primary authority is MAME's driver (`src/mame/williams/`), cross-checked against the
1988 TI *TMS34010 User's Guide* and the CVSD/ADPCM sound-board sources
(`src/mame/shared/williamssound.*`). File:line citations are to the copies mirrored
under `docs/mame-ref/` at the top of this repo.

---

## 0. Family map — which board is which

| Unit | Year | Main CPU | Games | MAME driver |
|------|------|----------|-------|-------------|
| **Z-unit** | 1988 | TMS34010 @ 48 MHz, 8bpp | NARC | `midyunit.cpp` (`midzunit_state`) |
| **Y-unit** | 1990 | TMS34010 @ 40/48 MHz, 4/6bpp | **Smash T.V.**, Trog, Strike Force, High Impact, Super High Impact, Mortal Kombat (Y rev) | `midyunit.cpp` |
| **T-unit** | 1992 | TMS34010 @ 50 MHz, 6bpp | Mortal Kombat, MK II, NBA Jam, Terminator 2, Total Carnage | `midtunit.cpp` |

All three are the **same architecture**: a TMS34010 graphics processor is the *only*
programmable CPU on the main board (it is CPU **and** display controller), a custom
sprite **DMA blitter** built from board logic draws from a big graphics ROM into a
512×512 frame buffer, an xRGB-1555 palette RAM colours it, and a separate 6809-based
sound board handles audio. The units differ mainly in clock, colour depth, sound
board, and protection. **Smash T.V. is the simplest full-featured Y-unit game** — see
§7 (it has *no* main-CPU protection).

---

## 1. Main board — complete chip inventory

| Function | Device | Notes |
|----------|--------|-------|
| **Main CPU + display controller** | **TMS34010** GSP | 40 MHz input on Smash T.V. (`SLOW_MASTER_CLOCK`). 32-bit, **bit-addressed** memory model. Generates its own video timing; drives VRAM serial (shift-register) port. This is the whole ballgame — see §2. |
| **Program ROM** ("maindata") | 2× 27C010 (128 KB) | `la8 u105`/`la8 u89`, 16-bit **little-endian** interleaved. Only 256 KB, mapped high in the 34010 space. |
| **Graphics ROM** ("gfx") | 9× 27C010 (128 KB) | u95-u97, u106-u108, u111-u113. Packed 2-bit planes; unpacked to 1 byte/pixel by the blitter. ~576 KB used of an 8 MB window. |
| **Main DRAM** | DRAM bank | 34010 working RAM, mapped at `0x01000000`. |
| **Video RAM (frame buffer)** | VRAM (dual-port, serial-out) | 512×512, the 34010's display memory at `0x00000000`. Written by CPU *and* the blitter; read out through the 34010 shift-register port to video. |
| **Palette RAM** | fast SRAM | 256 entries (4bpp) or **4096 entries (6bpp — Smash T.V.)**, xRGB-1555, at `0x01800000`. |
| **CMOS / NVRAM** | battery-backed SRAM | high-score/settings, 4 pages of 0x1000, at `0x01400000`; write-protected via a latch. |
| **Sprite DMA blitter** | board logic (LSTTL + PLDs) | The "custom" Williams graphics engine: 10 write registers, 16 draw modes, x/y flip, clipping. Raises the 34010's **LINT1** on completion. Not a single named ASIC — it is the decode PLDs + counters + the gfx-ROM path. See §4. |
| **Address decode / glue** | **4× Altera EP610** EPLD | `a_5346_3044_{1,5,6,7}` at **U8, U52, U53, U65**. `/SEL.*` chip selects, CMOS paging, watchdog. JED fuse maps dumped mid-2025 (see `pal/`). *Behaviourally reproduced from the MAME memory map — the fuse maps are a cross-check, not a build dependency.* |
| **CMOS-page / watchdog PLD** | EP800 @ U12 | Decodes control-register bits 6-7 → CMOS page, and gates the watchdog (per `control_w` comments). |
| **Watchdog** | (in PLD) | Kicked via control-register writes / `/BLANK` pulses. |

There is **no second CPU on the main board.** The only other processor in the whole
cabinet is the sound-board 6809 (§5).

---

## 2. The TMS34010 (the hard part)

- **Role:** simultaneously the game CPU *and* the CRT controller. It fetches/executes
  the game code, runs the graphics instruction set (PIXBLT/FILL/LINE/DRAV/PIXT), and
  generates HSYNC/VSYNC/blank + the display address from its on-chip video-timing
  registers.
- **Clock:** 40 MHz input on Smash T.V. (`midyunit.cpp:1238` `SLOW_MASTER_CLOCK`);
  48 MHz on "fast" Y-unit games (MK-Y, Strike Force), 50 MHz on T2.
- **Memory model:** **32-bit bit address.** Bits [31:4] pick a 16-bit word; bits [3:0]
  pick a bit within it. Field ops read/write **1–32 bits** starting at any bit address,
  straddling word boundaries. This is the central quirk any implementation must honour.
- **On-chip I/O registers:** 32× 16-bit at bit-address `0xC0000000` (HESYNC, HEBLNK,
  HSBLNK, HTOTAL, VESYNC…VTOTAL, DPYCTL, DPYSTRT, DPYINT, CONTROL, PSIZE, PMASK,
  CONVSP/DP, INTENB, INTPEND, HSTCTL*, HCOUNT, VCOUNT, DPYADR, REFCNT). See
  `docs/tms34010_sv-ref/memory_map.md` for the full table.
- **Interrupts used by the Y-unit:**
  - **LINT1** (external) — asserted by the DMA blitter on blit-complete
    (`midyunit_v.cpp:373` `set_input_line(0, ASSERT_LINE)`).
  - **DPYINT** (internal) — display/scanline interrupt from the 34010's own video timing,
    drives the game's frame loop.
- **Reset vector:** at the top of the address space; the program ROM window
  `0xFF800000–0xFFFFFFFF` supplies the reset PC and vectors.

> **Implementation note.** We are **not** writing this from scratch. `birdybro/TMS34010_sv`
> (MIT) implements 122 instruction forms (all of the above) against this exact User's Guide.
> The User's Guide is our **verification/debug** reference, not a from-scratch spec. See
> `STATUS.md`.

---

## 3. Main-board memory map (TMS34010 logical space)

From `midyunit.cpp:184` (`main_map`) + `:204` (`cvsd_main_map`). Addresses are the
34010's byte view (MAME presents the map in bytes; internally these are bit-addresses
×8).

| Range | Width | Function | Handler |
|-------|-------|----------|---------|
| `0x00000000–0x001FFFFF` | rw | **VRAM** / frame buffer (bank-switched read/write) | `vram_r`/`vram_w` |
| `0x01000000–0x010FFFFF` | rw | **Main RAM** (DRAM) | `.ram()` |
| `0x01400000–0x0140FFFF` | rw | **CMOS/NVRAM** (paged) | `cmos_r`/`cmos_w` |
| `0x01800000–0x0181FFFF` | w  | **Palette RAM** (xRGB-1555) | `paletteram_w` |
| `0x01A00000–0x01A0009F` (mirror +0x80000) | rw | **DMA blitter** registers (10 used) | `dma_r`/`dma_w` |
| `0x01C00000–0x01C0005F` | r | **Inputs** (IN0/IN1/IN2/DSW/UNK0/UNK1) | `input_r` |
| `0x01C00060–0x01C0007F` | rw | **Protection read** / **CMOS write-enable** | `protection_r` / `cmos_enable_w` |
| `0x01E00000–0x01E0001F` | w | **Sound-board latch** (CVSD write) | `cvsd_sound_w` |
| `0x01F00000–0x01F0001F` | w | **Control register** (video bank, CMOS page, autoerase, watchdog, LED) | `control_w` |
| `0x02000000–0x05FFFFFF` | r | **Graphics ROM** window (CPU-visible) | `gfxrom_r` |
| `0xFF800000–0xFFFFFFFF` | r | **Program ROM** ("maindata") | region `maindata` |

**Control register bits** (`control_w`, `midyunit_v.cpp:190`):

```
 F E D C B A 9 8 | 7 6 | 5 | 4 | 3 | 2 | 1 | 0
 open bus        |cmos | vb| ae|ext|LED|WD.DAT|WD.CLK
                  page   |   |
   bits 7-6 = CMOS page × 0x1000
   bit  5   = video bank select (VRAM byte lane)
   bit  4   = /autoerase enable (active low)
   bit  2   = /LED
   bits 1-0 = watchdog data/clock (via EP800 @ U12)
```

---

## 4. Video pipeline

### 4.1 Frame buffer
- `m_local_videoram` = **512 rows × 512 cols × 16-bit** (`midyunit_v.cpp:47`). Each pixel
  word = low byte (pixel index from the blitter) | high byte (palette base from
  `DMA_PALETTE`). Rows 510/511 are the autoerase source rows.
- **Video-bank select** (control bit 5) swaps which byte-lane the CPU sees on VRAM
  read/write (`vram_r`/`vram_w`) — the game double-buffers by paging.
- **Autoerase:** when enabled, each scanline is cleared (copied from a blank source row)
  one line behind the beam (`autoerase_line`, `:534`). This is how the Y-unit clears the
  frame without a CPU fill.

### 4.2 DMA sprite blitter — register set (`dma_w`, `midyunit_v.cpp:422`)

| Idx | Reg | Meaning |
|-----|-----|---------|
| 0 | **COMMAND** | bit15 = trigger (busy while set); bit5 = flip Y; bit4 = flip X; bits3-0 = draw mode |
| 1 | ROWBYTES | source stride adjust |
| 2 | OFFSETLO | source bit-address low |
| 3 | OFFSETHI | source bit-address high |
| 4 | XSTART | dest X (signed) |
| 5 | YSTART | dest Y (signed) |
| 6 | WIDTH | pixel columns |
| 7 | HEIGHT | pixel rows |
| 8 | PALETTE | palette base (→ high byte of dest word, `<<8`) |
| 9 | COLOR | solid-fill colour (low byte) |

Writing COMMAND with bit15 set launches a blit; on completion the engine clears bit15
and asserts **LINT1**. MAME models the blit duration as `41 ns × width × height`.

### 4.3 Draw modes (`dma_draw`, `:262`) — the low 4 bits of COMMAND

```
0x0 draw nothing            0x8/0xA color only non-0 pixels
0x1 draw only 0 pixels      0x9/0xB   " , copy the rest
0x2 draw only non-0 pixels  0xC..0xF color ALL pixels (solid fill)
0x3 draw all pixels
0x4/0x5 color only 0 pixels
0x6/0x7   " , copy the rest
```
"pal" = `PALETTE<<8`; "color" = `pal | (COLOR&0xff)`. Source pixel byte 0 = transparent
in the "non-0" modes. Flip-X negates the X step and pre-offsets the source; Y/X clipping
to the 512×512 buffer is applied before draw (`:480`–`:512`).

### 4.4 Graphics-ROM unpack (`init_gfxrom`, `midyunit_m.cpp:247`)
The gfx ROMs store **2 bits per plane**; the blitter reads **1 byte per pixel**. For
Smash T.V. (`bpp=6`, `midyunit_m.cpp:374`) three plane-halves are combined:
`pixel = d1 | d2<<2 | d3<<4` (6-bit pixel, 0–63). On real hardware this expansion is the
gfx-ROM byte-lane wiring; in the core it is done in the blitter read path.

### 4.5 Palette (`paletteram_w`, `midyunit_v.cpp:247`)
- Format **xRGB-1555**: `0 RRRRR GGGGG BBBBB`. Each 5-bit channel → 8-bit via `pal5bit`.
- **Smash T.V. is 6bpp → 4096 palette entries**, `m_palette_mask = 0x0FFF`
  (`yunit_cvsd_6bit_slow`, `GAME()` at `midyunit.cpp:3864`).
- **pen_map** (6bit, `:86`): a 16-bit frame-buffer word maps to a 12-bit palette index via
  `((word & 0xC000) >> 8) | (word & 0x0F3F)`.

### 4.6 Scanline output (`scanline_update`, `:543`)
Per visible line: source = `m_local_videoram[(rowaddr<<9)&0x3FE00]`, walk `coladdr`, apply
`pen_map`, index the palette → RGB. `rowaddr` comes from the 34010's DPYADR/DPYSTRT;
`heblnk`/`hsblnk` from its horizontal-timing registers.

### 4.7 Video timing (Smash T.V.)
`screen.set_raw(pixclk×2, 506, 90, 500, 289, 20, 276)` (`midyunit.cpp:1303`): pixel clock
`24 MHz/6 = 4 MHz` ×2 pixels/clk; **~400×256 visible**, ~60 Hz, `ROT0` (horizontal). The
exact H/V totals come from the 34010's own timing registers at runtime.

---

## 5. Sound board — Williams **CVSD** (`williams_cvsd_sound_device`)

The Y-unit "slow" games (Smash T.V., Trog, High Impact) use the CVSD board. Complete
chip list (`williamssound.cpp:186`):

| Device | Clock | Role |
|--------|-------|------|
| **MC6809E** CPU | `8 MHz / 4 = 2 MHz` (E-clock) | sound program |
| **YM2151** (OPM) | **3.579545 MHz** | FM music → open core **`jotego/jt51`** |
| **HC55516** CVSD | (clocked by 6809 writes) | speech / digitised effects |
| **MC1408** DAC | (fed by PIA port A) | 8-bit sample DAC |
| **6821 PIA** | — | glue: PA→DAC, PB→talkback, CA2→YM2151 reset, IRQA→6809 FIRQ, IRQB→6809 NMI, YM2151 IRQ→CA1 |

**Sound memory map** (`williams_cvsd_map`, `williamssound.cpp:170`):

| Range | Function |
|-------|----------|
| `0x0000–0x07FF` (mirror 0x1800) | 2 KB work RAM |
| `0x2000–0x2001` (mirror 0x1FFE) | YM2151 r/w |
| `0x4000–0x4003` (mirror 0x1FFC) | 6821 PIA r/w |
| `0x6000` (mirror 0x07FF) | CVSD digit-clock **clear** |
| `0x6800` (mirror 0x07FF) | CVSD clock **set** |
| `0x7800` (mirror 0x07FF) | ROM **bank select** |
| `0x8000–0xFFFF` | banked ROM (u4/u19/u20, 0x8000-byte banks) |

**Command path:** main CPU writes `0x01E00000` (`cvsd_sound_w`) → latch → 6809. The
CVSD "protection" for Smash T.V. is only a tiny writable scratch window inside sound-ROM
bank 0 (`SOUND_CVSD_SMALL`, region `0x9CF6–0x9D21`, `midyunit_m.cpp:374`) — trivial, not
a challenge-response.

---

## 6. Clocks — summary

| Clock | Value | Source |
|-------|-------|--------|
| TMS34010 input (Smash T.V.) | **40 MHz** | `SLOW_MASTER_CLOCK` |
| Pixel clock | 24 MHz/6 = 4 MHz ×2 = **8 MPix/s** | `STDRES_PIXEL_CLOCK` |
| Sound 6809 E-clock | 8 MHz/4 = **2 MHz** | `CVSD_MASTER_CLOCK/4` |
| YM2151 | **3.579545 MHz** | `CVSD_FM_CLOCK` |

---

## 7. Protection — **Smash T.V. has none (main CPU)**

`init_smashtv()` sets `m_prot_data = nullptr` (`midyunit_m.cpp:376`). The generic
challenge-response protection (`cmos_enable_w`/`protection_r`, a FIFO of magic words that
returns a per-game `data_sequence`) is **inactive** for Smash T.V. — `protection_r`
returns the reset value. Trog, Strike Force, High Impact, MK etc. *do* carry
`protection_data` tables; Smash T.V. does not. This is a major reason it is the ideal
first Y-unit target.

The only Smash-T.V. "protection" is the CVSD scratch RAM in §5 — a handful of writable
bytes in the sound CPU's map. Reproduce as plain RAM.

---

## 8. Inputs / DIPs (Smash T.V. — twin-stick)

`input_r` reads 6 ports at `0x01C00000`:

- **IN0** (16 bits): P1 Move (8-way, bits 0-3 U/D/L/R) + P1 Fire (bits 4-7), P2 Move
  (bits 8-11) + P2 Fire (bits 12-15). Classic dual-stick.
- **IN1**: bit0 Coin1, bit1 Coin2, bit2 Start1, bit3 Tilt/slam, bit4 Service (no-toggle),
  bit5 Start2, bit6 Service1, bit7 Bill, bit9 Coin3. Active-low.
- **IN2**: unused.
- **DSW**: bits 0-5 = coinage table, bit6/bit7 unknown, bit14 rotary-joy enable, bit15
  test switch. Active-low. (Coinage only latches into CMOS on a full factory reset.)

---

## 9. ROM manifest (set `smashtv`, rev 8.00) — for the MRA

| Region | File | Off | Size | Notes |
|--------|------|-----|------|-------|
| maindata (34010, 16-bit LE) | `la8_smash_tv_game_rom_u105.u105` | 0xC0000 | 0x20000 | **even** bytes |
| maindata | `la8_smash_tv_game_rom_u89.u89` | 0xC0001 | 0x20000 | **odd** bytes |
| gfx | `la1…u111` / `u112` / `u113` | 0x000000/0x020000/0x040000 | 0x20000 ea | plane set 0 |
| gfx | `la1…u95` / `u96` / `u97` | 0x200000/0x220000/0x240000 | 0x20000 ea | plane set 1 |
| gfx | `la1…u106` / `u107` / `u108` | 0x400000/0x420000/0x440000 | 0x20000 ea | plane set 2 |
| cvsd:cpu (6809) | `sl2…u4` | 0x10000 (+reload 0x20000) | 0x10000 | bank |
| cvsd:cpu | `sl2…u19` | 0x30000 (+reload 0x40000) | 0x10000 | bank |
| cvsd:cpu | `sl2…u20` | 0x50000 (+reload 0x60000) | 0x10000 | bank |
| plds | `a_5346_3044_{1,5,6,7}` | — | 0x32f ea | EP610 fuse maps (U8/U52/U53/U65) |

---

## 10. T-unit / Z-unit deltas (for the paywalled cousins MK / MK2 / NBA Jam)

Same TMS34010 + blitter + palette architecture. Differences that matter to a core:

| Aspect | Y (Smash T.V.) | Z (NARC) | T (MK, NBA Jam) |
|--------|----------------|----------|-----------------|
| 34010 clock | 40 MHz | 48 MHz | **50 MHz** |
| Colour depth | 6bpp / 4096 pal | 8bpp / 8192 pal | 6bpp / 4096 pal (+ extended) |
| Sound board | CVSD (6809+YM2151+HC55516) | **NARC** (dual 6809 + CVSD) | **ADPCM** (6809+YM2151+**OKI6295**), later **DCS** (ADSP-2105) on MK2/NBA-JamTE+ |
| Protection | **none** (Smash T.V.) | hidden RAM | full challenge-response `data_sequence` tables + hidden RAM; MK/MK2/NBA all guarded |
| Blitter | identical register set | identical | identical + minor mode extras |

**Consequence for the anti-paywall goal:** once a Y-unit core boots Smash T.V., the same
chassis reaches **Trog, Strike Force, High/Super-High Impact, and Mortal Kombat (Y-unit
rev)** by adding each game's protection table and the 4/6bpp switch. **MK-T / MK2 / NBA Jam**
additionally need the T-unit clock (50 MHz), the ADPCM (OKI6295) or DCS (ADSP-2105) sound
board, and their protection tables — a further, larger step (DCS/ADSP-2105 is its own
sub-project).

---

## 11. Sources

- MAME `src/mame/williams/midyunit.{cpp,h}`, `midyunit_m.cpp`, `midyunit_v.cpp` (mirrored
  in `docs/mame-ref/`), and `src/mame/shared/williamssound.{cpp,h}`.
- 1988 TI *TMS34010 User's Guide* (`docs/spec/TMS34010_Users_Guide.pdf`; also the pinned
  spec of `birdybro/TMS34010_sv`).
- `birdybro/TMS34010_sv` docs (`docs/tms34010_sv-ref/`) for the register/interface model.
- EP610 JED fuse maps `pal/a_5346_3044_{1,5,6,7}.jed` (community dumps, 2025).
