# Arcade-SmashTV_MiSTer — STATUS (single source of truth)

**Goal:** a free, open, community-buildable MiSTer FPGA core for **Smash T.V.** (Williams
Y-unit, 1990) — and a chassis that reaches the rest of the Y-unit family — to break the
Patreon paywall on TMS34010 arcade cores.

**Date started:** 2026-07-03 · **Phase:** 0 — research complete, scaffold up, integration not begun.

> **Shared private repo** (W-unit scoping snapshot): https://github.com/derpyder/Arcade-SmashTV_MiSTer — see [SHARED-SCOPING-REPO.md](SHARED-SCOPING-REPO.md) for what it contains + how to refresh it (no ROM data).

---

## TL;DR — the honest state

- The **only** thing that ever blocked an open Y/T-unit core is the **TMS34010** — a 32-bit
  bit-addressed graphics CPU that no framework wraps. Every existing FPGA TMS34010 was
  **closed/paywalled** (pram0d / "Coin-Op Collection", Analogue Pocket → MiSTer via Patreon).
- **That block is now gone.** `birdybro/TMS34010_sv` (Kevin Coleman, **MIT**) is an actively
  developed SystemVerilog TMS34010 with **122 instruction forms implemented** — including
  every graphics op Smash T.V. needs (PIXBLT/FILL/LINE/DRAV/PIXT with window clipping),
  MMTM/MMFM, CALL/RET/TRAP, DIV/MPY, shifts — and per-instruction self-checking testbenches.
  Vendored here at commit `39c7aaf` (2026-06-15).
- **Smash T.V. is the ideal first target:** it has **no main-CPU protection**
  (`init_smashtv` → `m_prot_data = nullptr`), 6bpp, the plain CVSD sound board, and small ROMs.
- **What remains is integration, not invention.** We write a Y-unit *wrapper* around the CPU:
  memory controller, DMA blitter, palette, video fetch, CMOS, and the CVSD sound board. All of
  it is fully specified by MAME (see `docs/HARDWARE-REFERENCE.md`) — no reverse engineering left.

**This is a multi-session build, not a one-shot RBF.** birdybro's core is sim-verified
per-instruction but **has never been run in a real game** — this core will be its first
shakedown, so expect integration bugs. The path is clear and tractable; the effort is real.

---

## Architecture decision (locked)

- **Chassis:** standard **`Template_MiSTer`** (`sys/` + `emu` + `hps_io` + MRA ROM load).
  **Not JTFRAME.** Rationale: the CPU is already framework-agnostic; self-contained =
  easier for the community to build (the whole point); matches the vector-core chassis the
  author already runs. We cherry-pick open sound IP (`jt51`) as standalone modules without
  adopting the framework. *(Confirmed with user 2026-07-03.)*
- **CPU:** `rtl/tms34010/` — vendored `birdybro/TMS34010_sv` (MIT). Pull updates with
  `git -C rtl/tms34010 pull` — it is under active development upstream.
- **Frame buffer + ROM:** SDRAM (gfx ROM ~576 KB + 512×512×16 frame buffer). Palette/CMOS/
  main-RAM in BRAM.

---

## Integration boundary (who provides what)

```
        ┌────────────────────────── emu (Template_MiSTer) ──────────────────────────┐
        │  hps_io · MRA ROM download · video (ascal) · audio · OSD/dips · SDRAM if   │
        └───────────────────────────────────┬───────────────────────────────────────┘
                                             │
        ┌──────────────────── rtl/yunit/yunit_top.sv (WE WRITE) ────────────────────┐
        │                                                                            │
        │   birdybro TMS34010_sv           │   Y-unit wrapper (this repo)            │
        │   ──────────────────────         │   ──────────────────────────           │
        │   • CPU + all 122 instrs         │   • yunit_mem  : bit-addr → Y memory map│
        │   • on-chip I/O regs             │   •            : field (1-32b) R/W glue │
        │   • video timing (needs wiring)  │   • yunit_dma  : sprite blitter (DONE*) │
        │   • interrupts (need LINT1 in)   │   • yunit_palette : xRGB1555 + pen_map  │
        │   • mem req/valid interface      │   • yunit_video   : scanline fetch→RGB  │
        │                                  │   • CMOS/NVRAM, control reg, inputs     │
        │                                  │   • williams_cvsd : 6809+jt51+HC55516   │
        └────────────────────────────────────────────────────────────────────────────┘
```

**CPU interface** (`tms34010_core.sv`): `clk, rst`, `mem_req/mem_we/mem_addr[32]/mem_size[6]/
mem_wdata[32]/mem_rdata[32]/mem_ack`, plus observability outs. Bit-addressed; `mem_size` =
field width. The wrapper's `yunit_mem` translates bit-address → the §3 memory map and
implements field R/W (matching `sim/models/sim_memory_model.sv` semantics).

---

## Roadmap (phased, sim-gated)

| Ph | Deliverable | Gate |
|----|-------------|------|
| **0** | Research + scaffold + vendored CPU + MRA + memory-map pkg + **DMA blitter RTL (✅ sim-verified, Icarus)** | ✅ done |
| **1a** | `yunit_mem`: bit-address decode + 1–32b field R/W (RMW, straddling) over ROM+RAM. **✅ sim-verified (Icarus, tb_yunit_mem 9/9)**: reset-vector read → 0xFFE0F5C0, first instr, cross-word field RMW + bit-preservation. | ✅ done |
| **1b** | Reset-vector read (P0001) + P0002 hoist; `tb_yunit_boot` boots the real 34010 through `yunit_mem`. **✅ PASSED (Questa)**: fetch[0]@0xFFE0F5C0, PC walks real code + branches, 0 illegal ops. **The old "stall" (0xfff4edd0–f150) is the normal boot RAM-test+GFX-checksum — finite, MAME-confirmed; our sim marches MAME's exact 23 descriptors (`tb_yunit_ramtest`). NOT a hang.** | ✅ done |
| **1c** | **★ CPU bug found+fixed+verified via MAME debugger (2026-07-04, P0003): ANDI immediate is one's-complemented — birdybro used `ALU_OP_AND` → every `ANDI` computed `Rd & ~K`. Fixed → `ALU_OP_ANDN`. Verified: FS1 16 not 0/32, palette stride matches MAME, `tb_immi_il`+`tb_yunit_boot` PASS.** | ✅ done |
| 2 | **CORRECTED (MAME-measured 2026-07-04): Smash T.V. is NOT interrupt-driven** — zero EINT, never programs DPYINT/INTENB/video-timing; midyunit.cpp asserts no main-CPU IRQ line. The loop is a **poll-driven blitter** (write DMA_COMMAND bit15=go, poll `dma_r` 0x01A80000 until bit15 clears). So Phase 2 = **wire `yunit_dma` into the integrated core** (reg↔DMA region, src↔gfxROM, fb→VRAM); `yunit_dma` already has the busy/done poll semantics. Fast-forward the ~140M-cyc POST in sim first. NO interrupt wiring needed. | blit polls advance; VRAM fills with sprites |
| 3 | `yunit_dma` integrated + `yunit_palette` + `yunit_video`; gfx-ROM unpack | ✅ **FIRST FRAME RENDERED 2026-07-05** — the integrated core (real CPU + yunit_memsys + fast-forward) draws the "CHECKING ROMS" attract screen; `sim/render_frame.py` on the VRAM/palette dump matches MAME's box-grid layout + colors. **En route, 5 real birdybro-core bugs found+fixed+verified vs MAME (P0003 ANDI, P0004 JRP cond, P0005 SRL/SRA K-form, P0006 PIXBLT 0-dim, P0007 MOVK/ADDK/SUBK 0=32).** After P0007 the **attract TEXT renders correctly** (U-number ROM labels, glyphs match MAME). Follow-ups: palette needs `&0x0FFF` fold in yunit_mem/video; wire yunit_video at system level (VRAM+pal read ports). |
| 3b | **✅ CUSTOM-CHIP SELF-TEST PASSES 2026-07-05 PM** — the `CUSTOM CHIP U99 BAD` gate is closed. Fixes: real gfx-ROM wired to the CPU window `@0x02000000` + blit source (`sim/make_gfx_hex.py`); `yunit_memsys` DMA reg FSM splits 32-bit field writes across two regs (WIDTH+HEIGHT); **P0008** (SUBI/CMPI immediates one's-complemented). `sim/tb_yunit_custchip.sv`: cmp#1 448/448, cmp#2 224/224, A0=0=PASS. Boot **reaches MAIN CODE `FFE0F8A0` with ALL 31 registers matching MAME** (after **P0009** SADDR + **P0010** DADDR PIXBLT-writeback fixes). |
| 3c | **✅ BOOT DERAIL FIXED 2026-07-05 late PM (P0011)** — the last main-code divergence (`ffea9090: JRLS` fell through where MAME takes it → illegal opcode at `fff0a78a`, cyc 1745583) was **MMTM/MMFM using opposite mask bit-orderings** (MMTM bit N = R(15−N); MMFM bit N = R(N)); birdybro mapped both identically, so a non-contiguous MMTM push (`ffea8df0`, `0x8b00`) mirror-swapped registers and the matching MMFM popped a code address into A0. Verified with `unidasm` (mask `0x8b00` = bit-reverse of `0x00d1`) + MAME `34010ops.hxx`. Post-fix: JRLS **taken** (matches MAME), all 31 regs still match at `FFE0F8A0`, and the boot runs with **NO derail through 6,000,000 cycles**, settling into a steady aligned loop (`ffe01e40..ffe02090` / `ffe0a2e0..ffe0a340`). Unit TBs `tb_mmtm`/`tb_mmfm`/`tb_mmtm_nflag` PASS. |
| 3d | **✅ DISPLAY-INTERRUPT WIRED + MAIN LOOP RENDERS 2026-07-05 (P0012)** — the "steady loop" was the game's **frame-synced main loop** (poll `ffe0a2e0` on RAM flag `@0x1086760`, set each frame by the **display-interrupt handler**; measured `ST.IE=1 INTENB=0x0404 DPYINT=0x9a VTOTAL=0x120`). The core had the interrupt machinery + a `tms34010_video` block emitting `dpyint_pulse` but **never wired them**; P0012 instantiates the video block in `tms34010_io_regs` and sets `INTPEND.DI` on the pulse. Now the CPU **takes the display interrupt**, the handler sets the flag, and the **main loop advances + renders frames** (`ffeaefc0`). MM TBs still PASS. |
| 3e | **✅ INTERRUPT/RETI DERAIL FIXED 2026-07-05 (P0013) — BOOT RUNS THE GAME.** The derail (RETI to VRAM after ~18 frames) was a **fetch/interrupt handshake race** exposed by P0012: `CORE_FETCH` asserts `mem_req`, the DI pends a cycle later, and the core ABORTS the in-flight fetch to take the interrupt — the aborted read's `mem_ack` is then misattributed to the interrupt's PC push, so that write is **never committed** (measured cycle-by-cycle: `ram[FFF9]` stays 0 after the push; the ST push commits). RETI returns to 0 → derail. Fix (`tms34010_core.sv` `fetch_inflight_q`): don't honour `int_take` while a fetch is in flight — take the interrupt at the next boundary (HW-correct). **Now the boot runs the interrupt-driven main loop with NO derail through 6M cyc; frame-advances (114) track render-calls (114) 1:1** (was 6084 vs 18), ~one DI/frame. *(False start: the derail first looked like a wrong DI vector — MAME `check_interrupt` confirmed DI=0xFFFFFEA0 was correct; reverted.)* MM TBs PASS. **NEXT:** dump+render a frame (`tb_yunit_frame`→`render_frame.py`) vs MAME; wire `yunit_video` for real RGB-out; then inputs/CMOS→sound→emu/MRA→DE10. |
| 4 | **✅ COIN-UP GATE PASSED 2026-07-05 (P0014 + P0015).** Inputs/CMOS-paging/control-reg wired in `yunit_mem`/`yunit_memsys` (packed active-low `inputs` port; CMOS paged by ctrl bits[7:6]×0x1000; videobank/cmos_page/autoerase captured; region-decode fix: only 0x01C offset≥6 = protection). Real inputs exposed TWO missing CPU instructions, both implemented: **P0014** `MOVE @SAddr,@DAddr` (0x05C0, abs-to-abs — used by the DI handler's palette copy) and **P0015** `MOVE *Rs(SOff),*Rd(DOff)` (0xB800, offset M2M — used by the COIN HANDLER at `ffe60ff0`). Key discovery: the game reads coins as the **upper half of one 32-bit read at 0x01C00000 spanning {IN1,IN0}** (no absolute IN1 ref exists — table-driven input descriptors at `ffeed480`). **MEASURED (tb_yunit_state, 30M cyc): coin at 24M → coin-sound latches (0xFD50/0xFF50) → NO illegal opcode → CMOS credit/audit records in the Williams value+complement format (`@01400090<=1` coin counter + `@01401100<=1` + complements) → game continues clean. THE GAME COINS UP.** Investigation: ultracode 4-lens workflow + 3 long Questa runs; false leads killed en route (`ffeafcb0` is a service-menu wait, not the coin routine; the `CMPI C8h` gate is a software WATCHDOG (`JANC FFE0F5C0` reboot), not a boot gate; blank CMOS is fine — game writes its own defaults incl. high-score table). Game-state map: `@10865A0` 0x30=boot/title 0x40=service 0x10/0x18/0x50=attract/game. All TBs PASS (also fixed tb_immi_il's stale P0008 SUBI/CMPI vectors). **PHASE 4 COMPLETE — THE GAME PLAYS: ✅ 2026-07-05 (P0016).** The static-screen stall after coin-up was the missing **external LINT1 pin**: the game's drawing is a blit QUEUE pumped by the INT1 ISR (`ffe00000`) — DMA-done asserts LINT1 (MAME `dma_callback`), COMMAND writes clear it. `yunit_dma.blit_irq` had the exact semantics since Phase 0 but was never connected (the 2026-07-04 "poll-driven, no interrupts" note was true only of the POST). P0016 wires blit_irq → memsys.int1 → new core pin `lint1_in` → INTPEND.X1P mirror (X/Z-safe: ~99 legacy core TBs run unchanged). **VERIFIED (32M-cyc run): screens advance, coin → sound + credit, START → gstate 0x30→0x10→0x18 (GAME), and the post-START frame shows REAL GAMEPLAY** (player sprite, HUD/score panels matching MAME's arena, weapon/prize icons; CPU actively in the pump ISR). Detective work en route: scheduler proven healthy (walker probe: both boot tasks dispatch + run); the lone orange line on the static screen = the version box's first and only blit; the workflow's "walker never dispatches" call was disproven by measurement. All TBs PASS. | boots to attract/self-test, coins up, **GAME PLAYS** ✅ |
| 5 | CVSD sound board — **darfpga `williams_cvsd_board` vendored** (6809+jt51+hc55564+PIA; map == Y-unit). Adapt ROM banking to Smash TV sound ROMs + wire sound-latch. | music + speech in sim |
| 6 | Template_MiSTer `emu` wrap, SDRAM, MRA, OSD | **builds in Quartus**, timing met |
| 7 | Hardware bring-up on DE10-Nano | **boots + plays on the cab** |

Each phase is sim-gated with self-checking testbenches (birdybro's methodology + the
author's own "measure don't theory-fix" rule). No phase is "done" on build-success alone.

---

## Toolchain (measured 2026-07-03)

- **Sim wrapper unit tests: Icarus 12** (`/c/iverilog/bin`), via `sim/run.sh <tb>`.
  Two green: `tb_yunit_dma` (blitter), `tb_yunit_mem` (memory map + field engine).
- **Integrated core boot sim: needs Questa.** Icarus 12 **cannot parse** birdybro's
  core — it uses SV struct assignment patterns (`'{n:…,c:…}`) and `unsigned'()` casts
  (core.sv:1503–2370). birdybro's *ALU* TB does pass under Icarus, so it's specifically
  those constructs, not Icarus being weak. Quartus synth handles the full subset fine.
  - **Questa FSE 25.1std** (Questa 2025.2) installed at `/c/altera/25.1std/questa_fse/win64`.
    **The full design COMPILES clean** (0 errors) — via `vlog -svinputport=var` (typed
    ports) + the **P0002 declaration hoist** baked into the vendored core (PATCHES.md;
    25.1std enforces declare-before-use, which the P0002 hoist resolves). Run integrated
    TBs via `sim/run_questa.sh`. **Only blocker left: the license DATE** — the free FSE
    license was issued dated 04-Jul-2026 (UTC); the local clock (Pacific) reaches that at
    midnight, so vsim activates then (or set the clock forward with admin to run sooner).
    License files at `C:\altera\LR-17521{2,3}_License.dat`; `SALT_LICENSE_SERVER` set;
    bogus `LM_LICENSE_FILE` removed.
- Icarus gotchas already worked around (keep the patterns): hoist constant bit/part-
  selects to continuous assigns; `if/else` (not ternary) for enum next-state; `$signed`
  casts on narrowing; **don't** unroll big `for` loops (init a small RAM only);
  **don't** read a memory array through a continuous-assign function (it won't
  re-evaluate on array writes → stale reads) — sample arrays in a clocked block.

## Known risks (flag early, measure don't assume)

1. **First real-game shakedown of the CPU.** 122 instrs pass unit TBs but integrated
   behaviour (instruction interactions, timing) is unproven. Budget debug time.
2. **Field-access across word boundaries** — birdybro `A0005` is an open spec question.
   Smash T.V.'s blitter + 34010 PIXBLT stress unaligned field ops. High-risk area.
   *(2026-07-04: the FIRST real bug surfaced right here — not field straddling, but the
   `ANDI` immediate-complement bug (P0003) that fed the field-size registers. Fixed +
   MAME-verified. Field straddling itself: still watch it once video/blitter run.)*
3. **CPU video-timing block not yet wired to the I/O timing registers** (upstream Task 0097
   pending). We may need to wire it ourselves or drive video from the frame buffer directly.
4. **No external interrupt port** on `tms34010_core` — must add LINT1/LINT2 in (DMA-done IRQ).
   Small RTL addition to the CPU or a thin shim that pokes INTPEND.
5. **Not cycle-accurate yet** (birdybro `A0006`, cycle timing is Phase 6+ upstream). Smash T.V.
   is forgiving (DMA-done + DPYINT drive the loop), but watch for timing-sensitive effects.
6. **VRAM shift-register path** modelled functionally — we read the frame buffer directly for
   video rather than replicating the serial-out electrical cycle. Should be fine; verify.

---

## Repo layout

```
STATUS.md                     ← this file (source of truth)
HANDOFF.md                    ← current frontier / next concrete steps
docs/HARDWARE-REFERENCE.md    ← conclusive Y-unit chip/memory/video/sound reference
docs/spec/                    ← TMS34010 User's Guide PDF
docs/mame-ref/                ← MAME driver files (authority)
docs/tms34010_sv-ref/         ← birdybro core docs (interface model)
rtl/tms34010/                 ← vendored birdybro TMS34010_sv (MIT, commit 39c7aaf)
rtl/pkg/yunit_pkg.sv          ← memory-map + video constants (no magic numbers)
rtl/yunit/yunit_dma.sv        ← sprite DMA blitter (written; unverified — see HANDOFF)
rtl/yunit/*.sv                ← mem / palette / video / top (to write)
rtl/sound/                    ← CVSD board (to write)
sim/                          ← testbenches
mra/Smash TV.mra              ← ROM manifest for Template_MiSTer
pal/                          ← EP610 JED fuse maps (cross-check)
roms/                         ← smashtv.zip (not distributed)
```

## Attribution / licensing

- TMS34010 CPU: `birdybro/TMS34010_sv`, MIT, © 2026 Kevin Coleman. Keep `rtl/tms34010/LICENSE`.
- YM2151: `jotego/jt51` (to add) — its own license, credit jotego.
- Hardware behaviour derived from MAME (BSD-3, credit Alex Pasadyn, Zsolt Vasvari, Ernesto
  Corvi, Aaron Giles). **No MAME code is copied into RTL** — behaviour only.
- **No ROM data is distributed.** MRA loads the user's own `smashtv.zip`.
