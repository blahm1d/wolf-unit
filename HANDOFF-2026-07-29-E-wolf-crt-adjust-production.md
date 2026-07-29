# HANDOFF E — Wolf Unit native CRT Adjust production release

This supersedes `HANDOFF-2026-07-28-D-wolf-crt-production.md`. Do not ship the
earlier `Arcade-WolfUnit-CRT-PVM-QDIAG.rbf` diagnostic image or use the
cabinet-unstable 59.9 Hz full-frame retimer.

## Final artifact

Built and packaged successfully on 2026-07-29 from source commit
`0ca9acbd84088873f66299dd215f59ae1d7f094c`.

```
releases/WolfUnit-Master/Arcade-WolfUnit-CRT-Adjust.rbf
size:   4,118,532 bytes
sha256: 670605c0d0b25f514f46359d05b0cb613c7523d37db1c0dfd4c12b65e6290ff2
```

The root release copy and package copy are byte-identical.
`quartus/verify_rbf.sh` reports `VERDICT: FRESH`.

The map command enabled exactly:

```
WOLF_MASTER=1
CRT_ADJUST=1
USE_DDR3_GFX=1
USE_DDR3_VRAM=1
```

No diagnostic overlay, synthetic DCS test, or dedicated-game macro is present.

## Included release fixes

- Removes the unstable 59.9 Hz frame retimer. Wolf stays at its native
  506x289, 54.707 Hz cadence.
- Adds the core-side MiSTer CRT Adjust line buffer with an exact,
  porch-qualified menu: H-Size `0..-8`, H-Position `-4..+48`, and V-Shift
  `-13..+15`. Off is a bit-exact native passthrough.
- Retains the cabinet-proven 256-entry command queue, SRT/erase behavior, and
  pipelined scaled-sprite advancement covering Motaro/heavy sprites.
- Holds the physical audio outputs at signed zero through configuration, core
  reset, and ROM download, then begins a 4,096-sample release on the first
  non-zero real DCS program sample. Full gain is exact after the release.
- Saves the complete 49,152-byte CMOS image. Cabinet volume, audits, character
  unlocks, and high scores persist through the MRA index-4 NVRAM bridge.
- Starts all seven games at checksum-valid cabinet volume 255/255 (100%).
- Suppresses dirty pulses for identical CMOS rewrites, stopping the repeated
  OSD `Saving` cycle without dropping real CMOS changes.

## Seven MRAs

Every MRA points to `Arcade-WolfUnit-CRT-Adjust`:

| Profile | MRA |
| ---: | --- |
| 0 | NHL Open Ice - 2 on 2 Challenge (rev 1.21) |
| 1 | WWF WrestleMania (rev 1.30 08-10-95) |
| 2 | Mortal Kombat 3 (rev 2.1) |
| 3 | Ultimate Mortal Kombat 3 |
| 4 | NBA Hangtime (L1.3) |
| 5 | NBA Maximum Hangtime (L1.03 06-09-97) |
| 6 | Rampage World Tour |

The obsolete package copy
`releases/WolfUnit-Master/Arcade-WolfUnit-CRT-PVM-MOTARO.rbf` was removed only
after the replacement RBF, seven MRA targets, hash, and byte identity were
verified. Historical root release images were left untouched.

## Quartus proof

Placement seed 4 completed map, fit, all-corner TimeQuest, and assembly with
zero errors:

| Corner | Setup | Hold | Recovery | Removal | Min pulse |
| --- | ---: | ---: | ---: | ---: | ---: |
| Slow 1100 mV, 100 C | +0.444 ns | +0.243 ns | +3.896 ns | +0.921 ns | +1.122 ns |
| Slow 1100 mV, -40 C | +0.280 ns | +0.143 ns | +4.041 ns | +0.901 ns | +1.122 ns |
| Fast 1100 mV, 100 C | +3.365 ns | +0.129 ns | +5.008 ns | +0.509 ns | +1.122 ns |
| Fast 1100 mV, -40 C | +3.658 ns | +0.109 ns | +5.291 ns | +0.441 ns | +1.122 ns |

The hard pre-assembly timing gate rejected seed 6 at -0.012 ns and seed 5 at
-0.140 ns. No RBF was assembled for either failing placement. Seed 4 closed
without an RTL, constraint, exception, or clock change.

Fitter use:

```
ALMs:               32,262 / 41,910 (77%)
registers:          29,237
block-memory bits:  3,194,580 / 5,662,720 (56%)
M10K blocks:        417 / 553 (75%)
DSP blocks:         52 / 112 (46%)
PLLs:               3 / 6 (50%)
```

The fitter RAM table places the CRT Adjust 1024x24, 24,576-bit line buffer in
three M10Ks.

## Green release gates

- Exact 53x9 Wolf CRT H-position/H-size cross-product, V-shift extremes,
  On/Off transitions, native line/frame cadence, sync blanking, row coherence,
  and invalid-status neutral behavior.
- Real-ROM DCS silent-boot measurement plus final-pin signed-zero startup guard
  and exact full-gain bypass.
- Functional and physical-BRAM CMOS save/reload, unchanged-write suppression,
  seven checksum-valid 100% volume seeds, unlock/high-score persistence path,
  and exact fresh-NVRAM game boots.
- All seven game profiles, PIC protocols, WWF I/O shuffle, and Rampage boot.
- 203 sprite-DMA cases, scaled timeout/cadence behavior, SRT liveness, and
  end-to-end graphics download mutants.
- A paced byte-exact 20,971,520-byte graphics transfer covering every MRA
  graphics part.

The golden tree and previously shipped root images were not modified.
