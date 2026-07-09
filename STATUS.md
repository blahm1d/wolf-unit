# Arcade-UMK3_MiSTer — STATUS (entry point)

## ★★★ CURRENT DIRECTIVE (2026-07-08, user decision) — near-blit GATE, then PIVOT TO HW
The fresh-CMOS boot is PROVEN MAME-faithful byte-for-byte: the real `wolf_pic` clears the anti-piracy
handshake → FFBC0440 RETS (A0=0x1F/A1=0xA) → FFB9E110 input-poll idle → game path; boot-1 self-stamps
CMOS 0x11E. The factory-init blit is **~167M cycles deep** in gospel — too slow to grind from reset (a
worker run died at ~105M before it). **DO NOT grind the full 167M boot.**

REDIRECT to the near-blit **GATE** (isolates the 105M→167M blit-issuance stretch):
1. Dump MAME's state just BEFORE the first factory-init blit (freshreg.tr / a `-save` savestate at
   ~cycle 165M: VRAM + scratch RAM + CMOS + palette + CPU regfile/PC, at the point the boot is about to
   issue the DMA-command that fires the blit).
2. Seed that state into the boot-blit sim (memory-map alignment is known from wolf_memsys), run the
   final ~few-M-cycle stretch, and check: does the DUT issue the factory-init blit — **blits>0**, with
   CMD/W/H/OFFLO matching gospel (cmosdisc.txt: CMD=C002 W=10 H=12 OFFLO=AFE6)?
   (The blit MACHINERY is already proven — wolf_dma 160/160; this confirms the boot END-TO-END reaches
   and issues it.)

**GATE = blits>0 with gospel-matching params.**
- **If POSITIVE:** the boot-into-game campaign is DONE (proven end-to-end). Director: `status='done'` on
  the boot track and PIVOT to the **HARDWARE REALIZATION** — Partition-C memory (ARCHITECTURE-FITMENT.md:
  SDRAM burst controller + DDR3 objddr [reuse NS v1.3] + BRAM), inheriting STV's **P0019** (clk_sys+cpu_ce)
  and **P0022** (sdram_por capture-reset). Scope that as the next phase.
- **If the seed can't cleanly reproduce** (state-align issues): report the precise blocker; do NOT fall
  back to the 167M grind.

Everything up to the input-poll idle is byte-exact MAME-verified; this gate is the last sim proof before HW.

**★ UPDATE (gate ran, NOT green — director's refined call, 2026-07-08):** The near-blit DUMP works
(`75cf991`: MAME pre-blit state @cyc 166.3M — VRAM/RAM/CMOS/PAL + CPU A0-A14/PC=FF807260/ST). But the
seed CONSUME did NOT fire the blit (ran 130M cyc, blits=0). ROOT CAUSE: the dump captured only the
34010 **A-file** (A0-A14); the **B-file (B0-B14)** — the graphics-context regs the blit/PIXBLT uses —
was NOT dumped, so the DUT can't issue the factory blit. **ONE bounded refined attempt:** re-dump
INCLUDING B0-B14 (+ the real SP), re-seed (force A+B files + PC=FF807260 + ST at reset-release, and
OVERRIDE the reset vector so the DUT STARTS at the near-blit state instead of re-booting from reset),
run the ~1-2M-cycle tail, check blits>0 with gospel CMD=C002 W=10 H=12 OFFLO=AFE6. **EITHER OUTCOME →
PIVOT TO HW:** if blits>0 → gate GREEN, boot DONE → pivot; if the seed STILL can't reproduce (would need
device-internal state beyond the CPU — wolf_dma/video regfiles, PIC/DCS — impractical to capture), then
the byte-exact boot-PATH match (proven through the game path to FFB9E110, freshreg.tr) + the proven blit
MACHINERY (wolf_dma 160/160 incl real blits) is SUFFICIENT proof — mark the boot campaign DONE and pivot
to the Partition-C HW realization. **Do NOT chase the seed past this one attempt; do NOT grind 167M.**
The core is validated; the next real first-frame is on the DE10 anyway.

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
