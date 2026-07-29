# HANDOFF D — WolfUnit CRT/PVM production release

This supersedes `HANDOFF-2026-07-28-C-crt-build-ready.md`. The earlier
`Arcade-WolfUnit-CRT-PVM-QDIAG.rbf` is a diagnostic image and must not be
shipped.

## Final artifact

Built successfully on 2026-07-28 from source commit
`574cbcb3923d0387cd762f3064d4758dc9e06d01`.

```
releases/WolfUnit-Master/Arcade-WolfUnit-CRT-PVM-MOTARO.rbf
size:   4,127,832 bytes
sha256: aa76a64daafd920d7e57350462ccf3d5c27cabbd88ed8935fbe2b5537cb42400
```

The map command used exactly:

```
WOLF_MASTER=1
CRT_RETIME=1
USE_DDR3_GFX=1
USE_DDR3_VRAM=1
```

There are no diagnostic, synthetic-sound, or dedicated-game macros in the
image. This specifically removes the rolling QDIAG overlay and restores the
shared Wolf master profile byte that the seven MRAs send at index 3.

## Included release fixes

- CRT/PVM retiming with a working Native 54.7 Hz / PVM 59.9 Hz OSD selector.
- Scaled-sprite source advancement pipelined through the pixel state, covering
  the Motaro/heavy-sprite path and its timeout-pair cadence.
- DCS startup and host-reset fades, eliminating the boot/reset sound pop while
  retaining exact full-gain samples after the short envelope.
- Full-image Wolf CMOS persistence. Volume, audits, unlocked characters, and
  high scores autosave after one quiet second; OSD open/close edges and the
  explicit save action also request a save.
- Seven checksum-valid 49,152-byte seed images, each starting at cabinet volume
  255/255 (100%).

All seven MRAs name `Arcade-WolfUnit-CRT-PVM-MOTARO`, use NVRAM index 4 with
size 49,152, and provide all game profiles 0 through 6:

| Profile | Game |
| ---: | --- |
| 0 | NHL Open Ice |
| 1 | WWF WrestleMania |
| 2 | Mortal Kombat 3 |
| 3 | Ultimate Mortal Kombat 3 |
| 4 | NBA Hangtime |
| 5 | NBA Maximum Hangtime |
| 6 | Rampage World Tour |

## Quartus proof

Map, fit, all-corner TimeQuest, and assembly completed with zero errors. The
minimum margins across all four timing corners are:

```
setup:      +0.232 ns
hold:       +0.115 ns
recovery:   +3.893 ns
removal:    +0.344 ns
min pulse:  +1.122 ns
```

Fitter use:

```
ALMs:               33,065 / 41,910 (79%)
registers:          29,327
block-memory bits:  3,094,100 / 5,662,720 (55%)
M10K blocks:        406 / 553 (73%)
DSP blocks:         52 / 112 (46%)
PLLs:               3 / 6 (50%)
```

The fitter RAM table proves the CRT stores are real block RAM:

```
wline: 200x64, 12,800 bits, 2 M10Ks
lbuf:  200x48,  9,600 bits, 2 M10Ks
```

`quartus/verify_rbf.sh` reports `VERDICT: FRESH`. The two release-tree copies
have the same SHA-256 shown above.

## Green release gates

- Four CRT framebuffer/retimer/geometry/end-to-end suites.
- DCS startup-ramp, host-reset-fade, and online-pop suites.
- Full-image NVRAM save/reload, CPU CMOS gating, seven seed validations, and
  clean 20-second MAME boots for every seed.
- All seven game profiles.
- 203-case sprite DMA matrix plus scaled cadence and timeout-pair suites.
- Production sv2v conversion and top-level elaboration with the exact final
  macro set.

The RBF and package are ready for cabinet validation. The golden tree and
previously shipped images were not modified.
