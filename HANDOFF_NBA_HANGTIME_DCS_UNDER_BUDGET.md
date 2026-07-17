# NBA Hangtime / Wolf Unit DCS Handoff

## Current State

This UMK3 branch has DCS integrated into the Wolf Unit core and has now produced a successful fitted/assembled Cyclone V RBF while keeping normal video output enabled.

The proof build is:

- `D:\deck\fpga\umk3\_codex_sprite_diag\releases\Arcade-UMK3_DCS_CE_areafit1.rbf`
- `D:\deck\fpga\umk3\_codex_sprite_diag\releases\Arcade-UMK3_DCS_CE_areafit1.mra`
- SHA256: `636B45E2ECC81AE02C05F46DDE01512DD0F4226136E1A35317ED5F0A714495F4`

This is a valid hardware test candidate. TimeQuest completed, but the report still contains a timing critical warning, so keep it classified as a test/proof RBF until it has been tested on MiSTer and any remaining timing issue is understood.

## Known Good Video Baseline

The sprite-good pre-DCS baseline is:

- `D:\deck\fpga\umk3\_codex_sprite_diag\releases\Arcade-UMK3_ordered_fifo96.rbf`
- SHA256: `53B7FB9DC298F99D5BB792F77D197D02B604374B8B11618B8627D5A361A5333D`

That baseline had the most stable video work before DCS was integrated. The DCS work should be merged into that stack, not into an older build that lacks character rendering fixes.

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
- `releases/Arcade-UMK3_DCS_CE.mra` carries the DCS ROM region.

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

The final successful fitter result is:

- `Fitter Status: Successful - Fri Jul 17 16:13:05 2026`
- `Logic utilization (in ALMs): 35,299 / 41,910 (84%)`
- `Total registers: 43,028`
- `Total block memory bits: 2,971,725 / 5,662,720 (52%)`
- `Total DSP Blocks: 43 / 112 (38%)`
- `Total PLLs: 3 / 6 (50%)`

That is the key lesson for Hangtime: look for video/frame/scanline FIFOs or buffers that synthesize as logic arrays instead of block RAM before making the DCS core stranger.

## DCS Core Optimizations Already Applied

The ADSP core was cleaned up to reduce unnecessary register/logic pressure:

- Sequential shifter path added so barrel-shift behavior is no longer purely wide combinational logic.
- Loop stack packed into one array:
  - `loop_stack [0:3]` stores `{end_pc, cond}`
- Status stack packed into one array:
  - `stat_stack [0:15]` stores `{mstat, imask, astat}`
- Stack pointers narrowed:
  - `loop_sp`
  - `pc_sp`
  - `cntr_sp`
  - `stat_sp`
- Scratch registers narrowed where full width was not needed.
- PC/CNTR stacks now use true top-of-stack shift behavior, avoiding dynamic stack-index read muxes.
- DCS internal RAMs now infer `altsyncram`; the earlier DCS RAM unpacking warnings are gone.

DCS hierarchy in the current mapped build:

- `wolf_dcs_board:u_dcs_board`
  - about `11,023` comb ALUTs
  - about `3,646` registers
  - `1,102,848` block memory bits
  - `2` DSP blocks
- `adsp2105:u_adsp`
  - about `10,946` comb ALUTs
  - about `3,538` registers
  - `1,086,464` block memory bits
  - `2` DSP blocks

## Normal Video Configuration Used For The Under-Budget Build

The fitted proof build used normal video output but removed expensive optional video post-processing:

```text
USE_DDR3_GFX=1
USE_DDR3_VRAM=1
MISTER_DISABLE_ALSA=1
MISTER_DISABLE_YC=1
MISTER_DISABLE_ADAPTIVE=1
MISTER_SMALL_VBUF=1
UMK3_DISABLE_ARCADE_FX=1
```

The `UMK3_DISABLE_ARCADE_FX` macro changes:

- `sys/arcade_video.v`
  - forces scanlines/scandoubler/HQ2x style features off
- `sys/video_mixer.sv`
  - removes scandoubler/HQ2x generation path
  - keeps gamma/direct normal video path

The HQ2x/scandoubler source files are still in the Quartus project, but this RBF does not actively use them. The map report shows `scandoubler` and `hq2x` inputs stuck at ground, and the compiled `video_mixer` cost is tiny:

- about `18` comb ALUTs
- about `134` registers
- gamma curve remains inferred RAM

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
  - `clip_left_wrap_skip_visible`
  - `clip_left_wrap_xflip_visible`
  - `clip_top_wrap_skipscale_visible`

## Build Command For UMK3 Proof RBF

Use Git Bash with Quartus and sv2v in PATH:

```bash
export PATH="/usr/bin:/bin:/c/intelFPGA_lite/17.0/quartus/bin64:/c/tools/sv2v/sv2v-Windows:$PATH"
cd /d/deck/fpga/umk3/_codex_sprite_diag
bash quartus/build_hw.sh USE_DDR3_GFX=1,USE_DDR3_VRAM=1,MISTER_DISABLE_ALSA=1,MISTER_DISABLE_YC=1,MISTER_DISABLE_ADAPTIVE=1,MISTER_SMALL_VBUF=1,UMK3_DISABLE_ARCADE_FX=1 Arcade-UMK3_DCS_CE_areafit1
```

This command completed successfully and emitted:

- `releases/Arcade-UMK3_DCS_CE_areafit1.rbf`
- `releases/Arcade-UMK3_DCS_CE_areafit1.mra`

The matching MRA has:

```xml
<rbf>Arcade-UMK3_DCS_CE_areafit1</rbf>
```

If a final user-facing release should use the older generic name, copy the RBF to `Arcade-UMK3_DCS_CE.rbf` or update the original MRA. For testing, use the `areafit1` pair together.

## How To Apply This To NBA Hangtime

Start from the working Wolf Unit video/CPU stack, then port the DCS board integration in this order:

1. Bring over `rtl/dcs/*` and `rtl/wolf/wolf_dcs_board.sv`.
2. Bring over the DCS DDR fetch wrapper if Hangtime stores samples in DDR3:
   - `rtl/sdram/wolf_dcs_ddr_top.sv`
3. Wire the sound command/status interface from the Wolf Unit CPU side to `wolf_dcs_board`.
4. Add a DCS ROM download region in the MRA and top-level download demux.
5. Keep DCS sample ROM in DDR3.
6. Keep ADSP PM/DM in inferred block RAM.
7. Run the DCS smoke test first, before full game integration.
8. Run exact Quartus map before fitter; do not spend hours fitting a design that maps over budget.
9. Search map reports for uninferred RAM warnings. Fix these before touching the ADSP core again.
10. Use NBA Hangtime assembly and MAME debugger traces to confirm sound command writes, IRQ/ack behavior, and DCS reset timing.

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
- Do not assume HQ2x/scandoubler are available in the proof RBF. They were intentionally compiled out to make room for DCS.
- Do not ignore uninferred RAM warnings. One small 2-entry tag warning is harmless, but large buffer warnings are usually the fastest path to a real area win.

## Current Best Explanation Of The Breakthrough

DCS initially looked impossible because the combined design was over budget. The ADSP cleanup helped, but the big missing piece was that video storage was wasting logic. Once the scanline line buffers were reshaped into true M10K RAM, the whole DCS-plus-video design dropped from over budget to a comfortable map-stage estimate.

For Hangtime, expect the same class of win: preserve the working Wolf Unit behavior, integrate DCS as a board-level module, keep big storage in DDR3/block RAM, and use map reports to hunt anything that Quartus accidentally expands into general logic.
