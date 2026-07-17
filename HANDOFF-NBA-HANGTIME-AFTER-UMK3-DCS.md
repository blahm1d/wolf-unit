# NBA Hangtime handoff after UMK3 DCS

This handoff is for a future agent. Do not start this pivot until the current
UMK3 build proves that DCS sound is actually working on hardware while keeping
the latest UMK3 sprite/video behavior intact.

## Gate before starting

Only begin the NBA Hangtime branch after all of these are true:

1. UMK3 boots and reaches gameplay with the latest sprite-good RTL lineage.
2. DCS sound ROMs download through MRA index 2.
3. The DCS board is wired into `wolf_top` and produces real audio on cab.
4. UMK3 character sprites are at least as good as the known FIFO96/sprite-good
   build, not regressed to an old no-character/early-gfx state.
5. The new UMK3 RBF and matching MRA are kept together in `releases/`.

If any of those fail, stay on UMK3. Do not use Hangtime as an escape hatch.

## What to inherit from UMK3

Use the current `_codex_sprite_diag` worktree as the Wolf-unit hardware base.
Do not restart from the older `Arcade-UMK3_MiSTer` donor tree if it regresses
video.

Important inherited modules:

- `rtl/wolf/wolf_dma.sv`
- `rtl/wolf/wolf_top.sv`
- `rtl/wolf/wolf_memsys.sv`
- `rtl/wolf/wolf_mem.sv`
- `rtl/wolf/wolf_video_top.sv`
- `rtl/sdram/stv_vram_ddr_top.sv`
- `rtl/sdram/stv_vram_ddr_agent.sv`
- `rtl/sdram/wolf_gfx_ddr_top.sv`
- `rtl/sdram/wolf_dcs_ddr_top.sv`
- `rtl/sdram/wolf_ddr3_arb.sv`
- `rtl/wolf/wolf_dcs_board.sv`
- `rtl/dcs/adsp2105.sv`
- `rtl/dcs/dcs_mem.sv`

Important inherited behavior:

- Busy-time DMA queue depth is currently 96 and was selected from measured
  UMK3 fight/attract stress, not guessed.
- The isolated blitter passes clipped/offscreen/wrapped sprite cases.
- The frame-200 DDR contention replay passes entry-exact.
- The remaining UMK3 video bugs are likely live timing/order/page-publication
  issues, not simple X/Y clipping arithmetic.
- DCS is routed as a packed U2|U3|U4|U5 ROM stream through MRA index 2 into
  `wolf_dcs_ddr_top`, then consumed by `wolf_dcs_board`.

Read first:

- `HANDOFF-INHERITED-WOLF-STACK.md`
- `STATUS.md`
- this file

## External software oracle

Use the NBA Hangtime assembly source as the software oracle:

- GitHub: `https://github.com/historicalsource/nba-hangtime`
- Local checkout should live outside the UMK3 worktree, for example:
  `D:/deck/fpga/historicalsource/nba-hangtime` or another clear sibling path.

The assembly is valuable because it can answer questions UMK3 currently forces
us to infer from traces:

- How the game submits DMA lists.
- How it waits for DMA completion.
- How it flips/publishes display pages.
- Whether partially offscreen sprites are submitted and left to hardware
  clipping.
- How background layers, animated props, and mirrored/split large sprites are
  ordered.
- How DCS command/status handshakes are expected to behave.

Do not treat Hangtime as automatically identical to UMK3. Treat it as a clear
Wolf-unit codebase that can expose hardware contracts.

## MAME debugger usage

Use MAME debugger and Lua tracing to make the assembly executable evidence.

Known MAME paths from this machine:

- Preferred PATH command: `mame`
- Chocolatey path: `C:/ProgramData/chocolatey/bin/mame.exe`
- Additional local MAME: `D:/deck/fpga/starwars/sw/starwars-mister/.tools/mame0287/mame.exe`

Useful launch shapes:

```bash
mame nbahangt -window -debug
mame nbahangt -window -debug -debugscript <script>
```

Confirm the exact MAME set name and ROM revision before building an MRA. If the
assembly labels target a specific Hangtime revision, align the ROM set and MAME
trace to that revision.

Capture strategy:

1. Use the assembly labels to identify boot, main loop, DMA submit, DMA wait,
   page flip, sound command, and sound status routines.
2. In MAME, break/watch around those routines and log:
   - TMS34010 PC
   - DMA register writes
   - DMA command trigger order
   - sound command/status reads and writes
   - page/display register writes
   - frame number and vblank timing
3. Convert those traces into small repo-local ledgers/testbenches, not giant
   opaque logs.
4. Compare the Hangtime trace against the UMK3 RTL contracts.

## Initial Hangtime goal

The goal is not perfect Hangtime first. The goal is playable-enough Hangtime
that exercises the same Wolf-unit subsystems:

- CPU boots real game code.
- Program ROM mapping is correct.
- Main RAM/CMOS/IO are sane.
- DCS handshakes and audio are alive.
- GFX ROMs download and blitter can draw.
- Inputs/coins/start work.
- Basic gameplay reaches court action.

Once playable, use it to find CPU or bus timing bugs that UMK3 may also suffer
from.

## Expected reusable UMK3 pieces

Likely reusable with small mapping changes:

- TMS34010 core and same-clock CPU/memsys adapter.
- SDRAM program ROM and RAM plumbing.
- Wolf DMA blitter.
- DDR3 gfx ROM storage and read path.
- DDR3 VRAM path.
- DCS board and DCS ROM DDR path.
- MiSTer download FIFO/backpressure pattern.
- MAME-trace-to-ledger methodology.

Likely game-specific:

- MRA ROM part names/order.
- Input mapping.
- PIC/security behavior.
- CMOS defaults and service settings.
- Game-specific sound command expectations.
- Any NBA-specific DMA tables or boot diagnostics.

## CPU fixes must flow back to UMK3

A major reason to run Hangtime is to expose TMS34010/core bugs in a codebase
with assembly labels. Any confirmed CPU fix should be wrapped back into UMK3.

Process:

1. Reproduce the bug in Hangtime with assembly label + MAME debugger evidence.
2. Reduce it to a small CPU or memsys regression.
3. Patch the shared RTL, not only the Hangtime fork.
4. Run the Hangtime regression.
5. Run the UMK3 boot/top replay or closest available UMK3 gate.
6. Confirm UMK3 does not lose the sprite/DCS progress.

Candidate CPU-risk areas already suspected from prior work:

- Memory-read data capture at ack versus writeback.
- MOVE field/load timing.
- Interrupt entry/return edge cases.
- DMA register readback timing.
- Peripheral side effects tied to acknowledged reads.

Do not silently fork the CPU core into a Hangtime-only version unless the
hardware truly differs. These are same-family Wolf-unit games.

## First agent tasks

1. Confirm UMK3 DCS build provenance:
   - latest sprite-good RTL
   - DCS modules wired
   - MRA index 2 present
   - no stale no-character RBF lineage
2. Create or select a clean Hangtime worktree.
3. Bring over the proven Wolf stack, including DCS.
4. Build a Hangtime MRA with correct program/gfx/sound ROM layout.
5. Use MAME debugger plus assembly labels to trace boot and first DMA/sound
   handshakes.
6. Get to first visible screen, then coin/start, then court action.
7. Report every shared RTL fix as a UMK3 backport candidate.

## Non-goals

- Do not run long blind 20-ROM marches before a small trace explains the failure.
- Do not rewrite the DCS core just because the first Hangtime boot fails.
- Do not regress UMK3 sprite-good behavior to import sound.
- Do not treat MAME output as trial-and-error visuals only; use debugger labels,
  register writes, and frame timing.

