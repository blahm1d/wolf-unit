# HANDOFF H — Wolf Unit manual-NVRAM production release

This supersedes `HANDOFF-2026-07-29-G-wolf-stale-sprite-ejb-production.md`.
Use the same seven Wolf Unit master MRAs with the replacement RBF below.

## Final artifact

Built and packaged successfully on 2026-07-29 from immutable source commit
`17e212027e087a873bb5a7e5ec15f81a5f827dbb`, tree
`c487a629cfb2ff39bc5ae4996cd3f6f335214970`, placement seed 4.

```
releases/WolfUnit-Master/Arcade-WolfUnit-CRT-Adjust.rbf
size:   4,164,048 bytes
sha256: eb57936f64f55065fd39ad07b1a1c5d264bdb9c61b52b9d2ec075a4be25872ae
```

The root release copy and package copy are byte-identical.
`quartus/verify_rbf.sh` reports `VERDICT: FRESH`.
Exactly seven package MRAs target `Arcade-WolfUnit-CRT-Adjust`.

## NVRAM behavior

`Save NVRAM` is now the only action that requests an index-4 upload.
The `Autosave NVRAM` OSD item and the bridge's timer/OSD-edge triggers were
removed. Gameplay CMOS writes, volume changes, OSD open/close, and
`Clear NVRAM` only mark the live image dirty; they never produce a background
`Saving NVRAM` notification.

After changing volume, earning a high score, unlocking a character, or clearing
NVRAM, the player must select `Save NVRAM` once before powering off. Whole-image
restore remains intact, and all seven supplied NVRAM seeds still start at
cabinet volume `0xFF`.

The focused regression proves zero upload requests after gameplay writes. It
then proves one request per manual action, no retrigger while the action is
held, full-image save/restore of unlock and high-score stand-ins, volume
persistence, manual save after clear, and preservation of a CPU write
coincident with upload start. A mutation that reconnects a game-side write to
the upload request is rejected.

## CRT controls

The production image retains the shared native-refresh CRT Adjust menu:

- CRT Adjust: Off/On
- H-Size: `0..-8`
- H-Position: `-4..+48`
- V-Shift: `-13..+15`

Wolf remains at its native 506x289, 54.707 Hz raster. The unstable 59.9 Hz
full-frame retimer is not present. The complete exposed CRT cross-product and
invalid-code neutralization gate pass.

## Preserved production content

- Motaro/heavy-sprite scaled-address correction and 256-entry command queue.
- SRT-after-private-DMA ordering correction for Kabal/orphan projectiles.
- Startup amplifier-pop guard and state-independent DCS reset correction for
  the persistent high-pitched tone.
- MK3/UMK3 EJB OSD action.
- Seven runtime game profiles and seven MRAs sharing one RBF.

## Quartus proof

Map, fit, all-corner TimeQuest, the hard timing gate, and assembly completed
with zero errors. Every reported margin is positive:

| Corner | Setup | Hold | Recovery | Removal | Min pulse |
| --- | ---: | ---: | ---: | ---: | ---: |
| Slow 1100 mV, 100 C | +0.265 ns | +0.243 ns | +4.569 ns | +0.976 ns | +1.122 ns |
| Slow 1100 mV, -40 C | +0.149 ns | +0.149 ns | +4.696 ns | +0.904 ns | +1.122 ns |
| Fast 1100 mV, 100 C | +2.863 ns | +0.131 ns | +5.441 ns | +0.488 ns | +1.122 ns |
| Fast 1100 mV, -40 C | +3.563 ns | +0.115 ns | +5.641 ns | +0.417 ns | +1.122 ns |

Fitter use:

```
ALMs:               32,413 / 41,910 (77%)
registers:          29,179
block-memory bits:  3,194,580 / 5,662,720 (56%)
M10K blocks:        417 / 553 (75%)
DSP blocks:         52 / 112 (46%)
PLLs:               3 / 6 (50%)
```

The production macro set was exactly:

```
WOLF_MASTER=1
CRT_ADJUST=1
USE_DDR3_GFX=1
USE_DDR3_VRAM=1
```

No diagnostic overlay, synthetic DCS test, retired frame retimer, or
dedicated-game macro is present. The shared Quartus ticket and lock were
released normally after the verified build.
