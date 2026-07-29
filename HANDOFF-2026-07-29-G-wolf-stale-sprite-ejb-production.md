# HANDOFF G — Wolf Unit stale-sprite ordering and EJB production release

This supersedes `HANDOFF-2026-07-29-F-wolf-dcs-reset-production.md`.
Use the seven existing Wolf Unit master MRAs with the replacement RBF below.

## Final artifact

Built and packaged successfully on 2026-07-29 from immutable source commit
`9585f80cb380050df3696d4f12825288dabd9c22`, tree
`521f78bf54b47fdba3216dc4d642d01b5e88c049`, placement seed 4.

```
releases/WolfUnit-Master/Arcade-WolfUnit-CRT-Adjust.rbf
size:   4,182,548 bytes
sha256: 4b3948d5d5616f1b55c6c1f08fa8a7d31c6a191fa389e8834127a9b16ffcf767
```

The root release copy and the package copy are byte-identical.
`quartus/verify_rbf.sh` reports `VERDICT: FRESH`.

The map command enabled exactly:

```
WOLF_MASTER=1
CRT_ADJUST=1
USE_DDR3_GFX=1
USE_DDR3_VRAM=1
```

No diagnostic overlay, synthetic DCS test, retired frame retimer, or
dedicated-game macro is present.

## Kabal/orphan-sprite ordering correction

The cabinet image of Kabal's ground saw was captured on the pre-Motaro build,
so the already-corrected scaled-source path remains relevant. A second,
independent ordering hole was nevertheless present in the current RTL.

MAME executes a Wolf DMA draw synchronously on the command write. The FPGA
renderer is serialized, and the timed completion path can let software reach a
later SRT page erase while private DMA work is still queued. The SRT D lane
previously waited for accepted C-lane writes but not for the private renderer.
It could therefore erase first and have the older projectile painted back
afterward.

`wolf_memsys` now holds an SRT request until `wolf_dma.busy` falls. That busy
signal falls only after the final queued command and downstream framebuffer
write drain, restoring the software-visible order without changing ordinary
CPU, DMA-register, or non-SRT memory traffic.

The focused regression begins a DMA fill and immediately requests SRT latch and
transfer. Production emits zero stale pixels. Removing only the new barrier
acknowledges SRT while DMA is busy and leaves exactly 800 non-zero stale
entries, so the test proves the intended dependency rather than merely passing
the final image.

## MK3/UMK3 EJB OSD action

The Wolf master OSD now includes:

```
Open EJB Menu (MK3/UMK3 Title)
```

Select it while the MK3 or UMK3 title logo is on screen and leave both Block
buttons released. The action is ignored for every non-MK profile and aborts if
the runtime MRA profile changes.

The input sequence was validated against both real MAME drivers:

```
P1 Block x5
P2 Block x10
P1 Block x3
P2 Block x1
P1 Block x2
P2 Block x2
P1 Block x3
P2 Block x4
```

Each press is two native frames down and two frames up. One-frame pulses did
not open the menu. Both MAME oracles opened the correct screen: `MK3 EJB MENU`
revision 2.1 and `ULTIMATE EJB MENU` revision 1.2. A mutation using the
frequently miscopied final count of three P2 presses is rejected by the RTL
sequence test.

## Preserved production content

- Native 506x289, 54.707 Hz video; no 59.9 Hz mode.
- Core-side CRT Adjust: H-Size `0..-8`, H-Position `-4..+48`, V-Shift
  `-13..+15`, with Off as native passthrough.
- Motaro/heavy-sprite scaled-address correction, 256-entry command queue, and
  existing SRT/erase behavior.
- Startup amplifier-pop guard and the state-independent DCS reset correction
  for the persistent high-pitched tone.
- Full 49,152-byte NVRAM persistence for 100% cabinet volume, audits, unlocks,
  and high scores.
- Identical CMOS rewrites do not retrigger the repeated OSD `Saving` cycle.
- All seven MRAs still point to `Arcade-WolfUnit-CRT-Adjust`.

## Quartus proof

Map, fit, all-corner TimeQuest, timing gate, and assembly completed with zero
errors. Every reported margin is positive:

| Corner | Setup | Hold | Recovery | Removal | Min pulse |
| --- | ---: | ---: | ---: | ---: | ---: |
| Slow 1100 mV, 100 C | +0.126 ns | +0.242 ns | +3.388 ns | +1.006 ns | +1.122 ns |
| Slow 1100 mV, -40 C | +0.120 ns | +0.122 ns | +3.530 ns | +0.909 ns | +1.122 ns |
| Fast 1100 mV, 100 C | +2.820 ns | +0.130 ns | +4.768 ns | +0.558 ns | +1.122 ns |
| Fast 1100 mV, -40 C | +3.350 ns | +0.112 ns | +5.080 ns | +0.448 ns | +1.122 ns |

Fitter use:

```
ALMs:               32,507 / 41,910 (78%)
registers:          29,350
block-memory bits:  3,194,580 / 5,662,720 (56%)
M10K blocks:        417 / 553 (75%)
DSP blocks:         52 / 112 (46%)
PLLs:               3 / 6 (50%)
```

The CRT Adjust 1024x24 buffer remains exactly 24,576 bits in three physical
M10Ks. The EJB injector costs 28 registers, 12 combinational ALUTs, and no
memory or DSP blocks.

## Offline and package proof

- All seven control/DIP profiles and exact-ROM boot gates pass.
- MK3 and UMK3 independently open their real EJB screens under the same
  two-frame RTL cadence.
- The final-P2-count mutation is rejected.
- The SRT-after-private-DMA test passes; removing the barrier reproduces 800
  stale pixels.
- All 203 DMA cases pass.
- The paced 20,971,520-byte graphics transfer is byte-exact with zero model
  errors.
- DCS startup, reset, and physical-output guards pass.
- The root/package RBF files are byte-identical.
- Exactly seven package MRAs target `Arcade-WolfUnit-CRT-Adjust`.

The shared Quartus ticket and lock were released normally after the verified
build. T-unit then took the next ticket without overlap. The historical source
commit and earlier handoff remain available for recovery.
