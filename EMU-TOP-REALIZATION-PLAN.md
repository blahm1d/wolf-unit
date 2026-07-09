# UMK3 emu-top realization plan — FIRST DIAG FLASH (2026-07-08)

Goal: the MINIMAL integration that boots a real UMK3 prog ROM on the DE10 with a low-bandwidth
DIAG overlay validating the inherited ROM+clock+CPU plumbing on silicon (never yet run on the
UMK3 chip). Scope source: `wf_5f4ccd82-73f` (STV emu-top digest + UMK3 map + plan).

The UMK3 emu-top / video-scanout integration DOES NOT EXIST YET: no `wolf_top`/`wolf_video_top`;
nothing drives `wolf_video`'s VRAM read; the tree's `Arcade-SmashTV.sv` is the OLD verbatim STV
copy (ties `DDRAM_*=0`, instantiates `yunit_top`, MISSING the P0019/P0022 fixes). Build 3 new
files cloning the **FIXED** STV structure.

## Director calls (first-flash de-risking)
- **GFX: DEFERRED ENTIRELY.** Load prog ROM only (1 MB). The diag overlay validates CPU/ROM/clock
  — it doesn't render, so no gfx needed (boot-to-input-poll proven in sim with zero gfx backend).
  Erases the 32 MB SDRAM co-fit problem + drops R3 (arb 24→32-bit widen) off the critical path.
  Full gfx → DDR3 (Partition C) in the later phase alongside VRAM→DDR3.
- **DPYSTRT double-buffer: `disp_row0` tied `19'd0`** (single buffer A). No DPYSTRT tap exists in
  `rtl/` yet; base 0 renders POST/attract. NET-NEW tap deferred.
- **DCS audio: DEFERRED.** `snd_rdata=0`/`snd_stat=0`, snd outputs open, `AUDIO_L/R=0`, drop
  `clk_snd`. PIC stays (it's inside `wolf_memsys`, needed for the io-poll bit12 release).
- **DDR3 VRAM: DEFERRED.** `DDRAM_*=0` (keep `DDRAM_CLK=clk_sys`, no-CDC, harmless). SDRAM VRAM
  path (`USE_SDRAM_VRAM`) — WILL crawl (179 MB/s > ceiling); the low-bandwidth diag validates
  plumbing regardless. Drop in `DDR3-VRAM-PORT-PLAN.md` when the cab shows the crawl.
- **Inputs: minimal** (DIP defaults matching the sim-proven fresh-CMOS boot + coin/start); full MK
  6-button mapping deferred.
- **`unp_done`: tie `1`** (UMK3 gfx is flat 1 B/px — verify — so drop the planar-unpack FSM, else
  it phantom-holds `core_rst`). Since gfx is deferred anyway, no unpack path is exercised.

## The 3 files (all clone the FIXED STV structure)
### FILE 1 — `rtl/wolf/wolf_video_top.sv`  ← clone `rtl/yunit/yunit_video_top.sv:8-52`
CLONE-VERBATIM: instantiate `wolf_video` + `yunit_scanline` (reuse verbatim), wire
`vram_raddr/vram_rdata` between them, pass `scan_req/scan_addr/scan_data/scan_ack` up, pass
`pal_raddr/pal_rdata` up.
ADAPT: import `wolf_pkg`; `pal_raddr` 12→15-bit (`wolf_video.sv:73` `[14:0]`); REMOVE the
compile-time `DISP_ROW0` param, ADD `input [FB_ADDR_W-1:0] disp_row0` → `wolf_video.sv:67`;
`vblank_irq` straight out of `wolf_video.sv:81`; timing `H_ACT=400,H_FP=48,H_SYNC=58,H_BP=0,
V_ACT=254,V_FP=18,V_SYNC=17,V_BP=0` (`wolf_video.sv:49-56`); `yunit_scanline` verbatim, `scan_addr`
stays `[17:0]` for first flash (widen 18→19 only at the DDR3 swap).

### FILE 2 — `rtl/wolf/wolf_top.sv`  ← clone `rtl/yunit/yunit_top.sv` (SIMPLER than donor)
CLONE-VERBATIM (silicon-critical, do NOT redesign): `cpu_ce` /4 block (`:151-153`), `core_rst_sys`
2-FF sync (`:158-159`), `tms34010_core .clk(clk).ce_cpu(cpu_ce).rst(core_rst_sys)` (`:169-174`),
`yunit_mem_cdc` both sides on `clk` gated `cpu_ce` (`:180-186`), IOL download FIFO on `sdram_por`
(`:275-308`), SDRAM arb/adapter/`sdram_stock` on `sdram_por` (`:334/:398/:405`), boot-instrument
taps (`:455-502`).
KEY SIMPLIFICATION: `wolf_memsys` already instantiates `vram_sdram_top` inside `wolf_mem`
(`wolf_mem.sv:735`, `SD_AW=25`, `VRAM_BASE=0`) and surfaces `vsd_*` + `scan_*`
(`wolf_memsys.sv:148-154`) — `wolf_top` just routes `vsd_*` into the arb VRAM channel + `scan_*` to
`wolf_video_top`; NO separate VRAM backend.
ADAPT: instance `wolf_memsys` (gates `YM_EXT_RD`/`USE_SDRAM_VRAM`/`USE_HW_RAM`);
`wolf_palram #(.AW(15))` raddr = `pal_raddr` direct (no `{1'b0,..}` pad); tie `disp_row0=19'd0`;
tie off the net-new memsys ports `yunit` lacks (snd/pic/watchdog); DELETE `williams_cvsd_board` +
audio mix (`yunit_top.sv:413-453`), `audio_l/r=0`; `unp_done=1` (gfx deferred). (gfx arb widening
+ `gfxbank` DEFERRED with gfx.)

### FILE 3 — `Arcade-UMK3.sv`  ← clone the FIXED STV `Arcade-SmashTV.sv` (NOT the UMK3-tree copy)
CLONE-VERBATIM: PLL (`clk_sys/clk_sdram` 96 MHz + `locked`); `SDRAM_CLK=clk_sdram` forward (the
phase-shifted-to-pin scheme, NOT DDIO-on-`clk_sys` — that WAS the STV black screen);
`DDRAM_CLK=clk_sys`; `hps_io` w/ `ioctl_wait` backpressure; `sdram_por` = 2-FF `~locked` (P0022);
`arcade_video` + `DIAG_BOOT` overlay mux.
ADAPT: `CONF_STR` A.UMK3 + minimal inputs (DIP defaults + coin/start); `arcade_video WIDTH=400`;
ROM demux = prog ROM only (`u54` even / `u63` odd, `word=(u63<<8)|u54`, `0x80000` words,
`ROM_PROG_OFF=0`, reset vec `rom[0x7FFFE/F]`); `CORE_TOP=wolf_top`; `AUDIO_L/R=0`.

## Silicon fixes (bake in day one — clone verbatim)
- **P0019** (kills the black-screen CDC class): `cpu_ce=(ce_div==2'd0)` /4 @clk; `tms34010_core` on
  `clk`+`cpu_ce`; `yunit_mem_cdc` both sides on `clk` gated `cpu_ce`; `core_rst_sys` 2-FF synced.
  **SDC (NET-NEW): port `rtl/sdram.sdc`'s 4:1 CPU multicycle + SDRAM read-window, else P0019 is
  DEFEATED on silicon.**
- **P0022** (ROM-zero root cause): `sdram_por` = 2-FF-sync of `~locked`, distinct from `reset`, LOW
  during any post-lock `ioctl_download`. Drives ONLY the capture chain (IOL FIFO, arb, adapter,
  `sdram_stock`, `dl_seen`). CPU/video/`wolf_memsys` stay on `core_rst`. `dl_rst_during`
  reset-independent latch. Sim can't test this → the overlay audit IS the test.
- **DIAG overlay** (`+define DIAG_BOOT`, low-bandwidth so the crawl doesn't cripple it): status bar
  GREEN=running/RED=derailed; toggle-liveness lanes (`cpu_req/mem_ack/int1/vblank_irq/cpu_ce`);
  4 hex rows (row1=reset-vec = first ack'd read [nonzero = ROM landed + CPU reads it], row2=derail
  PC, row3=accepted-vs-dropped IOL counts + `dl_rst_during` [P0022 proof], row4=live PC). Clone
  `rtl/diag/smashtv_diag2_overlay.sv` → wolf + the `wolf_top` dbg_* taps from `yunit_top.sv:455-502`.

## Gates (do not reorder)
1. **Boot smoke stays 8000/8000** (continuous, by construction): `run_questa_wolf_boot.sh` compiles
   only `wolf_pkg/mem/dma/pic/memsys/tb` — NEVER the new files. Enforce by NOT adding them to that
   TB's SRC list.
2. **Scanout-seam integration TB (iverilog, BEFORE Quartus — PRIMARY RISK R1):** `wolf_video`'s
   free-running per-pixel `vram_raddr/vram_rdata` is STUBBED in every boot TB → UNTESTED. TB:
   preload a known VRAM pattern → scanout reads it back through `yunit_scanline` + the scan channel
   → assert the pixel stream matches the pattern at the right (x,y). Mutation: break the scan
   wiring → TB must FAIL. STV-proven wiring but never exercised on wolf.
3. **`wolf_top` end-to-end TB:** `$readmemh` prog ROM preload, boot to the io-poll through the real
   top (palette write-tap + scan path) — confirms the port wiring didn't break the proven boot.
4. **Quartus/timing:** `sv2v -DSYNTHESIS` (`build_sv2v.sh` + `SV2V_EXTRA`) + `build_hw.sh`; close
   timing at 96 MHz with the ported SDC (esp. the P0019 4:1 multicycle + SDRAM read-window).
5. **Cab diag flash:** confirm in order — (a) `cpu_ce` lane toggles = P0019 alive; (b) accepted IOL
   count > 0 / `dl_rst_during` recovered = P0022 capture landed; (c) reset-vec hex row = UMK3 reset
   vec (not 0) = ROM reaching CPU; (d) live-PC advancing in ROM + status GREEN = CPU executing.

## Build sequence
1. `wolf_video_top.sv` + the seam TB (Gate 2) — smallest, de-risks the one untested seam FIRST.
2. `wolf_top.sv` + end-to-end TB (Gate 3).
3. `Arcade-UMK3.sv` + minimal input map + prog-ROM demux.
4. UMK3 MRA (prog ROM only).
5. SDC port + Quartus/timing (Gate 4).
6. DIAG flash + cab-measure (Gate 5).
Keep boot smoke 8000/8000 green at every step (Gate 1).

## Deferred (attach after the first flash validates plumbing)
GFX (→ DDR3 Partition C), DDR3 VRAM (`DDR3-VRAM-PORT-PLAN.md`), DCS audio (F19 done in sim),
DPYSTRT double-buffer tap, full MK 6-button inputs, MRA gfx/DCS regions, hiscore/pause.
