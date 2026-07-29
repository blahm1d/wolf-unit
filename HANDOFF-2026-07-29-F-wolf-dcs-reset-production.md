# HANDOFF F — Wolf Unit DCS reset production correction

This supersedes `HANDOFF-2026-07-29-E-wolf-crt-adjust-production.md`.
Use the seven existing Wolf Unit master MRAs with the replacement RBF below.

## Final artifact

Built and packaged successfully on 2026-07-29 from immutable source commit
`be5e1b34ae35f5b7cdc49fac853ca7f7cf776c2b`, tree
`74e2e5ced0e2cb6bff22cedafb99e6925522256f`.

```
releases/WolfUnit-Master/Arcade-WolfUnit-CRT-Adjust.rbf
size:   4,161,256 bytes
sha256: bd5e9eeb99c75d7a0dbb2941b5d32ca5c858d6c1940189c539b247bed30878b9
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

## Correction

Cabinet testing found a high-pitched tone after player death that could
survive a game restart. The prior board reset emptied the outer PCM FIFO but
left the ADSP SPORT1 circular-buffer engine and its control shadows armed. It
could also miss a short board reset while the ADSP was in its streaming boot
state.

The corrected reset is state-independent and now:

- aborts boot, live execution, or a stalled memory/drain operation;
- clears SPORT1 active, size, increment, source register, base, drain count,
  due flag, and live SPORT1/system-control shadows;
- clears a pending wrapper DAC slot and discards queued PCM;
- blocks mailbox and DAC state changes while reset is active;
- reboots cleanly from DCS sound bank 0.

The existing sample-cadenced reset fade and the final 4,096-sample
physical-output release remain in place, so the earlier amplifier-like startup
pop correction is preserved.

The focused regression seeds a live circular buffer, an immediately due drain,
both control shadows, and a pending DAC slot while reset occurs during boot.
It proves all producer state clears, zero stale PCM is pushed for four DAC
windows after release, the FIFO stays empty, and the physical output remains
at exact signed zero. Reset fade, positive/negative startup ramp, 4,096-slot
silent boot, onset de-click, and exact full-gain bypass also pass.

## Preserved production content

- Native 506x289, 54.707 Hz video; the unstable 59.9 Hz frame retimer remains
  absent.
- Core-side CRT Adjust: H-Size `0..-8`, H-Position `-4..+48`, V-Shift
  `-13..+15`, with Off as native passthrough.
- Motaro/heavy-sprite scaled-address, SRT/erase, and 256-entry command-queue
  fixes.
- Full 49,152-byte NVRAM persistence for 100% volume, audits, unlocks, and
  high scores.
- Identical CMOS rewrites do not retrigger the OSD `Saving` cycle.
- All seven MRAs still point to `Arcade-WolfUnit-CRT-Adjust`.

## Quartus proof

The single authorized seed-4 run completed map, fit, all-corner TimeQuest, and
assembly with zero errors:

| Corner | Setup | Hold | Recovery | Removal | Min pulse |
| --- | ---: | ---: | ---: | ---: | ---: |
| Slow 1100 mV, 100 C | +0.250 ns | +0.244 ns | +3.700 ns | +0.692 ns | +1.122 ns |
| Slow 1100 mV, -40 C | +0.025 ns | +0.133 ns | +3.874 ns | +0.661 ns | +1.122 ns |
| Fast 1100 mV, 100 C | +3.162 ns | +0.131 ns | +4.922 ns | +0.348 ns | +1.122 ns |
| Fast 1100 mV, -40 C | +3.603 ns | +0.087 ns | +5.215 ns | +0.296 ns | +1.122 ns |

Fitter use:

```
ALMs:               32,940 / 41,910 (79%)
registers:          29,422
block-memory bits:  3,194,580 / 5,662,720 (56%)
M10K blocks:        417 / 553 (75%)
DSP blocks:         52 / 112 (46%)
PLLs:               3 / 6 (50%)
```

The CRT Adjust 1024x24 line buffer remains exactly three physical M10Ks.
The shared Quartus ticket and lock were released normally after the successful
freshness and seven-MRA package checks. The golden tree and historical release
images were not modified.
