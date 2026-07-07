# HANDOFF — 2026-07-05 — sprites merged + SOUND ROOT-CAUSED & FIXED (e2e coin plays)

Supersedes `HANDOFF-sprites-sound-RESUME.md` (whose SOUND root-cause was a
**misdiagnosis** — see below). Entry chain: STATUS.md → this file.

## TL;DR
- **Sprites: DONE + committed.** BRAVO P0018 + CHARLIE autoerase, unit-verified.
- **Sound: the "jt51 timer bug" was a MISDIAGNOSIS.** Real cause = a sim ROM-read
  timing bug that failed the sound self-test's ROM checksums. **FIXED + the
  game-driven e2e coin sound now PLAYS.**

## Commits this session (branch `main`)
```
e2b2aab sound e2e: coin sound PLAYS end-to-end with the async-ROM fix (coin@50M)
3735c9c sound FIX: smashtv_snd_rom async (combinational) read — fixes checksum
5f96dc6 sound: DISPROVE the "jt51 timer heartbeat" misdiagnosis (MAME-diff)
af670be Merge branch 'squad-charlie-autoerase'            (CHARLIE autoerase)
4509157 sprites P0018: yunit_dma overrun guard gates S_ROW only (missing sprites)
```

## SPRITES (tasks 1–3) — done
- **P0018** (`4509157`): `yunit_dma` `S_WRITE` gate `!row_overrun && pix_we` → `pix_we`
  (the overrun guard belongs on S_ROW only; cur_off already points at the next row
  by S_WRITE). `sim/tb_yunit_dma_matrix.sv` = **187/187**, 9266 golden writes.
- **CHARLIE autoerase** (merge `af670be`): `tb_yunit_autoerase` 3/3; mem/memsys green.
- **Re-render** (Questa `tb_yunit_state`, 32M): game reaches gameplay (gstate→0x18),
  0 illegal ops. Post-P0018 poststart frame byte-identical to pre-fix (this static
  instant doesn't hit the overrun boundary — P0018 is proven at the unit level).
- **MAME arena golden** captured (Lua coin+start inject → snapshot; scratchpad
  `mame_arena_golden.png`). Ours coherent but sparser + empty HUD vs MAME →
  remaining sprite completeness is **DELTA-level** (which blit modes/geometry the
  game submits), OPTIONAL follow-up.

## SOUND (task 4) — root-caused + FIXED + e2e-confirmed
**The handoff's "YM timer heartbeat dies → fix jt51" is WRONG.** Measured: the
"heartbeat death at 1.4s" is the NORMAL end of the sound board's boot delay loop
as it enters the power-on SELF-TEST (RAM test + 6× ROM checksum, ints masked ~2s).
MAME behaves identically (YM re-arms flat after frame 70). jt51 timer / 6809 stack
/ YM busy all golden-fine.

**Real bug (found via MAME-first + offline proof):** `rtl/sound/smashtv_snd_rom.sv`
used a **registered 1-clk-latency read** (`always @(posedge clk) data<=mem[addr]`,
"to match joust2 timing") but the real ROM is ASYNC. The self-test checksums each
32KB bank with a rapid `SUBA ,X+` sweep → the 1-clk latency fed STALE bytes → the
6 checksums FAILED IN SIM even though the ROM DATA IS PROVABLY CORRECT (offline:
all 6 satisfy `(sum+bankval+0x50)&0xff==0`). A failed checksum diverts the 6809 to
the `$9F52` error-ramp boot (~27M cyc), so the board is still booting when the game
inserts the coin → SILENCE.

**FIX** (`3735c9c`): combinational read `always @(*) data = mem[addr]`. VERIFIED
(`tb_snd_cksum`): all 6 banks compute the golden checksum + PASS
(bank2=52 6=56 1=51 5=55 4=54 0=50). **e2e** (`e2b2aab`, `tb_yunit_sound`, pristine
ROM, coin@50M): board reaches operational ~47M (SNDPC→0x804f/0x8003, YM re-arm
heartbeat resumes); post-coin SNDHIST **cvsd=496 ym=404 page=93** = coin sound
streams. **DONE.**

### Sound sim gotchas (READ before touching)
- Run checksum/e2e with **PRISTINE `sim/build/snd_u4.hex`**. The boot-delay
  fast-forward (patch 0x8112 `LDX #$5FFF`→`#$0010`, hex lines 276-277) MUTATES
  u4-lo → its bank-0 checksum changes 0x50→0x9e → false fail. Use the delay-FF
  only for NON-checksum probes.
- e2e coin must be sent AFTER the ~42M pristine boot (delay 14.9M + self-test
  15.4M + `$9F52` A=1 ~12M). Current tb_yunit_sound: coin@50M, MAX 58M.
- Single Questa FSE seat — **kill stray `vsim.exe` before launching** or you get
  "License checkout disallowed". `taskkill //F //IM vsim.exe //IM vish.exe //IM vsimk.exe`.
- Questa `-c` buffers piped stdout; watch `sim/transcript` (flushes live) for progress.

## Tooling added this session
- Probes: `sim/tb_snd_wedge.sv` (mc6809is pc/s/x + ring buffer), `sim/tb_snd_cksum.sv`
  (checksum read + pass/fail), `sim/tb_snd_neg.sv` (`$9F52` loop). tb_yunit_state /
  tb_yunit_sound instrumented (SNDPC/rearm, per-region SNDHIST).
- Goldens (scratchpad): `sound_golden.md`, `snddis_80/96.txt`, `snd9fa.txt` (MAME
  dasm of the 6809 sound boot/handler), `mame_arena_golden.png`, `arena_compare.png`.
- MAME-first method: `C:\tools\mame\mame.exe` 0.280 + Lua taps (YM writes, 6809
  regs, RAM-test, input inject) + `dasm ...,"cvsd:cpu"`. Sound CPU tag `cvsd:cpu`,
  YM `cvsd:ym2151`.

## NEXT (remaining)
1. (nice) let the running e2e finish → render `sim/build/snd_e2e.csv` to a WAV
   (like `make_wav.py`) as an audible deliverable.
2. **Task 6 — re-run the Phase-6 advance team** (emu scaffold / MRA / SDRAM;
   workflow script saved). Then Phase 6 build (biggest pre-silicon lift) → Phase 7 DE10.
3. (optional) sprite completeness DELTA (in-game blit-mode instrumentation vs MAME).
4. (upstream) note the async-ROM lesson: a HW-timing sync memory model breaks a
   functionally-timed CPU sim; async/combinational is faithful for functional sim.
