# Smash T.V. — Williams Y-unit MiSTer core — HANDOFF

**Frontier (2026-07-05 late PM): the MMTM/MMFM derail is FIXED (P0011). The boot now
runs with NO derail through 6,000,000 cycles.** The strong lead in the previous
frontier was correct: **MMTM and MMFM use OPPOSITE register-list bit orderings**
(MMFM: bit N = R(N); MMTM: bit N = R(15−N)), so the assembler emits mirror-image list
words for a matching push/pop pair — proven with `unidasm` on the real ROM (`MMTM
SP,A0,A4,A6,A7` at `ffea8df0` = `0x8b00`, the exact bit-reverse of `MMFM
SP,A0,A4,A6,A7` at `ffea8f70` = `0x00d1`) and against MAME's `34010ops.hxx`. birdybro
mapped both identically (A0026), so the `ffea8df0` MMTM pushed the mirror-image
register set and the `ffea8f70` MMFM popped a code address (`0xFFEA57B0`) into A0 →
`ffea9090: JRLS` fell through where MAME takes it → illegal opcode at `fff0a78a`
(cyc 1745583). **Fixed** in the core (`P0011`, `rtl/tms34010/PATCHES.md`, committed on
`yunit-local-patches`): the `ffea9090` JRLS is now **taken** (matches MAME) every time,
all 31 regs still match MAME at `FFE0F8A0` (identical pre/post fix), and the run reaches
a steady loop with no illegal ops. Unit TBs `tb_mmtm`/`tb_mmfm`/`tb_mmtm_nflag` PASS
(tb_mmtm now checks absolute stack layout; also fixed a pre-existing reset-vector
harness bug those TBs had from P0001). Measured via `sim/tb_yunit_derail.sv`
(`sim/derail_p0011.log` wrapper log + `sim/transcript` full output).

**Frontier update 2 (2026-07-05, P0012): the main-loop tick is now WIRED — the boot
takes display interrupts, advances the main loop, and RENDERS ~18 frames — then hits a
NEW derail on the interrupt RETI path.** The post-P0011 "steady loop" was the game's
**frame-synced main loop** (identified by `unidasm`): poll loop `ffe0a2e0` (`CALLA
ffe01e40` object/linked-list walker → `MOVE @1086760h,A0` → `JREQ` spin) waiting on a
RAM flag `@0x1086760` that the **display-interrupt handler** sets each frame (measured:
at the loop `ST.IE=1`, `INTENB=0x0404` DINT+INT2, `DPYINT=0x9a`, `VTOTAL=0x120`,
`HTOTAL=0xfc` — the game fully programmed the DI and only waited on `INTPEND.DI`). The
core had the full interrupt machinery + a `tms34010_video` block emitting `dpyint_pulse`
but never wired them; **P0012** instantiates the video block in `tms34010_io_regs` and
sets `INTPEND.DI` on the pulse. Now the CPU takes the DI, the handler sets the flag, and
the main loop advances + calls the per-frame render `ffeaefc0`.

**Frontier update 3 (2026-07-05, P0013): the interrupt/RETI derail is FIXED — the boot now
runs the interrupt-driven main loop with NO derail through 6M cycles, rendering frames
frame-paced.** The derail was a **fetch/interrupt handshake race**, exposed once P0012 made
the display interrupt asynchronous: `CORE_FETCH` asserts `mem_req` for a fetch, then (a
cycle later) the DI pends, `int_take` rises, and the core ABORTS the fetch to jump to
`CORE_INT_PUSH_PC`. But the memsys is still finishing the aborted read; its `mem_ack` lands
while the core drives the return-PC WRITE, so the core mistakes the read-ack for its
write-ack → **the PC push is never committed** (measured: `ram[FFF9]` stays 0 after the
push; the next word, the ST push, commits fine). `RETI` then returns to `0x00000000`.
**Fix P0013** (`tms34010_core.sv`): `fetch_inflight_q` — once a fetch is latched, ignore
`int_take` until `mem_ack`; the interrupt is taken at the next fetch boundary (HW-correct).
Verified: NO derail through 6M cyc, **frame-advances (114) now track render-calls (114)
1:1** (was 6084 vs 18), ~one DI per frame. *(False start recorded in PATCHES.md P0013: the
derail first looked like a wrong DI vector — it isn't; MAME `check_interrupt` confirms
DI=0xFFFFFEA0 etc. were correct. Reverted.)*

**Frontier update 4 (2026-07-05, Phase 4): THE GAME COINS UP (P0014 + P0015).** Wiring
real inputs put the game on its true attract path and surfaced the LAST two missing MOVE
forms: **P0014** `MOVE @SAddr,@DAddr` (0x05C0; DI handler palette copy at `ffe0e480`) and
**P0015** `MOVE *Rs(SOff),*Rd(DOff)` (0xB800; THE COIN HANDLER at `ffe60ff0`). Key
discovery: the game reads coins as the upper half of ONE 32-bit read at `0x01C00000`
spanning {IN1,IN0} — there is no absolute IN1 reference (inputs are table-driven via the
descriptor table at `ffeed480`); the sole `0x01C00010` ref (`ffeafcb0`) is a service-menu
button wait, NOT the coin routine (false lead, killed). Also: the `CMPI C8h` frame-flag
check at `ffe0e9c0` is a **software watchdog** (`JANC FFE0F5C0` = self-reboot if the main
loop stalls 200 frames), not a boot gate; and blank CMOS is fine (the game writes its own
defaults, incl. the high-score table — the early ~107 CMOS writes). **Measured
(tb_yunit_state, 30M cyc): coin at 24M → coin-sound latches (0xFD50/0xFF50 at
`ffe61220/ffe612b0`) → NO illegal opcode → CMOS credit/audit records (Williams
value+complement format: `@01400090<=1`, `@01401100<=1`, `@014010e0<=1` + 0xff/0xffff/0xfe
complements) → game continues clean (post-coin execution shifts to `ffe07870` ≈ press-start
wait).** Game-state map (`@10865A0`, writers found by MOVI back-scan): 0x30=boot/title
(cold-init `ffe0d930`), 0x40=service menu, 0x10/0x18/0x50=attract/game states.

**Frontier update 5 (2026-07-05, P0016): PHASE 4 COMPLETE — THE GAME PLAYS.** The
post-coin static screen was the missing **external LINT1 pin**: the game's drawing is a
blit QUEUE pumped by the INT1 ISR (`ffe00000`) — DMA-done asserts LINT1 (MAME
`dma_callback` → `set_input_line(0, ASSERT_LINE)`), any COMMAND write clears it (`dma_w`).
`yunit_dma.blit_irq` implemented exactly this since Phase 0 but was never connected (the
2026-07-04 "poll-driven / no interrupts" measurement was true only of the POST). **P0016**:
blit_irq → `yunit_memsys.int1` → new core pin `lint1_in` → INTPEND.X1P live mirror
(`=== 1'b1` X/Z-guard keeps ~99 legacy core TBs working unconnected). Detective chain that
got here: frame diffs proved the screen pixel-static → walker probe proved the scheduler
HEALTHY (both boot tasks dispatch; the workflow's "walker never dispatches" synthesis was
measured FALSE) → the title task drew exactly ONE blit (the orange version-box top strip —
identified by the cabinet owner) then yielded forever → MAME `dma_callback` named the pin.
**VERIFIED (tb_yunit_state, 32M cyc): screens advance; coin → sound + credit; START →
`@10865A0` 0x30→0x10→0x18 (GAME); post-START frame = REAL GAMEPLAY (player sprite,
HUD/score panels matching MAME's arena, icons). No illegal opcodes; all TBs PASS.**

**Open frontier — Phase 5 (CVSD sound) + visual polish, then Phase 6.** (1) **Phase 5:**
wire the vendored `williams_cvsd_board` (rtl/sound/) to the sound latch @0x01E00000 —
the game is live-writing it (coin sound 0xFD50/0xFF50 measured), so hookup gives instant
audible verification; adapt ROM banking to the Smash TV CVSD ROMs (sl2 u4/u19/u20).
(2) Visual: longer gameplay run + frame-by-frame diff vs MAME (arena should fill in);
palette &0x0FFF fold (§5.3); wire `yunit_video` for streaming RGB (§5.4); autoerase
(control bit4) is now relevant in-game — implement per MAME scanline autoerase.
(3) Phase 6 emu/SDRAM/MRA/Quartus (the big pre-silicon lift), Phase 7 DE10. Tooling:
`sim/tb_yunit_state.sv` (state tracker + coin/START + frame dumps), `tb_yunit_walker.sv`
(TCB/scheduler probe), `tb_yunit_dislice.sv` (DI slices), `tb_yunit_draw.sv` (blit/VRAM
counters). Everything below is for a fresh pickup.

---

## 1. What was fixed

**Eleven** real **birdybro-core** bugs (P0003–P0011, P0013–P0015, found by the MAME-diff method, §3) + **P0012** (display-interrupt *integration*) + three **wrapper** fixes (VRAM single-pixel, gfx window, DMA 32-bit reg write). All core patches are documented in `rtl/tms34010/PATCHES.md` and committed on core branch **`yunit-local-patches`** (core `main` stays at birdybro base `39c7aaf`).

| ID | Where | Bug (one line) |
|---|---|---|
| **P0001** | core `tms34010_pkg.sv:104`, `core.sv:2169/2472/2478` | Reset-vector read wired (`CORE_RESET_VEC=6'd38`) — required to boot a real game. |
| **P0002** | core `tms34010_core.sv:68` | Hoisted forward-referenced decls for Questa FSE 25.1std (vlog-2730). Behavior-neutral. |
| **P0003** | core `tms34010_decode.sv:691` | **ANDI immediate is one's-complemented** — every `ANDI` was wrong (`ALU_OP_AND`→`ALU_OP_ANDN`). |
| **P0004** | core `tms34010_pkg.sv:578`, `core.sv:2028`, `decode.sv:2021/2065/2270` | **JRP condition code** mislabeled `CC_LO`→renamed `CC_P`; evaluator `st_c`→`!st_n & !st_z`. |
| **P0005** | core `tms34010_core.sv:2336` | **SRL/SRA K-form** shifted by wrong amount — added `shifter_amount=(~k5)+1`. |
| **P0006** | core `tms34010_core.sv:2740` | **PIXBLT/FILL with a zero-dimension array hung** — now no-ops when ΔX==0 or ΔY==0. |
| **P0007** | core `tms34010_core.sv:1927` | **MOVK/ADDK/SUBK** constant field: value `k5==0` encodes **32**, not 0. |
| **P0008** | core `tms34010_core.sv` (`alu_b` mux) | **SUBI/CMPI (IW+IL) immediates are one's-complemented** (like ANDI) — `alu_b=~imm32`. `CMPI 505h` (enc `0xFAFA`) compared A3=0x505 vs `0xFFFFFAFA`→Z=0→fail. Surfaced by the custom-chip test. |
| **P0009** | core `tms34010_core.sv` (CORE_PBLT write-ack) | **PIXBLT leaves SADDR short by (pitch−width)** — final-row advance was gated `!pblt_done`; now advances to next row start (fixed B0). |
| **P0010** | core `tms34010_core.sv` (`rf_wr_data`, `INSTR_PIXBLT_LL`) | **PIXBLT XY-dest writes DADDR back linear, not XY** — now writes `{ystart+DY, xstart}` (fixed B2). |
| **P0011** | core `tms34010_core.sv` (mm iterator ~1003-1030, read port ~1180); `decode.sv` | **MMTM register-list mask is REVERSED vs MMFM** (MMTM bit N = R(15−N); MMFM bit N = R(N)). birdybro mapped both identically → MMTM pushed the mirror-image regs → MMFM popped a code addr into A0 → the boot derail. Unified iterator to highest-bit-first + `mm_reg_idx=15−iter` for MMTM. |
| **P0012** | core `tms34010_io_regs.sv` (video instance + INTPEND set) | **Display-interrupt source wired** (integration, was upstream Task 0097). Instantiated `tms34010_video`; set `INTPEND.DI` on `dpyint_pulse` (gated on `VTOTAL!=0`). Unblocks Smash T.V.'s frame-synced main loop → CPU takes DI, renders frames. Exposed the interrupt-RETI derail (→ P0013). |
| **P0013** | core `tms34010_core.sv` (`fetch_inflight_q`, CORE_FETCH gate) | **Interrupt taken mid-fetch aborted the fetch** → the aborted read's ack was misattributed to the interrupt's PC push → PC push dropped → RETI to 0 → derail. Fix: don't honour `int_take` while a fetch is in flight; take the interrupt at the next boundary. Now main loop runs interrupt-driven, no derail through 6M cyc (advances==renders). |
| **P0014** | core `pkg` + `decode.sv` + `core.sv` (IMM2 states) | **`MOVE @SAddr,@DAddr` (0x05C0) missing** — abs-to-abs mem-to-mem field move (5-word). Used by the DI handler's per-frame palette copy (`ffe0e480`); hit once real inputs put the game on its true attract path. New iclass + second 32-bit immediate fetch + 2-step read/write. |
| **P0015** | core `pkg` + `decode.sv` + `core.sv` (reuses IMM2) | **`MOVE *Rs(SOff),*Rd(DOff)` (0xB800) missing** — offset mem-to-mem field move (3-word). **Used by the COIN HANDLER** (`ffe60ff0`); the coin fired sound then derailed here. Post-fix: coin → sound → CMOS credit records → game continues. **COIN-UP GATE PASSED.** |
| **VRAM fix** | wrapper `rtl/yunit/yunit_mem.sv:244-252` | Single-pixel (8-bit) VRAM write corrupted the neighbour pixel → garbled text. Now writes exactly ONE `vram[]` index selected by `boff[3]`. Solid fills hid it; text exposed it. |
| **gfx window** | wrapper `rtl/yunit/yunit_mem.sv` (`R_GFX` in `read_word`) | CPU reads of the gfx ROM window `@0x02000000` returned 0; now serve MAME `gfxrom_r` packing from a real unpacked gfx array (`GFX_HEX`, `sim/make_gfx_hex.py`). |
| **DMA 32-bit reg write** | wrapper `rtl/yunit/yunit_memsys.sv` (DMA FSM) | A >16-bit field write to a DMA reg now writes reg N (low) AND reg N+1 (high). Old 16-bit-only FSM dropped HEIGHT (WIDTH+HEIGHT set via one 32-bit `MOVE`) → blit no-op. |

The **VRAM single-pixel fix is a WRAPPER bug** in the Y-unit memory controller (`rtl/yunit/`), NOT a core bug — it carries no `Pxxxx` marker and is not part of the P-series (those live in `rtl/tms34010/`).

Verify all core markers survive after any core pull: `grep -rn "P00\(0[1-9]\|1[0-2]\)" rtl/tms34010/rtl/` (P0001–P0012).

---

## 2. Commit state

**Core** (`rtl/tms34010/`, vendored birdybro, gitignored per `.gitignore`/`VENDOR.md`):
- `main` = `39c7aaf` (birdybro base, unchanged).
- Branch **`yunit-local-patches`** (currently checked out) holds the patches:
  - `815423b` P0001–P0003 · `0a1c90b` P0004+P0005 · `3a3ebe4` P0006 · `15029cd` P0007
    · `1154319` P0008 · `fd41e32` P0009+P0010 · `5abae9d` **P0011 (MMTM/MMFM mask reversed)**
    · `a29b93d` **P0012 (display-interrupt source wired)** · `25fa34b` **P0013 (fetch/interrupt handshake)**
    · `849a463` **P0014 (MOVE @,@)** · `840c4e3` **P0015 (MOVE *Rs(o),*Rd(o)) — COIN-UP**.
- Working tree clean (build dirs `work_*` are throwaway).

**Wrapper** (`D:/deck/fpga/smash tv/Arcade-SmashTV_MiSTer`), branch `main`, 8 commits, oldest→newest:
- `2a7dbfd` Initial commit (Phase 1c)
- `e7967b8` drop stray Questa artifact; gitignore `*.vstf`
- `50c2e76` Phase 2: blitter integration (`yunit_memsys`) + video scanout (`yunit_video`) + sim fast-forward
- `5671f13` docs: fast-forward + line-draw breadcrumb
- `d36557a` **First frame rendered: integrated core draws Smash T.V. attract screen**
- `a43f6af` docs: P0007 + custom-chip gate
- `ec387d7` `yunit_mem`: fix VRAM single-pixel writes
- `128b00d` docs: text rendering fixed; U99 gate is game-state

Only uncommitted content is ~16 throwaway scratch probe TBs (untracked) — safe to discard.

---

## 3. How each bug was found (the golden method)

**MAME is ground truth.** Every core bug was found the same way — use this for every next bug:

1. Boot the **fast-forwarded ROM** in Questa (`sim/run_questa.sh tb_yunit_boot`).
2. Hit a hang or wrong output.
3. `unidasm -arch tms34010` the offending loop to read the real instructions.
4. Trace the **same PC** in MAME with `-debug -debugscript` + `tracelog` register annotations.
5. **Diff** sim registers vs MAME golden values at that PC → the divergent instruction is the bug.
6. Fix it in the core (document in `PATCHES.md`), re-run, repeat.

The high-risk area for the next bug is field-access-across-word-boundary and birdybro `A0005`, now that video/blitter run continuously.

---

## 4. How to reproduce

**Toolchain split (load-bearing):** Icarus **cannot** compile the TMS34010 core (chokes on its SV struct-literals / typed ANSI ports under `default_nettype none`). So Icarus runs **wrapper-only** unit TBs; any TB that instantiates the real core must use **Questa FSE 25.1std**.

### Boot the integrated core (Questa)
```bash
cd "D:/deck/fpga/smash tv/Arcade-SmashTV_MiSTer/sim"
./run_questa.sh tb_yunit_boot        # default TB; real 34010 boots through yunit_mem
```
Questa gotchas (all mandatory on 25.1std):
- `VLOG_FLAGS="-sv -quiet -svinputport=var"` — `-svinputport=var` is required (vlog-2892) for the core's typed ANSI ports. The decl-before-use strictness (vlog-2730) is fixed by **P0002**, not a flag.
- SALT licensing: `SALT_LICENSE_SERVER='C:\altera\LR-175212_License.dat;C:\altera\LR-175213_License.dat'`. The script `unset`s the leftover bogus `LM_LICENSE_FILE=C:\nolicense.dat`. (Footnote: license valid-from **04-Jul-2026** — a system clock earlier than that makes `vsim` fail "start date in the future"; moot now.)
- Install path: `/c/altera/25.1std/questa_fse/win64`.

### Wrapper unit TBs (Icarus 12)
```bash
./run.sh tb_yunit_dma       # blitter, 6/6
./run.sh tb_yunit_mem       # memory map + 1-32b field R/W, 9/9
./run.sh tb_yunit_memsys    # mem+dma+memsys wrapper, program/trigger/poll-to-done blit
```

### Sim fast-forward (skip the ~140M-cycle POST)
```bash
python3 sim/make_ffwd_hex.py   # sim/build/smashtv_maindata.hex -> _ffwd.hex
```
One-word ROM patch at bit-address **`0xfff4ebf0`**: `0x0550 (SETF)` → `0x0135 (EXGPC B5)`, so the POST returns immediately with `B0=0` (caller `CLR B0` first). The script `assert`s `lines[idx]=="0550"` before patching (fails loudly if ROM layout shifted). **HW keeps the real POST** — sim-only. Input `sim/build/smashtv_maindata.hex` is ROM-derived from the user's `smashtv.zip` and gitignored.

### Render the first frame
```bash
./run_questa.sh tb_yunit_frame        # dumps build/vram_dump.hex (0x40000) + pal_dump.hex (0x2000)
python3 sim/render_frame.py           # -> frame.png (512x512, cropped 0,10,512,258)
```
`render_frame.py` mirrors MAME scanout: `pen6(w)={w[11:8],w[15:14],w[5:0]}` → palette xRGB1555 → RGB888. It folds the palette in software (`palf[off & 0xfff]`) because `yunit_mem` stores the palette unfolded (see §5.3).

### MAME golden-reference recipe
```
mame smashtv -rompath "D:\deck\fpga\smash tv\roms" -debug \
  -debugscript dbg.txt -seconds_to_run N -nothrottle -video none -sound none -window
# dbg.txt:  trace out.tr,0,,{tracelog " ;A9=%08X A11=%08X",a9,a11}
#           go
```
Regs in scripts: `pc a0..a14 b0..b14 st sp`; memory via `w@<bitaddr>`. Disasm with `unidasm -arch tms34010`. `-snapshot`/screenshot at `-seconds_to_run` gives an attract frame to diff against `frame.png` (ref saved as `sim/build/mame_ref.png`). Binaries: `C:/tools/mame/mame.exe` 0.280 + `unidasm.exe`.

---

## 5. Open next steps (priority order)

**Load first:** `STATUS.md` → this file → `docs/HARDWARE-REFERENCE.md` → `docs/mame-ref/`.

### 5.1 `CUSTOM CHIP U99 BAD` self-test gate  ← immediate blocker
Our self-test classifies the blitter/DMA path as *bad*. Render is already MAME-exact, so this is game-state.
- **Back-trace the message select:** the string draws via the traced glyph path (font SADDR `fff55ab8`); back-trace from the string-draw call to the `CMP`/`JR<cc>` that picks bad-vs-good. MAME-breakpoint it, diff the compared regs against our Questa run.
- **Two concrete suspects:**
  1. **Blitter-output detail** — compare our `dma_draw` VRAM bytes vs MAME `midyunit_v.cpp:dma_draw` (262-360) for the self-test's `command` mode. Watch the overrun guard (line 290), color-vs-pal|pixel modes (0x04-0x0f), and X/Y clip + flip rowbytes math (466-512, esp. `command & 0x10` xflip and `rowbytes=(rowbytes-width+3)&~3`). A 1-pixel/1-mode divergence is exactly what a signature check catches.
  2. **Fast-forward artifact** — the skipped POST may normally write U99's "good" status (a mainram word, or the real GFX-ROM checksum at `0x02000000`). **A/B test:** re-run with a *shrink-descriptor* fast-forward (run the real POST over tiny regions instead of skipping). If U99 goes good → it's a fast-forward artifact, not a blitter bug. Do this A/B **before** theorizing a core fix.
- **Also:** CPU reads of the gfx window `0x02000000` (`gfxrom_r`, `midyunit_v.cpp:116-124`) currently return **0**; if the test checksums gfx ROM, a stubbed 0 guarantees BAD. Wiring a real gfx source (§5.5c) may fix it directly.

### 5.2 Run past the boot delay loops → reach attract/gameplay
After attract draws, a legit long delay loop at **`fff48d20`** (`MOVI big,B6; DSJS B6`, ~18.8M iters). Patch it in sim like the POST (NOP/short-circuit the `DSJS` or seed B6 small); HW keeps the real loop. Watch for more `MOVI big,Bn; DSJS Bn` loops deeper in attract. Gate: TB reaches the sprite-list walker / main draw loop (hot PC ~`0xFFF4FC40`) and issues real per-frame blits.

### 5.3 Palette `&0x0FFF` fold (currently software-only)
MAME masks pens `offset & 0x0fff` (`midyunit_v.cpp:88/251`). `yunit_mem` stores the palette **unfolded** (0x2000 words at `YMAP_PAL_BASE`, `rtl/pkg/yunit_pkg.sv:23`); `render_frame.py` folds in software. Proper fix (either, both `& 0x0FFF`): mask the palette **write** index in `yunit_mem`, or the palette **read** index in `yunit_video`. **Keep the 0x2000 store — do NOT shrink to 4096** (that dropped upper-half writes before); fold the *index* only. Then `render_frame.py` can drop its software fold.

### 5.4 Wire `yunit_video` into the system path (real streaming RGB)
Both `rtl/yunit/yunit_video.sv` and `yunit_memsys.sv` exist and are Icarus-verified; the video path just isn't connected (frames are dumped offline today).
1. Add VRAM + palette **read** ports to `yunit_mem`, mirroring the `fb_*` write-port pattern → `vram_raddr→vram_rdata`, `pal_raddr→pal_rdata`.
2. Connect `yunit_video` to those ports in `yunit_memsys` (or `yunit_top`). It already does VRAM word → `pen_map6` → palette (xRGB1555) → RGB888, raster order, 3-stage pipeline, de/sync delayed 3.
3. Geometry: Smash T.V. = **slow/stdres** (512 cols, coladdr wraps `0x1ff`, display start row 0; the game never programs 34010 video-timing regs — external timing is ours). MAME ref: `scanline_update` (`midyunit_v.cpp:543-560`).
4. Apply the §5.3 fold on the video read index.
- Gate: real game streams an attract frame as RGB matching a MAME `-seconds_to_run` screenshot, no offline `render_frame.py`.

### 5.5 Later phases
- **(a) Inputs/CMOS/protection (Phase 4).** Y-unit map `midyunit.cpp:184-196`. Inputs `0x01C00000` (`input_r`); Smash T.V. layout `INPUT_PORTS_START(smashtv)` `midyunit.cpp:546` — IN0 twin-stick, IN1 coins/start/service/tilt, DSW coinage. CMOS/NVRAM `0x01400000` paged by control bits [7:6]×0x1000. Protection `0x01C00060`: `init_smashtv` sets `m_prot_data=nullptr` → **inert** (returns 0); only implement the `cmos_enable_w` write-enable latch (`BIT(~data,9)`). Control reg `0x01F00000`: bit5 videobank, bit4 autoerase, bits6-7 CMOS page. *(Smash T.V. having no protection is why it's the ideal first Y-unit target.)*
- **(b) CVSD sound (Phase 5).** Board vendored `rtl/sound/williams_cvsd/williams_cvsd_board.vhd` (darfpga, 6809 + jt51 YM2151 + HC55516 CVSD + 6821 PIA; GPL → whole core GPL). Sound latch `0x01E00000` (`cvsd_sound_w`, `midyunit_m.cpp:650-665`): wire `reset_write(BIT(~data,8))` + `write((data&0xff)|((data&0x200)>>1))`. Adapt banking to Smash T.V. CVSD ROMs (`sl2` u4/u19/u20 ≈192 KB). Gate: music+speech in sim.
- **(c) emu/SDRAM/MRA (Phase 6).** Template_MiSTer `emu` (`sys/`+`hps_io`+ascal+audio+OSD/DIPs). FB 512×512×16 + gfx ROM (~576 KB) → SDRAM; palette/CMOS/mainram in BRAM. Finish `mra/Smash TV.mra` (maindata `0xFF800000`, gfx `0x02000000`, CVSD ROMs). This delivers the **real gfx-ROM source** §5.1/§5.4 need. Gate: Quartus builds, timing met.
- **(d) DE10-Nano HW (Phase 7).** First hardware bring-up. Gate: boots + plays on the cab.

---

## 6. Repo / file map + gotchas

- **Wrapper repo:** `D:\deck\fpga\smash tv\Arcade-SmashTV_MiSTer\` — `STATUS.md`, `HANDOFF.md`.
- **RTL:** `rtl/yunit/{yunit_mem,yunit_dma,yunit_memsys,yunit_video}.sv`; `rtl/pkg/yunit_pkg.sv`; `rtl/sound/williams_cvsd/williams_cvsd_board.vhd` + `rtl/sound/jt51/`.
- **Core (vendored birdybro, MIT):** `rtl/tms34010/` — patches P0001–P0007 on branch **`yunit-local-patches`**, in `rtl/tms34010/PATCHES.md`; `main` = `39c7aaf`. Re-verify patches survive any `git -C rtl/tms34010 pull` (`grep -rn "P000[1-7]" rtl/tms34010/rtl/`); P0002 must be re-applied after a pull (`patches/hoist_p0002.py`).
- **Sim:** Questa FSE 25.1std for the integrated core, Icarus 12 for wrapper units.
  - Deliverable TBs (8): `tb_yunit_dma`, `tb_yunit_mem`, `tb_yunit_memsys` (Icarus); `tb_yunit_boot`, `tb_yunit_boot_memsys`, `tb_yunit_frame` (Questa); `tb_yunit_video` (Icarus); `tb_yunit_ramtest` (POST-sweep vs MAME golden list).
  - Scripts: `run.sh` (Icarus), `run_questa.sh` (Questa, default `tb_yunit_boot`), `make_ffwd_hex.py`, `render_frame.py`.
  - Fast-forward hex: `sim/build/smashtv_maindata_ffwd.hex`.
  - **Throwaway:** the other ~18 `tb_yunit_*` (a0probe, char, dydx, ffwd/ffwd2, fsprobe, glyphs, hang2/3, pbits, pblt/pblt2, prog/prog2, saddr/saddr2, tblread, …) are ad-hoc bug-hunt probes with hardcoded windows — safe to discard, don't treat as suites.
- **ROM data:** `*.hex`/`*.bin` are gitignored, ROM-derived from the user's `D:\deck\fpga\smash tv\roms\smashtv.zip` (present). Never commit ROM content.
- **MAME:** `C:\tools\mame\mame.exe` 0.280 + `unidasm.exe`.

**Key MAME driver anchors:** memory map `midyunit.cpp:184-196`; DMA/blitter `midyunit_v.cpp:262-524` (`dma_draw` 262, `dma_w` 422, done-flag `&= ~0x8000` 372); scanout 543-560; palette `paletteram_w` 247 + mask `0x0fff` 88; gfx pack `gfxrom_r` 116; CMOS/prot/input `midyunit_m.cpp:38-127`; CVSD latch `cvsd_sound_w` 650; Smash T.V. inputs `midyunit.cpp:546`; `init_smashtv` (no protection).

*Footnote: the earlier "boot stall" was a misdiagnosis (it was the normal ~140M-cycle POST, now fast-forwarded). Smash T.V. is poll-driven — no main-CPU IRQ is needed; any LINT1/LINT2 wiring is deferred and may only matter for other Y-unit titles.*
