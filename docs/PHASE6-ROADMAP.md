# PHASE 6 ROADMAP — Smash T.V. Y-unit → buildable MiSTer core

**Status:** the core is 100% Questa-verified as *functional* RTL — it boots, plays, renders the
arena, coins up, takes inputs, and the CVSD board plays the coin sound end-to-end. Everything is
BRAM-backed and single-cycle. **Phase 6 turns that functional sim into a DE10-Nano `.rbf`.** This
is the largest pre-silicon lift: it is wire-up + one real memory controller, not new game logic.

Entry chain: `STATUS.md` → `HANDOFF-2026-07-05-sound-fixed.md` → **this file**.
Reference chassis (a real building core): `../../Template_MiSTer-VIS/`.
Golden ref for any behavioral question: MAME 0.280 at `C:\tools\mame\mame.exe` (MAME-first doctrine).

---

## 1. Executive summary of the lift

Wrap the proven Y-unit core (`tms34010_core` + `yunit_memsys` + `yunit_video` + `williams_cvsd_board`)
in a Template_MiSTer `emu` module, replace the four BRAM stores that are too big for on-chip RAM
(gfx ROM ~1.15 MB unpacked and the 512×512×16 = 512 KB frame buffer) with a single SDRAM controller
behind an arbiter, keep the small/hot stores (program ROM 256 KB, main DRAM, palette 8 KB, CMOS 32 KB)
in BRAM, add read ports to `yunit_mem` so `yunit_video` can scan out, generate a `ce_pix` from the
PLL for the fixed external raster, mix the three CVSD audio sources into `AUDIO_L/R`, wire the MRA
ioctl download to fill program-ROM BRAM + gfx SDRAM + sound-ROM banks, and add the Quartus project
(`.qpf/.qsf/files.qip/.sdc` + a Cyclone V PLL). Each step is sim-gated before the Quartus build, and
the whole thing is validated on hardware in Phase 7. **Six workstreams, ~2 with real risk (SDRAM
arbiter, PLL/timing closure at 40 MHz); the other four are glue.**

---

## 2. Dependency graph / critical path

```
                         ┌──────────────────────────────────────────────┐
                         │  W6  Quartus project (qpf/qsf/qip/sdc + PLL)  │  ← must exist before ANY build
                         └───────────────┬──────────────────────────────┘
                                         │ provides clocks (40/12/~8 MHz) + device + timing
        ┌───────────────┬────────────────┼─────────────────┬──────────────────┐
        ▼               ▼                ▼                 ▼                  ▼
   ┌─────────┐    ┌───────────┐    ┌───────────┐    ┌───────────┐      ┌───────────┐
   │ W3 VIDEO│    │ W4 AUDIO  │    │ W5 MRA/   │    │ W1 SDRAM  │      │ (BRAM     │
   │ read    │    │ CVSD mix  │    │ ioctl/CMOS│    │ ctrl+arb  │      │  stays)   │
   │ ports   │    │           │    │           │    │           │      │           │
   └────┬────┘    └─────┬─────┘    └─────┬─────┘    └─────┬─────┘      └───────────┘
        │               │                │                │
        │  W3 needs only yunit_mem       │  W1 is the hard one; W5 (gfx/prog dest)
        │  read ports (BRAM) — NOT SDRAM │  and W3 (VRAM scanout read) both depend
        │  in the first cut              │  on W1 ONLY IF VRAM/gfx move to SDRAM
        └───────────────┴────────────────┴────────────────┘
                                         ▼
                         ┌──────────────────────────────────────────────┐
                         │  W2  emu / sys_top wrapper (ties all together) │  ← integrates W1–W5
                         └───────────────┬──────────────────────────────┘
                                         ▼
                              Quartus build → timing → RBF → Phase 7 HW
```

**Critical path:** `W6 (project+PLL) → W1 (SDRAM+arbiter) → W2 (emu integration) → build → timing`.
W1 is the single highest-risk, highest-effort item and everything downstream of the framebuffer/gfx
move waits on it. W3/W4/W5 are parallelizable and low-medium risk, and **W3+W4 can be done and
sim-gated against BRAM before W1 exists** (see the "de-risking sequencing" note in §3).

Key decoupling insight from reading the RTL: `yunit_memsys` already exposes the exact boundary
ports Phase 6 needs — `src_req/src_addr/src_data/src_ack` (gfx read), `int1` (LINT1), `snd_*`
(sound latch), `inputs[63:0]`, and the autoerase `erase_*` handshake. `yunit_dma.fb_*` already writes
the framebuffer through `yunit_mem`. So W1 does **not** require touching `yunit_dma` or `yunit_video`
logic — only re-backing `yunit_mem`'s `vram[]`/`gfx[]` arrays with an SDRAM adapter and adding the
video read port. This keeps the blast radius small.

---

## 3. Recommended IMPLEMENTATION ORDER (what unblocks what)

| # | Workstream | Why here | Gate |
|---|-----------|----------|------|
| **1** | **W6 skeleton (project + PLL only)** | Nothing builds without a `.qpf/.qsf/files.qip` and clocks. Get `Analyze & Elaborate` green on the *whole* RTL set (proves the VHDL/SV mixed-language + package order compiles under Quartus, not just Questa) before writing any new RTL. | Quartus elaborates all files, 0 errors; PLL locks in sim. |
| **2** | **W3 video read ports (BRAM-backed)** | Smallest, unblocks a real RGB frame in sim + emu without SDRAM. Add `vram_raddr/rdata` + `pal_raddr/rdata` read ports to `yunit_mem`; instantiate `yunit_video` in `yunit_memsys`; fold palette `& 0x0FFF`. Reuse existing `tb_yunit_frame` dumps to verify RGB vs MAME. | `tb_yunit_video` RGB matches MAME frame; sync timing matches `set_raw`. |
| **3** | **W4 CVSD audio mix (BRAM sound ROM)** | Independent of SDRAM (sound ROMs are small, stay BRAM). Build `cvsd_audio_mixer.sv`; wire `williams_cvsd_board` outputs → `AUDIO_L/R`. Sound already plays in sim; this is level-scale + CDC + clip only. | `tb_audio_mixer` unit vectors pass; e2e coin sound no clip/overflow. |
| **4** | **W1 SDRAM controller + arbiter** | The hard core of Phase 6. Do it after W3/W4 so the "does the game still render/sound" regression harness already exists to catch SDRAM-induced breakage. Re-back `yunit_mem` gfx + VRAM via an SDRAM adapter preserving the field-access contract. | `tb_yunit_frame_sdram` byte-identical to BRAM baseline; latency measured. |
| **5** | **W5 MRA / ioctl / CMOS** | Needs W1's SDRAM write path (gfx dest) + BRAM prog-ROM dest to exist. Finalize MRA offsets vs the loader; build ioctl region-split; wire CMOS save/load. | ROM download fills all regions; CRC/self-test passes; CMOS persists. |
| **6** | **W2 emu / sys_top wrapper** | The integration cap — ties W1–W5 to the framework. Mostly done incrementally as W2 scaffolding grows through steps 1–5; final pass connects everything + tie-offs + CONF_STR. | Full Quartus build passes P&R + timing; boots in sim at emu level. |

**De-risking rationale:** the two-cut strategy is deliberate. **Cut A (steps 1–3):** get a
*BRAM-only* emu that builds and shows a real frame + audio on hardware — even if gfx+FB in BRAM
blows the M10K budget (it will: 512 KB FB + 1.15 MB gfx ≫ ~5.6 Mb on-chip), this cut is a *sim + partial-synth* milestone that proves video/audio/inputs wiring in isolation. **Cut B (steps 4–6):**
move the two big arrays to SDRAM so it actually fits and closes. This orders the *scary* SDRAM work
behind a working regression harness, exactly per the "measure don't theory-fix" rule.

---

## 4. Per-workstream file-level plan (condensed)

### W6 — Quartus project + PLL  ·  effort: HIGH  ·  new files
- **`Arcade-SmashTV.qpf`** — 1-line project, Quartus 17.0.2 Lite (match Template's `LAST_QUARTUS_VERSION`).
- **`Arcade-SmashTV.qsf`** — copy Template.qsf optimization block verbatim (SEED, PHYSICAL_SYNTHESIS_*,
  OPTIMIZATION_TECHNIQUE=SPEED, `source sys/sys.tcl`, `source sys/sys_analog.tcl`, `source files.qip`).
  Set `TOP_LEVEL_ENTITY=sys_top`, `GENERATE_RBF_FILE ON`. Add `VERILOG_MACRO "MISTER_ARCADE=1"` if used.
  Add `set_global_assignment -name VHDL_INPUT_VERSION VHDL_2008` and `VERILOG_INPUT_VERSION
  SYSTEMVERILOG_2012` (needed: CVSD board + jt51 are VHDL, everything else SV).
- **`files.qip`** — ordered file list: **(1)** `rtl/pkg/yunit_pkg.sv` FIRST (package); **(2)**
  `rtl/tms34010/rtl/tms34010_pkg.sv` then the 12 core `.sv` (exclude `rtl/tms34010/sim/**` — TBs);
  **(3)** `rtl/yunit/*.sv`; **(4)** `rtl/sound/williams_cvsd/*.vhd` + `mc6809*.v` + `pia6821.vhd` +
  `hc55564.vhd` + `gen_ram.vhd`; **(5)** jt51 `.qip`/`.v` (from `rtl/sound/jt51/`); **(6)**
  `rtl/sound/smashtv_snd_rom.sv`; **(7)** new SDRAM files; **(8)** new `emu.sv`.
- **`sys/`** — copy from Template_MiSTer-VIS **unchanged** (owns all DE10-Nano pins, hps_io, ascal,
  audio_out, DDR, HDMI). Do NOT edit sys/ (off-spec, wiped on sync — see reference_mister_framework memory).
- **`rtl/pll/pll_core.qip` + generated PLL** — Cyclone V ALTPLL/IOPLL: in 50 MHz → out **40 MHz**
  (TMS34010, `SLOW_MASTER_CLOCK`), **12 MHz** (CVSD master), and a **video clock** producing an
  8 MHz `ce_pix` domain (pixel clock = 24/6 ×2 = 8 MPix/s per HW-ref §4.7/§6). 40 MHz from 50 MHz needs
  a fractional/VCO multiple (e.g. VCO 400 MHz ÷10=40, ÷~33≈12; use the MegaWizard, don't hand-pick).
- **`Arcade-SmashTV.sdc`** — `create_clock 20ns` on `FPGA_CLK1_50`; `derive_pll_clocks`;
  `derive_clock_uncertainty`; `set_clock_groups -asynchronous` between {clk_40m, clk_12m, clk_vid,
  clk_sdram, hps/hdmi clocks}; `set_false_path` async inputs (coins/buttons) and status bits crossing
  into clk_40m (they already pass through hps_io sync + we add 2FF).
- **Interfaces:** `CLK_50M`, `HPS_BUS`, all of `emu_ports.vh`; clocks out: clk_40m, clk_12m, clk_vid + ce_pix.
- **Risks:** 40 MHz timing closure on the 32-bit bit-addressed 34010 datapath (ALU/shifter/field
  decoder). Mitigate: retiming ON (already in Template qsf), and the CPU is only 40 MHz (25 ns) — generous
  vs modern cores. First `Analyze & Elaborate` will surface any Quartus-only SV/VHDL parse issues the
  Questa flow hid.

### W3 — video-out (yunit_video → framework)  ·  effort: MEDIUM  ·  modifies yunit_mem, yunit_memsys
- **`rtl/yunit/yunit_mem.sv`** — add synchronous read ports: `input [FB_ADDR_W-1:0] vram_raddr` →
  `output [15:0] vram_rdata` (1-clk), and `input [11:0] pal_raddr` → `output [15:0] pal_rdata` (1-clk).
  Read `vram[]`/`pal[]` in a clocked block (same arrays; infer dual-port BRAM — see risk). No storage change.
- **`rtl/yunit/yunit_memsys.sv`** — add video output ports (`vid_r/g/b`, `hsync/vsync/hblank/vblank/de`,
  `ce_pix` in, `vblank_irq` out); instantiate `yunit_video`; connect its `vram_raddr/pal_raddr` to the
  new `yunit_mem` read ports; route `vblank_irq → erase_start` (with `erase_row0=DISP_ROW0`,
  `erase_lines=V_ACT`) to drive the autoerase engine per-frame.
- **`rtl/yunit/yunit_video.sv`** — NO logic change (already parameterized, already does the 3-stage
  pipeline + `pen_map6`). **One fix:** palette fold — `pal_raddr = pen_map6(vram_rdata)` already yields a
  12-bit index; confirm the `& 0x0FFF` mask semantics match MAME `midyunit_v.cpp:88` (pen_map6 already
  returns 12 bits so this is effectively satisfied — verify, don't assume).
- **`rtl/pkg/yunit_pkg.sv`** — add the video-timing constants as named params (currently defaulted in
  `yunit_video`): from `set_raw(pixclk×2, 506, 90, 500, 289, 20, 276)` → H_TOTAL≈506, V_TOTAL≈289,
  ~400×256 visible, ROT0, ~60 Hz. **Reconcile** the current `yunit_video` defaults (H_TOTAL=616,
  V_TOTAL=288) against these MAME numbers — this is a real discrepancy to resolve before HW.
- **Interfaces:** `ce_pix` (8 MHz enable off clk_vid), RGB888 out, sync/blank/de out, `vblank_irq` pulse.
- **Risks:** (a) VRAM is now triple-accessed (CPU RMW via field engine + blitter `fb_*` write + video
  read) — Cyclone V M10K is true dual-port only; the third port needs time-multiplexing or a banked/
  mirrored copy. De-risk with an early Quartus P&R of `yunit_mem` alone. (b) H_TOTAL reconciliation above.

### W4 — CVSD audio → framework  ·  effort: MEDIUM  ·  new mixer, modifies emu
- **`rtl/audio/cvsd_audio_mixer.sv`** (new) — inputs: `ym2151_left/right[15:0]` (signed),
  `speech_out[15:0]` (signed), `pia_audio[7:0]` (unsigned DAC). Sign-extend PIA (`<<8` into signed 16b),
  weighted sum (start YM=1.0, speech=0.5, PIA=0.25), saturate to ±32767. Register on the framework
  `sample_ce` (48 kHz off `CLK_AUDIO` 24.576 MHz).
- **CDC:** the CVSD board runs at 12 MHz; latch its outputs and 2-FF-sync the jt51 `sample` strobe into
  the 24.576 MHz audio domain, then sample the (stable) L/R/speech words. Low rates → simple latch+sync suffices.
- **`emu.sv`** — instantiate `williams_cvsd_board` (`clock_12` from PLL, `reset` from sound latch bit,
  `reset_pon` from power-on; `sound_select/sound_trig` from `yunit_memsys.snd_select/snd_trig`); wire
  mixer → `AUDIO_L/R`; set `AUDIO_S=1` (signed). Framework `audio_out.sv` (in sys/) already does IIR
  filter + DC block + attenuator — feed it `core_l/core_r`.
- **Interfaces:** board outs (4 signals) → mixer → `AUDIO_L/R[15:0]`, `AUDIO_S=1`.
- **Risks:** gain balance is empirical (no spec) — tune against a MAME `-wavwrite` reference. PIA path may
  need the analog RC LPF MAME models; if raw it may be noisy — start it low-weighted.

### W1 — SDRAM memory map + controller  ·  effort: HIGH  ·  new sdram+arbiter, modifies yunit_mem/memsys
- **Region allocation (from reading `yunit_mem` params):**
  - **→ SDRAM:** unpacked gfx `gfx[0:0x180000-1]` bytes = **1.5 MB reserved / ~1.15 MB used** (blitter
    `src_*` reads; CPU gfx-window `0x02000000` reads used only by boot checksum), and **VRAM**
    `vram[0:0x40000-1]` × 16b = **512 KB** framebuffer (blitter `fb_*` write + video scanout read).
  - **→ BRAM (stays):** program ROM `rom[0:0x20000]`=256 KB (reset path, hot), main DRAM `ram[]`,
    palette `pal[0:0x2000]`=8 KB (hot, per-pixel scanout read), CMOS `nvram[0:0x8000]`=32 KB (paged,
    rare, battery-backed). Rationale: SDRAM latency amortizes over 512-word blits + streamed scanlines;
    small hot stores stay single-cycle in M10K.
- **Controller choice — REUSE, don't invent:** a proven **darfpga `sdram.sv`** (MT48LC16M16, "1×8b
  write / 2×16b read") is **already vendored in-repo** at
  `rtl/sound/vhdl_joust2/vhdl_joust2_sdram/rtl_dar/sdram.sv` (25-bit byte addr, `we/di[7:0]/rd`, ~128 MHz).
  It shares the darfpga lineage of the CVSD board. Lift it to `rtl/sdram/sdram.sv` rather than writing a
  PHY from scratch. (Also present: `spyhunter-mister/rtl/sdram.sv`, `vis/gnw-reference/rtl/sdram.sv`.)
- **`rtl/sdram/sdram_arbiter.sv`** (new) — 4 requesters into the 1 SDRAM port: **A** CPU gfx-window read
  (rare), **B** blitter `src_*` gfx read, **C** blitter `fb_*` VRAM write, **D** video VRAM scanout read.
  Policy: video **D** gets a guaranteed slot per pixel (streaming, latency-hidable by a small line FIFO);
  CPU **A** highest on-demand; blitter **B/C** round-robin. Refresh highest priority (bypass).
- **`rtl/sdram/sdram_port_adapter.sv`** (new) — the field-access bridge. `yunit_mem` already isolates
  `word_idx = mem_addr[31:4]`, `bit_off = mem_addr[3:0]` and does a 3-word RMW window; the adapter
  fetches the (up to) 3 SDRAM words for a straddling field, merges locally (reuse the existing merge
  logic), returns the field. **This is the A0005 straddling risk zone — the field contract in `yunit_mem`
  is the spec the adapter must preserve byte-for-byte.**
- **`rtl/yunit/yunit_mem.sv`** — replace the `gfx[]` and `vram[]` array reads/writes with adapter
  requests (keep the *decode* + field logic; only the backing store changes). VRAM read port from W3
  routes through the arbiter's D channel.
- **Interfaces:** SDRAM pins (`SDRAM_DQ[15:0]/A[12:0]/BA/nRAS/nCAS/nWE/nCS/CKE/DQML/DQMH/CLK`, already in
  `emu_ports.vh`); internal req/ack per port; `sdram_ready` gate for post-download reads.
- **Risks:** (1) 4-source arbitration starving video → tearing (mitigate: line FIFO + guaranteed D slot,
  sim worst-case CPU+blitter). (2) CDC 40 MHz CPU / ~100+ MHz SDRAM / 8 MHz video (2FF sync all
  req/ack). (3) field straddle = up to 3 SDRAM reads per CPU access (rare — measure in sim, accept).
  (4) refresh during a long blit (refresh = top priority, can interrupt). (5) confirm DE10 SDRAM part /
  width from `sys/sys.tcl` before locking the adapter width.

### W5 — MRA / ROM manifest / ioctl / CMOS  ·  effort: MEDIUM  ·  modifies MRA, emu, mem
- **`mra/Smash TV.mra`** — already structurally correct (verified: interleave u105/u89 → 16-bit LE
  maindata; sound u4/u19/u20; 3 gfx planes ×3 chips). **Finalize offsets vs the loader** in emu:
  0x000000 maindata (256 KB) → prog-ROM BRAM; 0x040000 sound (192 KB) → CVSD banks; 0x070000/0x0D0000/
  0x130000 gfx planes → SDRAM.
- **ioctl split in `emu.sv`** — decode `ioctl_addr` ranges → destination: maindata to `yunit_mem` prog
  ROM (BRAM, de-interleave already handled by MRA interleave), sound to `williams_cvsd_board`/
  `smashtv_snd_rom` banks, gfx planes to SDRAM. **gfx unpack decision:** load planes *raw/packed* to
  SDRAM and let the existing blitter `src_*` read path unpack (matches sim `make_gfx_hex.py` formula
  `pixel = p0 | p1<<2 | p2<<4`), OR pre-unpack during download to a byte/pixel SDRAM region. Prefer the
  **pre-unpacked** region (simpler read path, sim already models unpacked `gfx[]`) unless SDRAM capacity
  forces packed. `sdram_ready` gates game gfx reads until download completes.
- **CMOS/NVRAM (`yunit_mem` `nvram[0:0x8000]`)** — 4 pages ×0x1000 words, paged by control bits[7:6]
  (already implemented in sim). Add MiSTer save/load: expose CMOS BRAM as a save-state/NVRAM image the
  framework persists (hps_io NVRAM mechanism), load on boot, snapshot on change/exit. Honor the
  write-protect latch (`0x01C00060` cmos_enable_w, already a flip-flop in sim).
- **Interfaces:** `ioctl_download/addr[26:0]/dout[7:0]/wr/index`; CMOS save image to framework.
- **Risks:** non-power-of-2 region sizes (sound 192 KB) at region boundaries; CMOS persistence depends on
  DE10 flash/RTC (may slip to Phase 7); boot-checksum gfx-window read must match MAME unpack exactly.

### W2 — emu / sys_top wrapper  ·  effort: HIGH  ·  new emu.sv (~350–450 LOC glue)
- **`rtl/emu.sv`** (or `Arcade-SmashTV.sv`) — the module with the `emu_ports.vh` signature. Instantiate:
  `hps_io` (CONF_STR: aspect 4:3, coinage DSW, test switch, service, rotary-enable), `pll_core`,
  `yunit_memsys` (+ `tms34010_core` — wire `mem_*` + `lint1_in` ← `int1`), `yunit_video` (via memsys),
  `williams_cvsd_board` + `cvsd_audio_mixer`, `sdram` + arbiter, and pass RGB/sync to the framework
  video path (VGA_* / CE_PIXEL / CLK_VIDEO). Build the input encoder: pack `joystick_1/2` + coins/start/
  service/DSW into `yunit_memsys.inputs[63:0]` **active-low** as `{DSW, IN2, IN1, IN0}` (remember: the
  game reads coins as the upper half of one 32-bit read at 0x01C00000 spanning {IN1,IN0} — see Phase 4
  memory note). Tie off unused framework signals (DDRAM, SD, UART, USER_IO) exactly as `Template.sv` does.
- **Reset/CE tree** — power-on reset counter after `pll.locked`; `status[0]`/OSD reset; 2FF-sync status
  bits into clk_40m; derive `ce_pix` (8 MHz) and 6809 E-clock enable (12→2 MHz, ÷6) as clock enables.
- **Interfaces:** full `emu_ports.vh`; internal clk_40m/clk_12m/clk_vid + all core buses.
- **Risks:** PLL lock vs reset release ordering (100–200 ms POR after `locked`); CDC on every domain
  boundary; input packing must match the exact `{DSW,IN2,IN1,IN0}` active-low layout the sim proved.

---

## 5. Consolidated TOP RISKS + mitigations

1. **SDRAM 4-source arbitration → video tearing** (W1). CPU + blitter-read + blitter-write + scanout
   contend; if video starves, scanlines tear. → Guaranteed video slot + small line FIFO to hide latency;
   simulate worst-case (blit + CPU RMW) and measure scanout jitter before HW.
2. **40 MHz timing closure on the 34010 datapath** (W6). 32-bit bit-addressed ALU/shifter/field decoder
   on Cyclone V ALMs. → Retiming/register-dup already ON in Template qsf; 25 ns period is generous; if it
   fails, pipeline the field decoder or fetch (arcade core is timing-forgiving). Run `Analyze & Elaborate`
   FIRST to catch Quartus-only parse issues Questa hid.
3. **Field-access straddling across SDRAM word boundaries** (W1). The core's A0005 open question; a
   straddling field = up to 3 SDRAM reads + local merge. → The `yunit_mem` field engine IS the golden
   contract; the adapter must reproduce it byte-identically; gate with a straddling-specific TB and a
   frame-diff vs the BRAM baseline.
4. **VRAM triple-port contention** (W3/W1). CPU RMW + blitter write + video read on one array; M10K is
   only dual-port. → Time-multiplex through the arbiter (VRAM in SDRAM) or a mirrored scanout copy;
   early standalone P&R of `yunit_mem` to confirm inference.
5. **CDC metastability across 4 clock domains** (all). 40 MHz CPU / 12 MHz sound / 8 MHz video /
   ~100+ MHz SDRAM / 24.576 MHz audio. → 2-FF synchronizers on every req/ack + status bit; `set_clock_
   groups -asynchronous` in the SDC; no combinational logic between sync FFs.
6. **H/V timing reconciliation** (W3). `yunit_video` defaults (H_TOTAL=616, V_TOTAL=288) do NOT match
   MAME `set_raw(...,506,...,289,...)`. → Pin exact totals from `midyunit.cpp:1303` into `yunit_pkg`
   before HW; verify frame vs MAME.
7. **PLL lock / reset sequencing** (W2/W6). Releasing reset before PLL lock → 34010 starts on bad clocks,
   unrecoverable. → POR counter gated on `pll.locked`; synchronize reset release.
8. **Audio gain balance + PIA DAC path** (W4). No spec for the mix; PIA may need the analog LPF MAME
   models. → Tune vs a MAME `-wavwrite` capture; start PIA low-weighted; use the framework IIR filter.
9. **ioctl region-offset / gfx-unpack mismatch** (W5). Wrong offsets → ROM maps to the wrong region;
   boot-checksum gfx-window read must match MAME unpack. → Cross-check every offset vs the MRA + loader;
   prefer pre-unpacked gfx (sim already models it); gate reads on `sdram_ready`.
10. **DE10 SDRAM part/width assumption** (W1). Adapter width must match the actual board part. → Read
    `sys/sys.tcl` + `sys_dual_sdram.tcl` to lock the part (MT48LC16M16, 16-bit) before finalizing the adapter.

---

## 6. First 3 concrete commits to kick off Phase 6

1. **`phase6: Quartus project skeleton + Cyclone V PLL; Analyze & Elaborate green`**
   - Add `Arcade-SmashTV.qpf`, `Arcade-SmashTV.qsf` (copy Template optimization block; set
     `TOP_LEVEL_ENTITY=sys_top`, VHDL_2008 + SV2012), `files.qip` (package-first ordered list of all
     synth RTL, TBs excluded), `Arcade-SmashTV.sdc` (create_clock + derive_pll_clocks +
     set_clock_groups async).
   - Copy `sys/` from `Template_MiSTer-VIS` unchanged; generate `rtl/pll/pll_core` (40/12/video clocks).
   - Add a placeholder `rtl/emu.sv` with the `emu_ports.vh` signature and all tie-offs (from `Template.sv`).
   - **Gate:** Quartus `Analyze & Elaborate` completes with 0 errors on the full RTL set (proves the
     mixed-language + package-order + Quartus SV subset — the first thing that could break outside Questa).

2. **`phase6-W3: yunit_mem video read ports + yunit_video instantiated in yunit_memsys`**
   - Add `vram_raddr/rdata` + `pal_raddr/rdata` synchronous read ports to `yunit_mem` (dual-port infer).
   - Instantiate `yunit_video` in `yunit_memsys`; expose RGB/sync/de/ce_pix/vblank_irq; route
     `vblank_irq → erase_start`.
   - Lift MAME `set_raw` H/V totals into `yunit_pkg` params; reconcile the 616/288 vs 506/289 discrepancy.
   - Add `sim/tb_yunit_video.sv` reusing existing `tb_yunit_frame` VRAM/palette dumps; **Gate:** RGB
     frame + sync timing match MAME.

3. **`phase6-W1a: vendor darfpga sdram.sv + sdram_port_adapter skeleton + straddle TB`**
   - Copy `rtl/sound/vhdl_joust2/vhdl_joust2_sdram/rtl_dar/sdram.sv` → `rtl/sdram/sdram.sv` (clean header,
     credit Till Harbaum / darfpga).
   - Stub `rtl/sdram/sdram_port_adapter.sv` (word-idx↔byte-addr translate + 3-word field-merge, mirroring
     the existing `yunit_mem` field engine) and `rtl/sdram/sdram_arbiter.sv` (4-port skeleton, refresh
     priority).
   - Add `sim/tb_sdram_port_adapter.sv` driving straddling field reads/writes against the `yunit_mem`
     field contract as golden. **Gate:** adapter reproduces the field engine byte-identically on a
     straddle-heavy vector set (de-risks A0005 before wiring into the datapath).

---

*Each phase is sim-gated with self-checking testbenches before the Quartus build (birdybro methodology
+ the "measure don't theory-fix" rule). No step is "done" on build-success alone. MAME 0.280 remains the
golden reference for every behavioral question.*
