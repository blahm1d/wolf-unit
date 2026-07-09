# Arcade-UMK3_MiSTer — STATUS (entry point)

## ★★★ CURRENT DIRECTIVE (2026-07-08) — BOOT DONE → HW REALIZATION (flash-first; DDR3 DEFERRED)
**Boot campaign is DONE.** Fresh-CMOS boot proven MAME-faithful byte-for-byte: the real `wolf_pic`
clears the anti-piracy handshake → FFBC0440 RETS (A0=0x1F/A1=0xA) → FFB9E110 input-poll idle → game
path. The near-blit seed proved impractical (needs device-internal state beyond the CPU regfile —
wolf_dma/video/PIC), so the byte-exact boot-PATH match + the proven blit MACHINERY (wolf_dma 160/160,
real blits) is SUFFICIENT proof. The next real first-frame is on the DE10. **Pivoted to HW.**

### The memory-architecture call — RESEQUENCED to flash-first (DDR3 deferred)
The VRAM→DDR3 port is fully SCOPED + verified (`DDR3-VRAM-PORT-PLAN.md`, scope `wf_72d531a0-f13`,
2026-07-08) — reuse STV's proven `9d9a6ef` impl: a 2-file copy-adapt (`wolf_vram_ddr_agent` verbatim +
`wolf_vram_ddr_top` with the 18→19-bit widen) + 1 scanout seam. TWO findings resequenced it AHEAD of a
flash:
1. **It's cheap + boot-smoke-INVISIBLE** (gated under `USE_DDR3_VRAM`/`SYNTHESIS`; the boot TB never
   compiles the DDR path → 8000/8000 safe by construction) and a **drop-in** for `vram_sdram_top` (STV
   proved the accessor interface identical). So the backend choice is a LATE, LOCALIZED swap — NOT a
   foundational decision.
2. **The emu-top / video-scanout integration DOESN'T EXIST YET** — no `wolf_top`/`wolf_video_top`;
   nothing drives `wolf_video`'s VRAM read; the top ties `DDRAM_*=0` and doesn't instantiate the wolf
   blocks (they live only in TBs). That integration is the REAL next phase and a prereq for ANY flash,
   DDR3 or not.

UMK3's genuine unknown is **"does it boot on silicon"** — the inherited ROM-plumbing (P0019/P0022),
clocking, and video-out have NEVER been validated on the UMK3 chip. Bandwidth is measured (179 MB/s peak
> single-SDRAM ceiling) with a proven fix already banked. So: **validate the real risk first** — emu-top
+ a diag flash on the simple SDRAM/BRAM VRAM path — **then drop in the banked DDR3 port when the cab shows
the predicted VRAM-scanout CPU crawl** (the STV symptom UMK3 inherits). This is STV's own sequence
(flash → find crawl → apply DDR3), smoother because we already own the fix.

### NEXT PHASE — emu-top realization for a FIRST DIAG FLASH → `EMU-TOP-REALIZATION-PLAN.md`
Scoped file-by-file (`wf_5f4ccd82-73f`). Build 3 new files cloning the **FIXED** STV structure
(the tree's `Arcade-SmashTV.sv` is the OLD copy MISSING P0019/P0022 — clone the fixed STV one):
- `rtl/wolf/wolf_video_top.sv` ← clone `yunit_video_top.sv` (wire `wolf_video ↔ yunit_scanline ↔
  scan channel`; `pal_raddr` 15-bit, `disp_row0` input, 400×254 timing).
- `rtl/wolf/wolf_top.sv` ← clone `yunit_top.sv` (SIMPLER — `vram_sdram_top` already lives in
  `wolf_mem`; just route `vsd_*`/`scan_*`). Bakes in **P0019** (`cpu_ce` /4) + **P0022**
  (`sdram_por` capture-reset) verbatim.
- `Arcade-UMK3.sv` ← clone the FIXED STV `Arcade-SmashTV.sv` (PLL, `hps_io` ROM download,
  `arcade_video`, `sdram_por`, `DIAG_BOOT` overlay mux).

**Director calls (first-flash de-risking, per `EMU-TOP-REALIZATION-PLAN.md`):** GFX **deferred
entirely** (prog ROM only — the diag overlay validates CPU/ROM/clock, doesn't render; erases the
32 MB SDRAM co-fit problem + drops the arb-widen risk); `disp_row0` tied 0; DCS audio, DDR3 VRAM,
full MK inputs all deferred; `unp_done=1`. First flash = MINIMAL plumbing validator.

**Diag overlay validates on the cab:** `cpu_ce` liveness (P0019) → accepted-IOL-count>0 +
`dl_rst_during` recovered (P0022) → reset-vec hex nonzero (ROM→CPU) → live-PC advancing in ROM
(CPU executing). That covers the entire inherited plumbing never yet run on UMK3 silicon.

**Build sequence:** (1) `wolf_video_top` + scanout-seam TB [PRIMARY RISK R1] → (2) `wolf_top` + e2e
TB → (3) `Arcade-UMK3.sv` + input map + prog-ROM demux → (4) UMK3 MRA (prog only) → (5) SDC +
Quartus/timing → (6) diag flash + cab. Boot smoke 8000/8000 stays green throughout (by
construction — new files not in the boot TB SRC).

**★ PROGRESS (2026-07-08/09 overnight, cheap/direct — no agents): FULL FIRST-FLASH BRING-UP.**
- ✅ **File 1** `rtl/wolf/wolf_video_top.sv` + `sim/tb_wolf_video_seam.sv` — **Gate 2 PASS** (279 px
  bit-exact vs direct `wolf_video`; scanout seam transparent, iverilog).
- ✅ **File 2** `rtl/wolf/wolf_top.sv` — **REBASED on the CAB-PROVEN STV `yunit_top`** (NOT the stale
  UMK3 copy). Caught a would-be dead flash: the naive clone had the async `clk_cpu` CDC (P0019 hazard)
  + rst-domained capture (P0022 black-screen bug) + single-latch iol (drops ROM words). The rebase
  bakes in **P0019** (CPU on `clk`+`ce_cpu`) + **P0022** (`sdram_por` capture) + P0020 iol-FIFO +
  derail diag VERBATIM. **Merged the fork-diverged TMS34010 core**: copied STV's P0019 core/divider/
  pc/regfile/status_reg + CDC, KEPT UMK3's decode.sv (**P0017 BTST preserved**) — diff-proved the only
  divergence is P0019(core)/P0017(decode). Wolf deltas re-applied (wolf_memsys/video_top/palram AW=15,
  400×254, 15-bit pal, 32-bit src, DCS+PIC tied off, gfx unpack disabled). **FIXED a fork size bug**:
  wolf prog ROM is 0x80000 W (u54/u63) → moved `VRAMW_BASE` 0xE0000→0x140000 (donor's landed INSIDE
  the wolf ROM). **sv2v -DSYNTHESIS CLEAN** (31 files, 0 err).
- ✅ **File 3** `Arcade-SmashTV.sv` emu — adapted: `CORE_TOP=wolf_top`, `CONF_STR A.UMK3`, prog-ROM-only
  demux (u54→lo be=01 / u63→hi be=10 → SDRAM ROMW+j, matches `make_maindata_hex.py`), sound tie-off,
  inputs inactive (deferred), keeps sdram_por/DDRAM/DIAG_BOOT wiring (wolf_top has the ports post-rebase).
- ✅ **MRA** `releases/Ultimate Mortal Kombat 3.mra` — umk3 (l1.2) u54/u63 prog-only, `<rbf>Arcade-UMK3`.
- ✅ **Build infra** `quartus/build_sv2v.sh` (wolf file list) + `build_hw.sh` (pipefail hardened) +
  `build_id.v`. **Quartus DIAG_BOOT build** → `releases/Arcade-UMK3.rbf`.
- ✅ **PRE-FLASH ADVERSARIAL VERIFICATION** (5-dim workflow: rebase / demux / sdram-map / MRA / core-merge,
  each refute-or-confirm). Found + **FIXED 1 real HIGH bug**: `wolf_top:226` left the Y-unit autoerase
  sweep LIVE (`erase_start=vblank_irq`) — the SDRAM VRAM path (vram_sdram_top) has NO internal enable
  gate (only the BRAM path is gated by `autoerase=0`), so it would wipe VRAM w/ pattern rows 510/511 +
  steal SDRAM bw EVERY vblank. Now `erase_start(1'b0)`, matching all 4 wolf TBs. (32→24 src truncation:
  refuted as harmless while gfx deferred.)
- ⚠️ **STALE-SHARED-FILE SWEEP (the recurring fork trap).** The UMK3 tree carried PRE-P0019/P0022 copies
  of shared files; each surfaced + was refreshed from STV: `tms34010 core`(5)+`yunit_mem_cdc`(P0019),
  `smashtv_diag2_overlay`(full tap set), **`rtl/sdram.sdc`** (the P0019 `cpu_ce` 4:1 multicycle — WITHOUT
  it the CPU can't close at 96 MHz single-cycle; adapted `yunit_top:yunit_top`→`wolf_top:wolf_top`). LESSON:
  a silicon fix spans RTL + CDC + **SDC** + generated files — audit the WHOLE set on a fork rebase, not
  just the top. See [[project_tms34010_shared_core]].
- ✅ **Cab guide** `HANDOFF-umk3-first-flash.md`: flash steps + overlay decode. **Expected reset-vec row1 =
  `FF8178E0`** (ground truth from `umk3_maindata.hex` rom[0x7FFFE]=78E0/rom[0x7FFFF]=FF81) = ROM landed.
- 🚧 **FIT BLOCKER FOUND (the real Stage-2 issue) → RAM ARCHITECTURE DECISION PENDING.** `quartus_fit`
  failed: design needs **695/553 M10K**. Root = **the Wolf main RAM is 0x40000 W = 4 Mbit ≈ 512 M10K
  alone** (16-bit packs 512 W/M10K), + the two 32768-colour palettes (pal 64 + palram 64 + nvram 48).
  wolf_mem indexes RAM by a **range check** (`rel < RAMW`), not a mask, so it can't be trivially aliased
  smaller (the upper half — where the 34010 stack lives — goes dead). **FIRST-FLASH WORKAROUND (done):**
  made `RAM_WORDS` a synth-overridable param (`wolf_memsys`/`wolf_mem`; sim + boot-smoke stay 0x40000);
  `wolf_top` shrinks it to **0x20000** → fits (~439 M10K). **SIM-VERIFIED (measure-don't-theorize): the boot
  smoke with RAM_WORDS=0x20000 reaches the io-poll matching ALL 8000 golden :maincpu PCs (bit-identical to
  full RAM)** — the early UMK3 boot fits the reduced RAM. So the reduced-RAM flash is a FULL plumbing +
  boot-to-io-poll validation (row1 + PC cycling in FFBBExxx + GREEN), not row1-only. (`RAM_WORDS` is a
  synth-only override; sim/boot-smoke default stays 0x40000.)
- ✅ **BUILD COMPLETE → `releases/Arcade-UMK3.rbf` (3.86 MB), DIAG_BOOT.** map/fit/sta/asm all 0-error.
  **Timing: the CPU / field-engine / video-scanout / palette / ROM-download paths ALL CLOSE** (P0019
  `cpu_ce` multicycle applied). The ONLY setup violation (all 40 worst paths, ≈-90 ns) is inside
  **`wolf_dma`** — the scaling-blitter draw-loop combinational chain `ix→o_r`. The blitter is **IDLE
  during the DIAG boot (0 blits at the io-poll)** so the path never toggles → off-the-active-path (the
  STV HQ2x precedent), rbf valid for the flash. **`wolf_dma` scaler pipeline (or a verified draw-loop
  multicycle) = a GFX-PHASE task** (before the blitter is actually driven). SDC nits (harmless): unused
  `clk_cpu`/`clk_snd` PLL taps optimized away → empty clock groups; 2 derail regs + `u_phy` patterns
  unmatched (diag-only / vacuous). **REAL FIX (the
  key open architectural task): main RAM → SDRAM (Partition-C).** Non-trivial — the field-engine RAM
  read/write must become multi-cycle (SDRAM wait states, like the existing VRAM `vsd_*` path) + a RAM arb
  region; AND it adds SDRAM contention (RAM + prog-ROM + VRAM on one 16-bit bus → CPU stall risk, the
  scanout-starvation class). Needs the MEASURED bandwidth call (SDRAM vs DDR3 vs hybrid).
- ✅ **MEASURED (2026-07-09, `mame-gospel/trace/vind_ram.lua` over the attract-demo fight @9536 blits/s):
  main-RAM PEAK = ~4.3 MB/s (r 2.4 / w 1.9). TRIVIAL** → the 4 Mbit RAM is a CAPACITY problem, NOT bandwidth
  — it FITS sharing VRAM's SDRAM (108+4.3=112 < ~120 ceiling). Real tradeoff = LATENCY (uncached off-BRAM =
  ~22% SDRAM / ~38% DDR3 CPU stall @ ~2.1M acc/s; a BRAM write-back cache kills it). **USER CHOSE OPTION 1:
  main RAM → VRAM's SDRAM, no cache (ship-and-measure).** (Measurement lore: attract demo w/ warm CMOS + NO
  input injection reaches gameplay; do NOT tap io/cmos 0x018/0x014xxxxx — stalls the io-poll boot.)
- ✅ **RAM → SDRAM IMPLEMENTED + VERIFIED (Option 1).** New `rtl/wolf/ram_sdram.sv` — a plain 1:1-word
  field↔SDRAM RMW accessor (byte-exact clone of the field engine's win/merged/mask math; NO VRAM byte-lane
  fold). `wolf_mem` diverts R_RAM to it via a new `M_RSD` state + `is_sdram_ram`, **BRAM `ram[]` array
  guarded out under `USE_SDRAM_RAM` (confirmed 0 decls in the blob → the ~512 M10K freed)**; PAL/CMOS stay
  BRAM. Arb got a 5th `rsd` channel @ RAMW_BASE=0x180000 (priority below scanout). memsys/top wire it;
  RAM_WORDS restored to 0x40000, shrink hack dropped. Design was Plan-agent-mapped first (§3). **VERIFIED:
  (1) sv2v elaboration clean — full SYNTHESIS blob + isolated USE_SDRAM_RAM-only path; (2) BOOT SMOKE PASS
  with RAM in SDRAM (real 34010, LATENCY-6 sdram_model on the rsd channel) — matches ALL 8000 golden
  :maincpu PCs → ram_sdram field math correct (the §5 discriminating gate — a wrong window/mask/RMW would
  diverge); (3) REGRESSION PASS — default functional-path boot smoke still 8000/8000 (guards didn't break
  it).** `USE_SDRAM_RAM` auto-on under SYNTHESIS; off in sim (add `+define+USE_SDRAM_RAM` for the SDRAM-RAM
  boot smoke via `run_questa_wolf_boot.sh`).
- 🔨 **Quartus build RUNNING** (full 0x40000 RAM in SDRAM, DIAG_BOOT) → confirms the fit (M10K should drop
  ~512 → well under 553) + produces `releases/Arcade-UMK3.rbf`.
- NEXT: confirm the fit + timing → **cab flash** (full-RAM DIAG: row1=FF8178E0 + PC in FFBBExxx io-poll,
  now with the real RAM); then MK inputs, gfx phase, DCS phase, DDR3 VRAM. wolf_dma scaler pipeline (the
  off-path -90ns timing violation) before the blitter is driven.

---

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
  cycle FSM, empirically confirmed cycle-accuracy is NOT needed). ✓ **Corpus sweep: 76/77
  tracks BIT-EXACT** (proof broadened 2→76; both latent nits still unreached; 0007 open).
  Next: the synth refactor. Detail in `../dcs-core/` (entry STATUS.md).
- **`rtl/wolf/` — the Wolf-unit video/memory** (fork of `rtl/yunit/`). **ALL DONE: `wolf_pkg` +
  `wolf_mem` (27/27) + `wolf_dma` (160/160) + `wolf_video`+`wolf_palram` (51/51) +
  `wolf_memsys.sv` (integrates all 4 blocks; connectivity TB PASS — blit→fb→VRAM readback via
  CPU + scan channel, dma_palette fold, blit_irq→int1, io/sound/pic/ctrl taps). ROM prep done
  (`sim/make_maindata_hex.py` → umk3 program hex; ROM_PROG_OFF=0x0; reset vec 0xFF8178E0; MAME
  maincpu PC golden). **★★ BOOT SMOKE RUNS (`sim/run_questa_wolf_boot.sh` under Questa FSE): the
  real tms34010 + wolf_memsys + umk3 ROM boot from reset vec 0xFF8178E0 and the :maincpu PC stream
  MATCHES MAME. The first "frontier" (DSJS @FF817A70) was a boot-TB PC-capture-granularity bug
  (dedup vs MAME's per-instr trace) — FIXED (`4eb0228`); boot advanced 13 → 212 matched instrs.**
  **FRONTIER @`CMP A0,A1 @FFB90080` — MEASURED + RESOLVED (NOT an RTL bug; a WARM-vs-FRESH CMOS
  oracle mismatch).** Two-sided register+read diff (additive `NOTE:` instrumentation in
  `tb_wolf_boot_memsys.sv` + MAME `mame-gospel/trace/jreq_a7.tr`): the code @FFB8FF80 is a boot
  checksum that sums BYTES read via `MOVB *A7` from a CMOS table at bit-addrs 0x014011A0..F0
  (A7 = 0x014011E0 = CMOS region, confirmed). MAME (warm nvram) reads 0x00/0x00/0x28/0xFF/0xD7 →
  A0=A1=0xFFD7 → Z=1 → JREQ@FFB902A0 taken. The DUT reads the SAME addresses (rd[13/17/20]
  addr=0x014011d0/e0/f0) and gets 0x00 → A0=0x0/A1=0xFFFF → falls through. **The CMOS decode +
  `cmos_r` read (wolf_mem.sv:335 sub-decode, :403 `nvram[rel]`) are byte-identical to MAME
  (midwunit_m.cpp:48-50 `return m_nvram[offset]`). The ONLY difference is CMOS INITIAL CONTENTS:
  the boot TB seeds nvram all-zero (wolf_mem.sv:282), MAME loaded a saved warm `nvram` file.**
  PROOF: re-running MAME with a ZEROED nvram (nvram_device::DEFAULT_ALL_0, midwunit.cpp:640) makes
  MAME ALSO produce A0=0x0/A1=0xFFFF/ST=0x20000830 @FFB90080 — byte-identical to the DUT. So the
  212-instr "frontier" is a stale ORACLE: `umk3_main_pc.ref` was captured with warm CMOS (its
  index 212 = FFB902F0 = the JREQ-TAKEN target); the DUT (fresh CMOS) correctly matches fresh-CMOS
  MAME (FFB902B0, fall-through). **Disproves the prior "wolf_mem/wolf_memsys read returns wrong
  data" hypothesis (a would-be false alarm; core/wolf RTL are correct).** NEXT (a separate task):
  either regenerate `umk3_main_pc.ref` from a FRESH-CMOS MAME run, or seed the boot-TB nvram to the
  warm pattern — then the boot advances past the checksum. No RTL fix.**

  **BOOT-BLIT MILESTONE ATTEMPT (warm-CMOS seed) — NEW FRONTIER NAMED = PIC/DCS io_r status gate,
  NOT a wolf_mem/DMA bug.** Built `sim/make_cmos_hex.py` (warm nvram → `build/umk3_cmos.hex`),
  a macro-gated `` `ifdef WOLF_CMOS_SEED `` `$readmemh` in `wolf_mem.sv:283` (OFF by default — the
  fresh-CMOS PC-diff gate `run_questa_wolf_boot.sh` still PASSES 8000/8000), and
  `sim/tb_wolf_boot_blit.sv` + `sim/run_questa_wolf_blit.sh` (drops the PC golden; taps the first
  `u_dma.trig_w` blit). **PACKING PROVEN (measured, not assumed):** `nvram.warm.bak` is 0xC000 bytes
  = 0x6000 uint16-LE byte-valued entries (all high bytes 0); CMOS word i = `{8'h00, file[2*i]}`. The
  DUT reads the seed back BYTE-EXACT (`byteidx 0x11D/E/F = 09/FF/F6`, verbatim the file) — so the
  seed + `cmos_r` path (midwunit_m.cpp:48) are correct. **RESULT: NO blit after 8M cycles;
  `max_pc=ffbbed00`.** Root-caused via two-sided diff: the warm `umk3_main_pc.ref.warm.bak` ITSELF
  spins 7498/8000 PCs in a tight loop @`FFBBEC80→ECB0→ECC0→ECD0→ED00` — disassembled (unidasm):
  `MOVE @0187FFC0h,A0 / BTST Ch,A0 / JRNE (exit) / DSJS A1`. `0187FFC0` = **io_r case 4** (ioshuffle
  `i%8`; midwunit_m.cpp:105-124) = `(picret<<12) | sound_state_r()`; the loop exits only when **bit12
  (PIC `status_r()` bit0) SETS** in response to the `MOVE A0,@1600000h` (PIC command write, =0x10 per
  cmosdisc.txt). The DUT stubs `pic_status=4'h0` + `snd_stat=0` → io_r case4 = 0x0000 forever → the
  poll never releases → the factory-init blit (which MAME issues far downstream, BLITS>0 only after
  ~60 emulated s) is never reached. **The blit is gated on the `midway_serial_pic` + DCS
  `sound_state_r` handshake, both NET-NEW integrations — NOT a wolf_mem CMOS-read, io_r-decode, or
  DMA-reg bug (all measured correct). The captured `nvram.warm.bak` (and all ~16 sibling captures)
  hold a running counter+checksum at 0x11D/0x11F, none matching the `03/FF/FC` instant in
  `cmoscheck_warm.txt`; no saved battery image reproduces MAME's live PIC/sound run-state.** NEXT (a
  separate task): integrate the PIC status/DCS `sound_state_r` so io_r case4 bit12 can set, then
  re-run `run_questa_wolf_blit.sh` — the tap will print the first blit for a decode diff vs
  `cmosdisc.txt` (CMD=C002 W=10 H=12 OFFLO=AFE6 …).

  **★ UPDATE (2026-07-07) — io-poll RELEASE PROVEN + P0017 verified + Questa runners hardened.**
  Added a PIC status stub to `sim/tb_wolf_boot_blit.sv` (`pic_status` bit0 → io_r case4 bit12).
  Measured (Questa, `run_questa_wolf_blit.sh`): PIC stub bit0 @cyc=3238 → the CPU reads io_r case4
  `A0=0x00001000` @cyc=7871 → the **io-poll RELEASES** (`max_pc ffbbed00→ffbbed10`, 18.6M PCs
  retired). This is the **P0017 discriminating gate**: the release requires `BTST Ch` to test bit12
  (P0017's TI 1's-complement bit-index); the buggy bit19 would AND `0x1000` to 0 → Z=1 → spin. The
  fresh-CMOS boot smoke CANNOT show this (A0=0x0000 there → bit12==bit19==0, fix invisible). **P0017
  independently VERIFIED this session:** static (unidasm `0x1E60`=`BTST Ch,A0`=bit12 == decode
  `~instr[9:5]&31`=12) + dynamic (this release) + no-regression (boot 8000/8000, wolf
  160/160+51/51+connectivity, DCS unchanged since `d7d4276`). **NEW FRONTIER (measure-next, NOT a
  blit yet):** boot advanced past the io-poll into the RAM test and soft-reported a readback mismatch
  `@FFBA6370` (got `0xb4`, expected `0xb6`) — a NAMED potential `wolf_mem` RAM read-back bug;
  classify via MAME-diff. Blit still not reached within 120M cycles (gated further downstream on the
  17-byte PIC serial read-back `pic_rdata`). Commits: blit gate `1a5912b`.
  **TOOLING HARDENED:** the 4 Questa runners now source `sim/questa_lock.sh` — single-instance
  nodelock serialization + orphan-vsim reap + real vsim pass/fail exit-propagation (fixes the
  orphaned-vsim-holds-the-single-license stall that wedged the dev autopilot, and the
  exit-0-on-license-failure fake-pass). Commit `0a25209`. The autopilot workflow gained a matching
  nodelock guardrail + a verifier coverage-check (a gate that passes without discriminating the
  change = PARTIAL, not CONFIRMED; deck `39189d8`).

  **★ FFBA6370 RESOLVED (2026-07-07) = ORACLE/HARNESS ARTIFACT — the THIRD frontier-artifact in a row,
  NOT a wolf_mem bug.** MAME-diff (3 blind agents + my independent re-verify): (1) **MAME NEVER executes
  FFBA6xxx** — 0 hits in a 2.65M-instr unconditional trace (io-poll FFBBEC80 = 21,566 hits for contrast;
  golden 8000-PC ref has 0 FFBA6). It is a **DIP/service-gated RAM self-test** (gate @FFBA2200 `JANE`,
  bit9 of IO word 0x0187FFA0) that real hardware skips → there is NO oracle for "expected 0xb6"; the
  harness's "expected" is self-referential (the DUT's own A6). (2) The "0xb6 vs 0xb4 = bit1 error" is a
  **BYTE-vs-HALFWORD capture artifact**: the routine writes FS1=32-bit and reads FS0=16-bit-ZEXT; the
  true iter-0 pattern is `0xB4B6` (`0x5A5A5A5A<<1|2`, ZEXT16) and `0xb6`/`0xb4` are its byte0/byte1 — the
  tap compared the two bytes of the SAME correct value. (3) The DUT reached this dead code ONLY via its
  APPROXIMATE warm-CMOS seed + PIC stub (upstream boot-gate divergence — same class as DSJS + CMP@FFB90080).
  **LATENT, recorded (unreachable): `vram_sdram.sv` S_FIN builds `vword` from 2 entries (documented
  "reads never straddle, measured", :7/66/70) → a boff=8 read truncates `0xb4b4`→`0x00b4`; only poked here
  because the dead RAM-test writes VRAM (A8=0x38 decodes R_VRAM 0x000, wolf_mem.sv:346) with a linear
  sweep — no REACHABLE path does a straddling VRAM read, so not a bug today.** **REAL NEXT STEP for the
  boot bring-up: the blit harness wandered into diagnostic code because its boot inputs/CMOS diverge from
  MAME — reaching the factory-init blit is gated on FAITHFUL boot-state (IO/DIP @0x0187FFA0 + CMOS + the
  PIC handshake matching MAME's normal-boot path past FFBA2200), the actual integration work, NOT a
  wolf_mem or 34010 bug.** Also: the RAM_TEST_FAIL tap in `tb_wolf_boot_blit.sv` has a mislabeled
  byte/halfword capture — fix or drop it if the harness is reworked to follow the normal-boot path.

## Roadmap
0. ✓ Fork Smash TV core; DCS core in progress (`../dcs-core`).
1. **Finish the DCS core** — ✓ autobuffer (2.6M) ✓ F19 ✓ synth-refactor SCOPED (D14) ✓
   **corpus sweep (76/77 bit-exact)** → execute the refactor (0007 root-cause pending). (See dcs-core.)
2. **Fork yunit → wolf video/mem** — ✓ `wolf_pkg` ✓ `wolf_mem` (27/27) ✓ `wolf_dma` (160/160)
   ✓ `wolf_video`+`wolf_palram` (51/51) ✓ **`wolf_memsys` (connectivity PASS)** → **boot smoke
   (Questa) → measure frontier → integrate (next)**.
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
