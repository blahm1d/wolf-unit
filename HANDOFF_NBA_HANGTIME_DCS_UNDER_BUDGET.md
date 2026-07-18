# NBA Hangtime / Wolf Unit DCS Handoff

## Current State

The authoritative integrated UMK3 candidate is now `Q256_SCANFIX`. It combines the proven DCS reset/streaming path, the 256-entry block-RAM component queue, demand-first graphics reads, cabinet-visible queue telemetry, and the four-region posted-write scanout guard described below.

- `D:\deck\fpga\umk3\_codex_sprite_diag\releases\Arcade-UMK3_Q256_SCANFIX.rbf`
- `D:\deck\fpga\umk3\_codex_sprite_diag\releases\Arcade-UMK3_Q256_SCANFIX.mra`
- RBF SHA256: `338F6AB725720F1FC7FB7BE1CE9179A4DBDE8F153C8165B26B958CDA1FC8296E`
- MRA SHA256: `09CD517FE4A6A7D0A80B7FE69A699CCFDC9E13724B8D9C6724F82A88FB933EA5`

Quartus fitter, all-corner TimeQuest, and assembler completed with zero errors on 2026-07-18. Placement seed 4 passed the deliberate guard with worst-case setup slack `+0.345 ns`, hold slack `+0.115 ns`, recovery slack `+4.379 ns`, removal slack `+0.410 ns`, and minimum-pulse-width slack `+1.122 ns`. The fit uses 29,919/41,910 ALMs (71%), 27,954 registers, 3,153,521/5,662,720 memory bits (56%), 411/553 RAM blocks (74%), and 49/112 DSP blocks (44%). The compiled netlist retains `wolf_dcs_board`, `wolf_dcs_ddr_top`, `PCM_STREAM=1`, HQ2x, normal DDR graphics, and normal DDR VRAM. Assembly was run only after the competing Quartus process exited; the post-assembly input manifest passed and the raw/release RBFs are byte-identical.

The parent DCS build was confirmed on MiSTer hardware on 2026-07-17: the normal game produces audible music and effects without scratchiness. The current source corrects the earlier low/slow cadence: `clk_sys=80 MHz`, `DCS_CORE_HZ=32 MHz`, and `DAC_DIV=2560`, producing exactly 31.25 kHz. This exact `Q256_SCANFIX` RBF still needs its cabinet test.

Do not describe `Q256_SCANFIX` as a proven visual fix before that test. The preceding Q256 queue build was visually indistinguishable on the cabinet and the long-standing bio, idle, animated-background, and parallax holes remained. The physical disk LED means queue high-water reached 128; the user LED remaining lit after ROM download is a sticky true-overflow indicator.

Historical cabinet result from the 09:15 Q256 RBF: Jade's bio rendered completely on the first attract cycle, while later randomized attract runs again showed missing components. Kitana could also be incomplete when selected first. This proves the complete image is renderable from the current ROM/path but does not establish a deterministic Jade/montage sequence. It argues against a static bad ROM label, permanently wrong rotation/alpha rule, or an absolute inability to draw that component.

## NBA Hangtime Isolated Q256 Build

An NBA Hangtime hardware image has now been built from a byte-matched snapshot
of this authoritative Q256 source. Its Quartus project is isolated under
`nbahangt_build/project`, including separate `build_syn`, `db`,
`incremental_db`, and `output_files/nbahangt` trees. It does not touch UMK3's
reserved `output_files/q256` database.

The exact map defines are:

```text
NBA_HANGTIME=1
USE_DDR3_GFX=1
USE_DDR3_VRAM=1
```

The map report proves the normal sprite queue is a 256 x 187-bit M10K RAM.
Seed 4 completed fit, all-corner TimeQuest, and assembly with zero errors:

- Map estimate: `29,798` ALMs
- Fitted logic: `29,744 / 41,910` ALMs (`71%`)
- Fitted headroom: `12,166` ALMs
- Registers: `27,967`
- Block memory: `3,153,521 / 5,662,720` bits (`56%`)
- RAM blocks: `411 / 553` (`74%`)
- DSP blocks: `49 / 112` (`44%`)
- Worst all-corner setup slack: `+0.527 ns`
- Worst all-corner hold slack: `+0.055 ns`

Accepted pair:

- `D:\deck\fpga\umk3\_codex_sprite_diag\releases\Arcade-NBAHangtime.rbf`
  - SHA256: `1F558591EA3F83E984F1A9EED746F49B95FD0BF77B98B350F936E9F40AE9D504`
- `D:\deck\fpga\umk3\_codex_sprite_diag\releases\Arcade-NBAHangtime.mra`
  - SHA256: `85E447EC986F49DB10E138A8844A01C2ACAFD7D9BD1CF76EF91279AB2740CC18`

This is a real fitted, timing-clean, assembled RBF, but it is not yet cabinet
proof of Hangtime gameplay/audio. The local Hangtime graphics and DCS files
used for program-only MAME work are zero-filled placeholders and fail the
published checksums. The MRA therefore requires a valid user-supplied
`nbahangt.zip`; no ROM data is included.

## Known Good Video Baseline

The most stable pre-DCS video baseline remains:

- `D:\deck\fpga\umk3\_codex_sprite_diag\releases\Arcade-UMK3_ordered_fifo96.rbf`
- SHA256: `53B7FB9DC298F99D5BB792F77D197D02B604374B8B11618B8627D5A361A5333D`

It was not fully sprite-good: the known missing components remained. `SPRITE_Q256` is the combined continuation of that video stack and the validated DCS integration; do not restart from older CE proof artifacts.

## Sprite DMA Queue Evidence And Q256 March

The real-ROM attract trace exposed two deterministic command-loss bugs in `rtl/wolf/wolf_dma.sv`. They were real bugs, but cabinet testing showed they were not sufficient to explain every persistent missing component:

1. The original normal queue had depth 96 but 7-bit pointers. Binary increment let the pointers enter invalid slots 96 through 127. Pointer wrap is now explicit; Q256 wraps from 255 to 0.
2. A GO written while the DMA FSM was in `S_DONE`, with framebuffer writes still draining, could be neither started nor queued. Every GO accepted in `S_DONE` is now snapshotted into the queue, and the FSM remains there until the old writes retire.

Independent review then found two completion hazards, also fixed:

- Internal queue handoffs no longer clear CPU-visible `COMMAND[15]`, lower busy, or raise the final IRQ. Those events happen only after the final queued image drains.
- STOP in `S_DONE` freezes the queue. A paused engine can no longer pop and discard queued images, and a resume GO does not enqueue itself.

The command formerly lost in the captured attract sequence was ordinal 180 (zero-based setup 179): command `E092`, skip-compressed and X-flipped, size 40x147, source `0x07561E44`, palette `0x2626`, and 3,728 framebuffer writes over x=39..76/y=272..418. It is a mirrored/left-side component in the same visual class as the cabinet failures, but restoring it alone did not clear the cabinet defects.

The next audit found that a full queue still discarded a GO silently and that 128 entries left only nine slots in the harsh latency replay. Q256 therefore uses a 256-entry synchronous M10K queue with sticky overflow and high-water telemetry. Quartus proves the inferred memory is 256 x 187 bits (`NUMWORDS_A/B=256`, `RAM_BLOCK_TYPE=M10K`). A 280-command regression reaches pointer 255, wraps, and reproduces every setup with zero mismatch.

`rtl/sdram/wolf_gfx_ddr_top.sv` is also demand-first now. A fresh sprite/CPU graphics miss blocks or aborts speculative prefetch, and a matching prefetch return can directly satisfy the waiting source demand. This removes one avoidable full DDR transaction from compressed-sprite source gaps.

The production-shaped replay uses the nested VRAM/GFX/DCS arbitration and remains exact at four times measured DCS traffic: 198 triggers, 198 setups, 150,546 framebuffer writes, hash `0bc2983e86e3a0ea`, queue high-water 125/256, overflow 0, and 11,206 physical-frame cycles of margin. This proves containment and ordering under the modeled load; the cabinet remains the final visual proof.

## DCS Integration Files

The UMK3 DCS integration added these main pieces:

- `rtl/wolf/wolf_dcs_board.sv`
- `rtl/sdram/wolf_dcs_ddr_top.sv`
- `rtl/dcs/adsp2105.sv`
- `rtl/dcs/dcs_mem.sv`
- `sim/tb_wolf_dcs_board.sv`

Top-level wiring:

- `Arcade-SmashTV.sv` routes a separate DCS ROM download stream using ROM index `2`.
- `wolf_top.sv` instantiates:
  - `wolf_dcs_board`
  - `wolf_dcs_ddr_top`
  - DDR3 arbitration for DCS sample fetch
- `audio_l` and `audio_r` are driven from DCS output.
- `quartus/build_sv2v.sh` includes the DCS RTL in the sv2v conversion.
- `rtl/sdram.sdc` includes DCS clock-enable multicycle timing constraints.
- `releases/Arcade-UMK3_SPRITE_Q256.mra` carries the DCS ROM region.

## Memory Placement

DCS sample ROM data lives in DDR3. It does not need to consume internal FPGA logic.

DCS program/data memories inside the ADSP model are inferred as internal block RAM:

- `pm_rtl_0`
- `pm2_rtl_0`
- `dm_rtl_0`
- `dcs_mem:u_mem|pf_data_rtl_0`
- `dcs_mem:u_mem|pf_tag_rtl_0`
- `pcm_fifo_rtl_0`

The ADSP execution core itself cannot "live in SDRAM"; it is logic: decoder, ALU, MAC, shifter, control, stacks, and bus interface. The optimization path is to reduce or serialize that logic, not move it to memory.

## Area Strategy That Got It Under Budget

The first DCS build with normal video was too large:

- Full normal DCS: about `46,009 / 41,910` ALMs, around `110%`.
- With MiSTer-side feature cuts and ALM packing: about `44,782 / 41,910` ALMs, around `107%`.
- With DCS ADSP cleanup and video effect removal: about `44,631` mapped ALMs, still too high.

The decisive area win was not DCS itself. It was fixing a video buffer inference problem:

- `rtl/yunit/yunit_scanline.sv` previously used two separate 512-entry line buffers in a shape Quartus kept in registers/logic.
- Those were replaced with one banked M10K-shaped line buffer:
  - `logic [15:0] lb [0:1023]`
  - `(* ramstyle = "no_rw_check, M10K" *)`
  - read address formed as `{sel_now, req_col}`
  - write address formed as `{tgt_sel, li}`

This moved scanline storage out of general logic into block RAM. The exact map estimate dropped to:

- `Estimate of Logic utilization (ALMs needed): 35,096`
- `Combinational ALUT usage for logic: 47,866`
- `Dedicated logic registers: 41,743`
- `Total block memory bits: 2,971,725`
- Budget: `41,910` ALMs
- Headroom at map stage: about `6,814` ALMs, roughly `16%`

The final successful seed-4 fitter result for `SPRITE_Q256` is:

- `Fitter Status: Successful - Sat Jul 18 09:39:28 2026`
- `Logic utilization (in ALMs): 30,560 / 41,910 (73%)`
- `Total registers: 28,147`
- `Total block memory bits: 3,153,521 / 5,662,720 (56%)`
- `Total RAM blocks: 411 / 553 (74%)`
- `Total DSP Blocks: 49 / 112 (44%)`
- `Total PLLs: 3 / 6 (50%)`
- ALM headroom: `11,350` (about `27%` of the device)
- Worst all-corner setup slack: `+0.244 ns`
- Worst all-corner hold slack: `+0.080 ns`

That is the key lesson for Hangtime: look for video/frame/scanline FIFOs or buffers that synthesize as logic arrays instead of block RAM before making the DCS core stranger.

## DCS Core, Streaming, And Reset Fix

The current `SPRITE_Q256` deliberately uses the validated `adsp2105.sv` execution path. Do not port failed historical shifter or stack-packing experiments as though they were part of the audible build.

The actual audio defect fixed in this build was at the board boundary:

- The PCM FIFO could drain a burst while pulsing the DAC sample-enable only once at the end.
- `wolf_dcs_board` now uses `PCM_STREAM=1`, which emits one DAC enable per PCM sample.
- The real-ROM streaming test observed 494 changing PCM samples, with the first 493 matching the DCSExplorer WAV reference.
- The board is parameterized for the fitted 80 MHz system clock, a 32 MHz DCS execution cadence, and exact 31.25 kHz DAC output (`DAC_DIV=2560`).

Keep DCS sample ROM in DDR3 and retain the priority order already wired in `wolf_top.sv`: video VRAM/graphics traffic has priority over DCS fetch traffic. DCS uses spare DDR bandwidth; it must not reorder or preempt video source reads.

The final normal-game audio defect was not DCS execution or sample bandwidth. It was a reset-polarity mismatch at the Wolf I/O boundary:

- MAME `midwunit_state::io_w` passes `~D[4]` to `m_dcs->reset_w()`.
- The DCS device's `reset_w(0)` halts the ADSP and `reset_w(1)` releases it.
- `wolf_mem` exposes an active-HIGH `snd_reset` line, so the correct RTL is `snd_reset <= D[4]`.
- At power-on `snd_reset` must be `0` (released).
- The captured real sequence at I/O address `0x0187FF90` is `0x0030` (assert DCS reset), then `0x0020` (release DCS reset).

The prior normal integration inverted that relationship: it powered on with DCS held in reset and interpreted those two writes backward. `sim/tb_wolf_dcs_reset_polarity.sv` replays the real sequence and must remain part of any Wolf/DCS port.

## Normal Video Configuration

`SPRITE_Q256` was built with the normal DDR video path enabled:

```text
USE_DDR3_GFX=1
USE_DDR3_VRAM=1
```

The build does not add the older `UMK3_DISABLE_ARCADE_FX` or MiSTer feature-cut macros. HQ2x is present in the mapped netlist. Treat the CE proof-build configuration as historical only.

## Posted-Write Scanout Coherency Fix

The persistent UMK3 holes/smears were not explained by missing DMA commands: the Kitana biography trace reaches all 28 setups and emits all 122,037 expected framebuffer writes with the exact MAME-derived hash. The remaining unverified boundary was the DDR3 scan-row cache.

The HPS DDR bridge accepts a framebuffer write before it lands in DDR. The old cache invalidated a row when the write transaction started, but an immediate cold scan fill could then read and cache the pre-write DDR row after that one invalidation event had passed. Stable scenery hid the stale values; moving fighters and animated/parallax layers exposed them as holes and smears.

`sim/tb_vram_ddr_xdiff.sv` now forces that exact overlap with an 1800-cycle cold-scan posting tail. Before the fix, the blitter/golden value was `0x7E13` while scanout returned the old `0x7200`. The fix in `rtl/sdram/stv_vram_ddr_top.sv`:

- tracks every accepted A/C write with four independent 256-row guards, matching Wolf's full 1024-row, 19-bit VRAM contract;
- derives the touched regions from the address and burst count actually latched into the DDR agent, reloading both endpoints when a burst crosses a region boundary;
- delays only a scan-row fill for its exact 256-row region, so continuous writes to the hidden page or upper VRAM workspace cannot starve the visible page;
- holds all four guards armed if core reset leaves the persistent DDR agent draining an orphaned transaction;
- uses a 2047-clock scan-only posting window while leaving the blitter's existing 255-clock A/C forwarding/range guard unchanged;
- invalidates/refills the row normally after the posting window closes.

The 2047-clock value is about 25.6 microseconds at the 80 MHz core clock. It exceeds the existing approximately 16-microsecond page-publication settle while remaining below one hardware scanline. It is a conservative hardware hypothesis, not an Avalon write-response proof, so cabinet validation remains mandatory.

`sim/run_ddr3.sh` now proves partial-C writes, A-side CPU writes, C bursts, all three 256-row boundaries, sustained cross-region traffic, and reset before bridge acceptance. Boundary tests retain an 1800-cycle posted tail and scan the first beat in the second region; omitting the endpoint guard therefore returns an actual stale pixel on rows 256, 512, or 768. The reset test holds bridge acceptance off for 2500 cycles and then applies the 1800-cycle posted tail; removing the orphan-agent hold likewise returns an actual stale pixel rather than merely exposing an internal counter mismatch. Its mutations require all of these failures to return for the intended reason:

- removing the scan interlock returns stale `0x7200` pixels;
- replacing independent guards with a global guard starves visible scanout;
- recording only the first page of a boundary burst leaves the second page unguarded;
- removing the reset-orphan hold lets the guard decay while the persistent agent is still busy.

Do not remove these gates when porting the Wolf Unit VRAM path to Hangtime.

Additional sprite-forensic facts worth preserving:

- UMK3's attract-mode biography choice is randomized. Jade happened to render completely when selected first on one cabinet run, but first-position Kitana remained incomplete; do not encode a deterministic montage-to-Jade premise into tests.
- Kitana's portrait is six distinct compressed blits with different source ranges, dimensions, placements, and bit depths. They may be pipelined as an ordered batch, but cannot be replaced by one literal blit without changing game-specific semantics.
- A MAME capture from boot through the Kitana bio recorded 192,928 GO writes. Double-zero DMA kills occurred only during startup (frames 0, 3, and 171), not near the biography, which demotes a scene-transition kill/purge as the primary explanation for this case.
- `sim/capture_umk3_bio_transition_timed.lua` records every COMMAND write, including zero, plus every 18-register GO snapshot and frame timestamp. Keep zero writes in future captures; older peak-frame tooling discarded them.

## Validation Already Run

The following targeted checks passed after the area changes:

- DCS smoke test:
  - `sim/tb_wolf_dcs_board.sv`
  - expected `$readmemh pm.hex` warnings are normal in that smoke context
- PIC validation:
  - `sim/run_wolf_pic.sh`
- Video DDR/page-flip/release gate checks:
  - page-256 scanout seam
  - blit guard
  - flip guard
  - TMS DPYADR load
  - scanout phase lock
  - full DDR page-flip chain
  - mutation checks
- Focused sprite DMA matrix:
  - 163/163 cases pass
  - `clip_left_wrap_skip_visible`
  - `clip_left_wrap_xflip_visible`
  - `clip_top_wrap_skipscale_visible`
  - `two_blits_persist`
- Queue wrap, S_DONE, STOP, and completion regression:
  - `sim/run_wolf_dma_normal_queue_wrap.sh`
  - 280 commands issued, 280 setup images, zero mismatches
  - Q256 read/write pointers reach 255 and wrap correctly
  - `sim/run_wolf_dma_queue_overflow.sh` proves high-water/overflow are sticky and resettable
  - held-drain and exact-ready-edge GO events execute once
  - STOP freezes queued work; resume preserves CPU-visible DGO semantics
- Demand-first graphics arbitration:
  - `sim/run_wolf_gfx_demand_first.sh`
  - a fresh graphics demand preempts speculative prefetch
- DGO regressions:
  - `sim/run_wolf_dma_dgo_queued_restart.sh`
  - `sim/run_wolf_dma_dgo_semantics.sh`
  - normal tests and all mutation kills pass
- Timed command-ledger regression:
  - `sim/run_wolf_dma_select_timed_ledger.sh`
  - 50 requested, 50 triggered, 50 setups, zero mismatch
- DCS streaming oracle:
  - real-ROM PCM stream produces 494 changing samples
  - first 493 samples match the DCSExplorer WAV reference
- DCS reset-polarity regression:
  - `sim/tb_wolf_dcs_reset_polarity.sv`
  - power-on state is released, then captured `0x0030` asserts and `0x0020` releases
- Full-path production-arbiter attract gates:
  - `sim/run_wolf_peak_fight_dcs_contention.sh`
  - MAME attract rank 1: 198 triggers, 198 trigger states, 198 setups
  - 150,546 framebuffer writes; hash `0bc2983e86e3a0ea`
  - 927 DCS reads, about four times the measured real-ROM DCS miss rate
  - maximum normal-queue occupancy 119 of 256; sticky overflow remains 0
  - zero setup mismatches and zero DDR protocol errors
  - real graphics DDR, framebuffer DDR, scanout, and nested DCS arbitration active
  - render leaves 39,754 cycles of physical-frame margin under the 4x DCS load
  - the setup count is exact, so missing or extra command launches fail the test
- Kitana biography replay:
  - MAME biography rank 4: 28 blits and 122,037 framebuffer writes
  - exact final hash `d6dd9e257ca4d44b`
  - render completes in 520,828 clocks with 941,512 clocks of physical-frame margin
- VRAM/video regressions:
  - `sim/run_wolf_vram_aba_partial.sh`
  - `sim/run_wolf_video_ddr_pageflip.sh`
  - `sim/run_ddr3.sh`, including the posted-write/cold-scan overlap and its mutation kill
  - `sim/run_wolf_video_matrix.sh`: 51/51 cases pass
  - normal tests and page-flip/raster/DPYADR/blit-barrier mutation kills pass

## Build And Timing Sweep For UMK3 Q256 Scan-Fix RBF

Use Git Bash with Quartus and sv2v in PATH:

```bash
export PATH="/usr/bin:/bin:/c/intelFPGA_lite/17.0/quartus/bin64:/c/tools/sv2v/sv2v-Windows:$PATH"
cd /d/deck/fpga/umk3/_codex_sprite_diag
QOUT=output_files/q256_scanfix \
  bash quartus/build_hw.sh USE_DDR3_GFX=1,USE_DDR3_VRAM=1 Arcade-UMK3_Q256_SCANFIX
```

After map, the accepted physical build was selected with:

```bash
OUTNAME=Arcade-UMK3_Q256_SCANFIX QOUT=output_files/q256_scanfix \
TARGET_SETUP=0.20 TARGET_HOLD=0.00 \
SEEDS=4 FIT_PARALLEL=4 bash quartus/seed_sweep.sh
```

The sweep reuses the mapped database, runs fit and all-corner STA, rejects candidates below the timing guard, and assembles only an accepted seed. The first all-CPU fit exhausted host memory at 9.5 GB. `FIT_PARALLEL=4` changes only Quartus host concurrency. For this candidate, seed 4 fit and passed every timing corner; assembly was held after the sweep detected raw QSF line-ending churn in its input hash. The QSF was verified semantically unchanged and the hashing flow now normalizes CRLF. After the competing Quartus fit exited, the input manifest was recaptured for the final non-netlist release-gate/test changes, checked before and after assembly, and the already-fitted database assembled with zero errors and zero warnings.

The final 2026-07-18 flow emits this matched pair:

- `releases/Arcade-UMK3_Q256_SCANFIX.rbf`
- `releases/Arcade-UMK3_Q256_SCANFIX.mra`

The matching MRA has:

```xml
<rbf>Arcade-UMK3_Q256_SCANFIX</rbf>
```

Keep the RBF and MRA as the `Q256_SCANFIX` pair during hardware validation; do not pair this MRA with an older queue, CE, STREAMFIX, RESETFIX, or historical `SPRITE_Q256` RBF.

## How To Apply This To NBA Hangtime

Start from the working Wolf Unit video/CPU stack, then port the DCS board integration in this order:

1. Bring over the current `rtl/dcs/*` and `rtl/wolf/wolf_dcs_board.sv`; use the restored bit-exact ADSP core, not a historical area-experiment copy.
2. Bring over the DCS DDR fetch wrapper if Hangtime stores samples in DDR3:
   - `rtl/sdram/wolf_dcs_ddr_top.sv`
3. Wire the sound command/status interface from the Wolf Unit CPU side to `wolf_dcs_board`, retaining `PCM_STREAM=1` so the DAC advances once per PCM sample. Match the reset polarity above: an active-HIGH held-reset signal must follow control bit `D[4]`, and power-on must release the board.
4. Add a DCS ROM download region in the MRA and top-level download demux.
5. Keep DCS sample ROM in DDR3.
6. Keep ADSP PM/DM in inferred block RAM.
7. Run the DCS smoke test and the real-ROM PCM/DCSExplorer oracle before full game integration.
8. Run exact Quartus map before fitter; do not spend hours fitting a design that maps over budget.
9. Search map reports for uninferred RAM warnings. Fix these before touching the ADSP core again.
10. Use NBA Hangtime assembly and MAME debugger traces to confirm sound command writes, IRQ/ack behavior, DCS reset timing, and per-sample output cadence.
11. Port the Q256 M10K queue, explicit pointer wrap, `S_DONE` enqueue behavior, STOP freeze, final-only DGO/IRQ semantics, and overflow/high-water telemetry. Replay a Hangtime MAME command ledger rather than assuming UMK3 traffic is the worst case.

## Hangtime-Specific Debug Loop

For Hangtime, use the historical assembly source as the oracle for command and interrupt behavior:

- Repository: `https://github.com/historicalsource/nba-hangtime`
- MAME debugger should be used to trace:
  - sound command writes from main CPU
  - DCS reset line changes
  - sound status reads
  - IRQ/FIRQ/ack timing
  - any watchdog loop or boot wait loop that blocks gameplay

Recommended method:

1. Identify the exact main-CPU loop that hangs or misbehaves.
2. Use the assembly source to label what condition it is waiting for.
3. In MAME, trace the same register or memory-mapped IO reads/writes.
4. In RTL sim, add a tiny focused test or trace for only that bus transaction.
5. Fix the handshake or timing.
6. Only then run a hardware build.

## Things Not To Do

- Do not port from an older UMK3 RBF that predates the sprite/video fixes.
- Do not move the ADSP execution core to SDRAM; only memories and sample ROM belong there.
- Do not run long full-ROM visual marches until targeted map/sim evidence supports the change.
- Do not accept a build that saves area by disabling usable video; the current path keeps normal direct/gamma video.
- Do not inherit the old CE proof build's feature cuts. Q256 fits the normal active video/scaler configuration with DCS and the queue/prefetch repairs.
- Do not ignore uninferred RAM warnings. One small 2-entry tag warning is harmless, but large buffer warnings are usually the fastest path to a real area win.

## Current Best Explanation Of The Breakthrough

DCS initially looked impossible because the combined design was over budget. The ADSP cleanup helped, but the big missing piece was that video storage was wasting logic. Once the scanline buffers were reshaped into true M10K RAM, the whole DCS-plus-video design fit with normal video enabled. Q256 then showed that a much deeper command queue could also live in M10K with negligible logic cost.

For Hangtime, preserve the working Wolf Unit behavior, integrate DCS as a board-level module, keep big storage in DDR3/block RAM, and use map reports to hunt anything Quartus accidentally expands into general logic. For UMK3 sprites, command loss and prefetch priority are instrumented and contained, and the remaining motion-dependent holes now have a reproduced scan-cache coherency failure plus a mutation-proven RTL fix. Cabinet validation of the fitted `Q256_SCANFIX` build is still required.
