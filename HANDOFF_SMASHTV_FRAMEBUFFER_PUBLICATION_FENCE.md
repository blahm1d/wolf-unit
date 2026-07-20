# Smash TV agent handoff: DDR framebuffer publication and missing sprites

## Executive summary

Do not implement a screen-specific or sprite-specific workaround. The fault
under investigation is a coherence race between framebuffer writes accepted by
the HPS DDR bridge and later scanout row fills. The proposed correction is a
hardware-wide publication fence for each 256-row VRAM region. It contains no
game addresses, object IDs, screen names, or graphics-ROM exceptions.

NBA Hangtime is the controlled reproducer because its original assembly and
MAME execution provide an exact ten-command purple-transition oracle. The same
DDR page mechanism also carries static screens, backgrounds, players, UI, and
UMK3 sprites. The Hangtime transition proves the mechanism; it does not limit
the scope of the fix.

Before porting anything, determine whether the Smash TV configuration actually
instantiates the same DDR VRAM path. If it uses only the original SDRAM
framebuffer path, this particular fence is not active and must not be copied by
name alone.

## Observed failures that motivated the work

UMK3 cabinet symptoms:

- fighter biography portraits lose rectangular components;
- the left side of an animated character can disappear during some idle frames;
- moving/parallax stage layers disappear;
- old fighter pixels smear into places where an updated background should be;
- the result depends on history and animation timing, and can occasionally be
  complete.

NBA Hangtime produced the same class of failure:

- the purple basketball transition slices remained on screen instead of
  assembling, disassembling, and clearing;
- two static intro screens, Best Overall Player, and the Hangtime splash were
  obscured or absent;
- gameplay contained missing backgrounds and smeared animated players.

Those symptoms are not consistent with one fixed bad sprite address. They are
consistent with recently written rows sometimes being scanned from an older
DDR image.

## The failure mechanism

The DDR bridge can accept a write before the new data is physically observable
by a later read. The old scan path invalidated its cached row once, at write
acceptance. This sequence was therefore possible:

1. The game draws new sprites/backgrounds into the hidden framebuffer page.
2. The DDR bridge accepts the write, but physical publication is still pending.
3. The scan cache is invalidated once.
4. A cold scan-row fill occurs before DDR contains the new pixels.
5. Scanout refills the row with old DDR data and treats it as valid.
6. The game flips to that page; the stale row persists on screen.

Scanout knows only page/row addresses. It does not know which pixels are a ball,
player, background, or UI object. That is why one page race can cause all of the
apparently different sprite failures.

The visual pattern also follows naturally:

- stable floors and planes often look correct because they were committed long
  before scanout;
- animated layers are rewritten continually and repeatedly enter the race;
- a missing new background row exposes old fighter pixels, which looks like
  fighter smear;
- multi-part or multi-row characters can lose only one side or component.

## The implemented publication fence

Authoritative source:

- `rtl/sdram/stv_vram_ddr_agent.sv`
- `rtl/sdram/stv_vram_ddr_top.sv`

### Persistent write-retirement metadata

`stv_vram_ddr_agent.sv` reports:

- `tst_wr_done`: the bridge accepted the final beat;
- `tst_wr_base`: transaction base address;
- `tst_wr_count`: accepted beat count;
- `tst_wr_last_data`: exact final accepted 64-bit value.

These signals reset only with `sdram_por`, matching the persistent DDR agent.
They deliberately survive a core reset that can occur after the bridge accepts
a transaction but before the local requester finishes accounting for it.

`tst_wr_done` is not described as a physical DRAM commit acknowledgement. It is
the event that arms the later readback proof.

### Four independent 256-row regions

`stv_vram_ddr_top.sv` tracks four dirty regions over the complete 19-bit,
1024-row VRAM contract. Region selection comes from the retired transaction
address, using row-region bits `[16:15]` of the 64-bit-beat address.

Both endpoints of a transaction are included. A burst crossing rows 255/256,
511/512, or 767/768 dirties both regions. Do not replace this with first-region
tracking.

Each dirty region stores an exact proof address and expected 64-bit value. When
any later write retires, every already-dirty region advances its proof to that
later transaction. This is essential: transactions are single-outstanding, so
the newest accepted write orders all older writes. Without advancement, a later
cross-region transaction can overwrite an old proof address and leave another
region waiting forever for a value that will never reappear.

### Scanout behavior

Before a cold row fill, scanout checks the dirty bit for that row's region.

- Clean region: issue the normal scan burst.
- Dirty region: issue a one-beat read of the region's proof address.
- Returned value differs: keep the region dirty and poll again.
- Returned value matches: clear that region, then allow its normal scan fill.

Only the requested region is blocked. A global fence was mutation-tested and
rejected because unrelated-region writes can starve visible scanout.

There is also a one-cycle retirement-collision hold: if a scan request arrives
on the same edge that new write metadata is consumed, it cannot bypass the new
dirty state by observing the previous clean bit.

## Exact Hangtime oracle: assembly, MAME, and RTL

Original Midway assembly is part of the proof, not decoration:

- `nba-hangtime/BACKUP/CODE113L/NDSP1.ASM`, `DISPLAY`: draws BAKLST and
  OBJLST through `dma_objlst2d`;
- `dma_objlst2d`: loads object flags, CTRL/SAG/SIZE/PAL/XY and executes the
  object DMA setup;
- `dma_irq`: drains six-longword queue entries with COMMAND written last.

The captured first purple transition contains ten commands. MAME costs them at
103,140 geometric pixels and 4.228740 ms, about 23% of a 54.5 Hz frame. It is
not a raw frame-bandwidth overload.

The exact ordered visible-write oracle contains:

- 10 blits;
- 102,254 destination writes;
- FNV64 `AB53B17F4D92E29A`;
- final proof beat address `0x3FA82`, expected value `0x020A`.

With real Hangtime graphics, RTL produces the same ten blits, write count, and
hash. It finishes with 911,432 clocks of physical-frame margin.

Evidence document:

- `sim/traces/nbahangt_l13_transition_scan_fence.md`

Assembly IRQ call/state/order proof:

- `sim/traces/nbahangt_l13_dma_irq_assembly.md`

## The discriminating simulation result

The DDR model can delay physical write publication by 3,000 clocks, longer than
the old guessed 2,047-clock guard.

| Design | Delayed-publication result |
|---|---|
| No publication fence | Reads stale page data |
| Legacy 2,047-clock timer | Final beat is stale `0000`, expected `020A` |
| Exact readback fence | Final-beat check passes |
| Exact fence, full hidden page | 115,824 visible reads, zero errors |

The full-page scan covers rows 256..511 and columns 0..455. It is intentionally
larger than the basketball pixels: it verifies the page that every other sprite
and background on that frame shares.

Primary regressions:

- `sim/run_ddr3.sh`
- `sim/run_wolf_vram_aba_partial.sh`
- `sim/run_wolf_video_ddr_pageflip.sh`
- Hangtime replay through `sim/tb_wolf_peak_fight_budget.sv`

Mutations must expose actual stale values, not merely an internal counter
difference. Existing mutations kill:

- removal of the scan fence;
- the legacy fixed timer under a publication delay longer than its bound;
- global fencing that starves another region;
- first-region-only boundary handling;
- loss of a reset-orphan transaction;
- stale partial-write merging when both forwarding and the range guard are
  removed.

## CPU compatibility work: related to boot, not the sprite root cause

Hangtime also found two genuine missing TMS34010 forms:

- `D60E 2060 0100` at `FF806CF0`: `MOVE @01002060h,*A14+,1`, matching
  `NDSP1.ASM` `move @OFREE,*a14+,L`;
- `BC08 0067 00F7` at `FF920CB0`: `MOVB *A0(67h),*A8(F7h)`, matching
  `PLYR3.ASM` `movb *a0(ICTRL+7),*a8(OCTRL+7)`.

Those CPU fixes are correct shared-core compatibility work, but they are not
the explanation for the purple transition or missing backgrounds. The purple
queue executes before BC08 is reached. Do not conflate “game now boots” with
“framebuffer is coherent.”

A predictive MAME run executed 127,105,289 instructions over 8,844 unique ROM
PCs and found no remaining reachable opcode rejected by the updated decoder.

## What the Smash TV agent should do

### 1. Confirm the actual memory path

Trace the selected build macros and module instantiations from the top level to
the framebuffer:

- Does Smash TV enable `USE_DDR3_VRAM`?
- Does its active path instantiate `stv_vram_ddr_top` and
  `stv_vram_ddr_agent`?
- Or does it use the original SDRAM-only `vram_sdram` path?

If the active path does not pass through these modules, the Hangtime fence is
not a Smash TV fix yet. Establish the equivalent publication boundary in the
actual active path instead of adding unused code.

### 2. Preserve the game-independent design

If the shared DDR path is active, use the exact authoritative modules. Do not
add checks for a particular screen, sprite number, ROM range, DMA source, or
display-list address. Preserve:

- four independent regions;
- endpoint-aware cross-boundary masks;
- persistence across core reset;
- proof advancement on later accepted writes;
- retirement-collision protection;
- per-region rather than global scan blocking.

### 3. Build a Smash TV workload oracle

Use MAME to capture the command order and destination writes for at least one
high-motion scene with a stable reproduction path. Compare:

- accepted DMA commands and their order;
- exact ordered framebuffer write stream;
- final page hash;
- frame cost and margin;
- page selected at each display flip.

MAME supplies draw semantics and software-visible ordering. It does not reveal
the original ASIC's hidden cycle timing, so local latency/handshake policy must
still be proven by simulation.

### 4. Run discriminating latency tests

Do not stop at a zero-delay memory model. Separate bridge acceptance from
physical read visibility by more than any legacy timer. The old policy must
fail with a stale pixel; the publication-qualified design must pass both a tail
probe and a complete hidden-page scan.

Also exercise:

- all 256-row boundaries;
- writes to one region while another is scanned;
- core reset during a posted write;
- same-word partial writes and read-modify-write traffic;
- back-to-back transactions that advance another region's proof.

### 5. Close timing without weakening the fence

The first Hangtime publication-fence fits exposed a pre-existing marginal HDMI
scaler path, not a fence path. The exact report ran from
`ascal|o_vpix_inner[1].g[5]` to `ascal|o_poly_lum[7]` through two serial 8-bit
maximum comparisons. The scaler's `poly_lum` maximum was rewritten as an
equivalent parallel comparison tree and exhaustively checked for all
16,777,216 RGB combinations.

Do not accept an RBF merely because `quartus_sta` exits zero: inspect every
reported setup, hold, recovery, removal, and minimum-pulse-width slack at all
four operating corners. Any negative slack rejects the artifact.

### 6. Cabinet acceptance criteria

Observe multiple attract/gameplay loops, not a single good frame. Record:

- static title/instruction art completeness;
- animated players across complete idle/movement cycles;
- moving background layers;
- disappearance or persistence of smear;
- page transitions and any old fragments left behind;
- audio and input behavior as regressions.

Classify the result as solved, materially improved, unchanged, or newly broken.
A single complete sprite is not sufficient proof.

## Important caveat for a definitive design

The present fence polls for the final accepted value. Its strongest hardware
interpretation depends on ordered read-after-write behavior at the HPS DDR
interface. The delayed-publication model deliberately returns stale data until
publication and therefore discriminates the Hangtime workload because the proof
value changes from `0000` to `020A`.

For a fully general proof, confirm that a read issued after the accepted write
cannot bypass that write even when the old and new 64-bit values are identical.
If the interface does not guarantee this, equality alone has an ABA/same-value
ambiguity. The rigorous alternatives are:

- a bridge response explicitly documented to mean publication;
- an ordered barrier with proven read-after-write semantics;
- a write-through/shadow row source used until publication is confirmed.

Do not hide this caveat with a longer guessed timer. The cabinet build tests the
leading reproduced mechanism; it is not permission to overstate an undocumented
DDR guarantee.

## Files to read first

1. `HANDOFF_UMK3_Q256_SCANFIX.md`
2. `sim/traces/nbahangt_l13_transition_scan_fence.md`
3. `sim/traces/nbahangt_l13_dma_irq_assembly.md`
4. `rtl/sdram/stv_vram_ddr_agent.sv`
5. `rtl/sdram/stv_vram_ddr_top.sv`
6. `sim/tb_vram_ddr_xdiff.sv`
7. `sim/tb_wolf_peak_fight_budget.sv`
8. `sim/run_ddr3.sh`
9. `sim/run_wolf_vram_aba_partial.sh`
10. `sim/run_wolf_video_ddr_pageflip.sh`

## Bottom line

Treat the purple basketball as a high-quality diagnostic workload, not a
special-case target. The correction is a page-publication rule beneath all
sprites. On Smash TV, first prove that the same DDR path is active, then reproduce
the stale-page failure with a game-specific oracle, retain the per-region fence
invariants, close all timing corners, and validate multiple complete animation
cycles on cabinet hardware.

## Accepted Hangtime reference build

The clean playable reference build completed after the scaler timing
restructure:

- build macros: `NBA_HANGTIME=1`, `USE_DDR3_GFX=1`, `USE_DDR3_VRAM=1`;
- Quartus seed 4;
- all four timing corners positive;
- worst setup `+0.010 ns`, hold `+0.103 ns`, recovery `+4.379 ns`, removal
  `+0.360 ns`, minimum pulse width `+1.122 ns`;
- assembler zero errors / zero warnings;
- RBF SHA256
  `2C72A244BD2F294EE8427649855017A243B58CB67D2B13F7DF295ECD700F0C2C`.

Release pair:

- `releases/Arcade-NBAHangtime_SCANFENCE.rbf`
- `releases/Arcade-NBAHangtime_SCANFENCE.mra`
