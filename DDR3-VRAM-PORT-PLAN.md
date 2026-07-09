# UMK3 VRAM→DDR3 port plan (BANKED, ready to drop in) — 2026-07-08

**Status: SCOPED + verified, DEFERRED to post-first-flash.** The DDR3 backend swap is a
cheap, localized, boot-smoke-invisible change. It is NOT a prerequisite for the first flash.
Resequenced behind emu-top realization + a diag flash (see STATUS.md "flash-first"). Drop this
in when the cab shows the predicted VRAM-scanout **CPU crawl** (the STV symptom UMK3 will
inherit — measured peak demand 179 MB/s > single-SDRAM ceiling).

Source of truth: scope workflow `wf_72d531a0-f13` (2026-07-08), digesting the proven STV impl.

## Why this is cheap + safe (the two findings that resequenced it)
1. **The DDR3 top is a drop-in for `vram_sdram_top`.** STV's `stv_vram_ddr_top.sv` wraps the
   *exact* `vram_sdram_top` accessor (same `req/we/widx/boff/sz/wd/rdata/done` + `fb_*` +
   `erase_*` + `scan_*` ports) and exposes an identical interface — so swapping the backend is a
   one-line module change at `wolf_top`, not a `wolf_mem` rewrite. STV proved the drop-in.
2. **Boot smoke is regression-safe by construction.** `run_questa_wolf_boot.sh` compiles ONLY
   `wolf_pkg/wolf_mem/wolf_dma/wolf_pic/wolf_memsys/tb` — never `vram_sdram`, `wolf_video`, or the
   DDR path. `USE_SDRAM_VRAM`/`USE_DDR3_VRAM` is defined only under `` `ifdef SYNTHESIS ``
   (`wolf_mem.sv:40-42`), so the boot TB uses `wolf_mem`'s internal BRAM `vram[]`. The DDR3 swap
   is invisible to 8000/8000 — **enforce by NOT adding any DDR file to the boot TB SRC list.**

## Reuse VERBATIM (copy from STV tree, zero logic change)
- `rtl/sdram/stv_vram_ddr_agent.sv` → `rtl/sdram/wolf_vram_ddr_agent.sv` (rename module only).
  DDR3 Avalon master, folds NS `objld` single-beat-write-hold + `objddr` burst-read. 29-bit
  `DDRAM_ADDR` + 8-bit burstcnt already cover UMK3; `burstcnt=0→1` guard intact. **Reset =
  `sdram_por` (agent:31,62), NOT core rst** — preserve (P0022 class; survives `ioctl_download`).
- `sim/ddr3_avalon_model.sv` → UMK3 `sim/`. FAITHFUL f2sdram oracle (real `waitrequest`
  backpressure + `region_check` base-0/out-of-window traps). **NOT** `jtframe_ddr_model.v`
  (busy=0). Only BASE/window params change.
- UMK3-side, keep AS-IS (the gospel field math — DO NOT TOUCH): `rtl/yunit/vram_sdram.sv`
  (byte-lane RMW engine, "copied verbatim from yunit_mem") + `rtl/yunit/vram_sdram_top.sv`
  (CPU-field + fb + autoerase + arbiter accessor). Just bump `VRAMW` param + `SD_AW`.
- `rtl/wolf/wolf_palram.sv` (32768-deep palette mirror, AW=15) — scanout-side, ORTHOGONAL.
- `rtl/yunit/yunit_scanline.sv` (proven W3 double-buffer) — reuse; only widen `scan_addr` 18→19.
- The A-side single-beat translator (`ats`), B-side row-burst cache (`bts`), and L2 grant-held
  arbiter (`ls`) FSMs copy as a UNIT inside `wolf_vram_ddr_top` — handshake/grant/bubble logic
  (`L_ACCEPT` waits `tst_busy`, `L_RUN` waits `!tst_busy`, `L_DONE` bubble) VERBATIM; only the
  address-width constants inside change.

## ADAPT — the ONLY arithmetic delta: VRAM 0x80000 entries (19-bit) vs STV 0x40000 (18-bit)
Sizes (confirmed): `wolf_pkg.sv:78` `FB_WORDS=0x80000`, `:79` `FB_ADDR_W=19`, `:80`
`FB_ROWSHIFT=9` (row still 512 entries → 128 beats/row → **burst < 255 UNCHANGED**).
`wolf_mem.sv:86` `VRAM_WORDS=0x80000`.

**FILE 1** — `stv_vram_ddr_top.sv` → `rtl/sdram/wolf_vram_ddr_top.sv`:
- (a) param `VRAMW` default `0x40000` → `0x80000` (:23).
- (b) A-side beat index widen at BOTH A_IDLE branches (:103, :106):
  `a_addr <= {10'd0, sd_addr[17:2]}` → `{9'd0, sd_addr[18:2]}`.
  **THE FORK-SIZE TRAP (FH HALFOFF lesson):** without this the 19th entry bit is masked, rows
  ≥256 alias, and a small-VRAM test stays GREEN.
- (c) B-side row split widen (:125): `req_row = scan_addr[17:9]` → `scan_addr[18:9]`;
  `rc_row`/`rc_valid` compare widen 9→10 bits (:122,138); `b_addr` beat_base (:147)
  `{10'd0, req_row, 7'd0}` → `{9'd0, req_row, 7'd0}`.
- (d) `scan_addr` port on `wolf_vram_ddr_top` widen `[17:0]` → `[18:0]`.
- (e) inner `vram_sdram_top` instance (:73): `SD_AW` 21→25 (match `wolf_mem.sv:735`
  `.SD_AW(25)`) + `VRAMW` 0x80000; scanout still tied off.
- Packing `entry>>2=beat / entry[1:0]=lane / lane_be 03/0C/30/C0` UNCHANGED
  (`0x80000>>2 = 0x20000` beats = 17-bit, fits `tst_addr[25:0]` + 29-bit `ddram_addr` trivially).

**FILE 2** — `ddr3_avalon_model.sv`: `BASE = VRAM_DDR_BASE` (keep STV's `29'h6400000` = byte
`0x32000000`, region `{4'd3}`), widen window to 0x20000 beats (1 MB). **Confirm no alias with
UMK3 gfx/DCS DDR3 tenants** (Partition C puts gfx+DCS in DDR3 too — check
`ARCHITECTURE-FITMENT.md`; pick a base clear of them or confirm 0x32000000 is the reserved VRAM
slot).

**FILE 3** — `wolf_memsys.sv:143-155`: `scan_addr` port `[17:0]` → `[18:0]`; REMOVE the `vsd_*`
SDRAM channel under the DDR3 build, replace with `ddram_*` passthrough (`ADDR/BURSTCNT/DIN/DOUT/
BE/RD/WE/BUSY/DOUT_READY` + `sdram_por` in).

**FILE 4** — `wolf_mem.sv:734-745`: swap `vram_sdram_top #(.SD_AW(25))` → `wolf_vram_ddr_top`
(identical accessor ports by construction); drop `vsd_*`/`sd_*` wiring, add `ddram_*` +
`sdram_por`. **This is the ONLY `wolf_mem` edit.**

**FILE 5** — copy sim TBs: `tb_vram_ddr_loopback.sv` (retarget BASE/window) +
`tb_vram_ddr_xdiff.sv` (retarget `VRAMW=0x80000`, `SD_AW=25`, `scan_addr` 19-bit).

## NET-NEW (does NOT exist yet — this is the emu-top phase, a prereq for ANY flash)
Independent of DDR3, blocking HW realization:
- `rtl/wolf/wolf_video_top.sv` — wire `wolf_video ↔ scanline ↔ scan channel`
  (clone `yunit_video_top.sv:23-51`).
- `rtl/wolf/wolf_top.sv` — instantiate `wolf_memsys` + `wolf_video_top` + VRAM backend + palram +
  DDRAM port (clone `yunit_top.sv:142-247` scan/vsd wiring).
- `Arcade-UMK3.sv` emu top with the `DDRAM_*` port (clone `Arcade-SmashTV.sv:77-86,128,457-465`).

## Gates (in order; iverilog where possible, no Questa edits)
1. **P0 loopback (iverilog):** `run_ddr3_wolf.sh` → 9 contract assertions + byte-enable +
   2-latency + oracle-mutation coverage. Clone of STV's PASS. No RTL outside `rtl/sdram/` touched.
2. **P1 xdiff (iverilog):** `tb_vram_ddr_xdiff` → `wolf_vram_ddr_top` bit-exact vs the proven
   SDRAM `vram_sdram_top` golden over CPU-RMW/fb/autoerase/scanout at 2 latencies.
   **MUST exercise ≥1 entry ≥ 0x40000 (row ≥256)** or the inherited-18-bit-mask fork bug survives
   green (the FH HALFOFF trap). STV `e692e72/1df860f`-equivalent.
3. **Boot smoke (Questa) stays 8000/8000** — AUTO-SATISFIED (don't add DDR files to boot TB SRC).
4. **No-regress:** `wolf_dma` 160/160 (blitter path untouched), `wolf_video` 51/51 (run AFTER the
   scanout bridge, keep pixel/palette pipeline verbatim), connectivity TB re-run after the swap.

## Top risks (per gate-the-FSM-not-the-output; NS objddr wedged at the seam twice)
- **R1 PRIMARY SEAM:** `wolf_video`'s free-running per-pixel BRAM read (`vram_raddr/vram_rdata`,
  `wolf_video.sv:70-71,137`) does NOT match the row-cache's `scan_req/scan_ack` handshake. In the
  boot TB this port is stubbed → UNTESTED today. **Mitigation:** insert `yunit_scanline` (verbatim,
  `scan_addr` 18→19) between `wolf_video` and the cache so the proven double-buffer owns the
  `scan_req` sequencing; don't trust the seam until a scanout-read integration case (drive a known
  VRAM row via DDR, verify pixels == golden line) is green.
- **R2 FORK-SIZE TRAP:** the 18→19-bit widen (FILE 1 b/c) + GATE 2's ≥0x40000 mandate.
- **R3 L2 ARBITER WEDGE (NS F_RCV class):** copy the `ls` FSM verbatim; GATE 2 at 2 latencies
  guards the `L_DONE` bubble survives the widened 128-beat burst.
- **R4 DDR3 latency vs scanout deadline:** the row-burst cache IS the mitigation (one 128-beat
  burst fills a 512-entry row, then ~2-clk BRAM hits/column). `DDRAM_CLK=clk_sys` → NO CDC, single
  96 MHz domain, deterministic latency.
- **R5 DPYSTRT double-buffer** (base 0/256, 0xFFFC/0xEFFC): upstream of VRAM addressing, no DDR3
  impact — keep `wolf_video` base_row latch verbatim.
- **R6 CPU R_VRAM read path:** CPU reads go through the SAME accessor STV proved drop-in — ensure
  GATE 2 stimulus includes CPU *reads* at high rows.
- **R7 BASE/REGION alias (base-0 class):** `VRAM_DDR_BASE` in `{4'd3}`, clear of gfx/DCS DDR3
  tenants; oracle `region_check` catches it in GATE 1.
- **R8 sdram_por vs core-rst split (P0022):** agent on `sdram_por`, accessor/arbiter on core rst —
  copy STV's split exactly or the capture path freezes.
