# Midway Wolf Unit master core

This package uses one FPGA core:

- `Arcade-WolfUnit-CRT-PVM-MOTARO.rbf`

Every MRA sends a one-byte game profile to that same RBF before loading its
program, graphics, and DCS sound ROMs.

| Profile | Game | Runtime differences |
| --- | --- | --- |
| 0 | NHL Open Ice | 2P/4P hockey controls, Open Ice DIP layout, development-528 PIC |
| 1 | WWF WrestleMania | five buttons, WWF dynamic I/O shuffle, development-528 PIC |
| 2 | Mortal Kombat 3 | six buttons, MK3 512 KiB tail graphics sockets, development-528 PIC |
| 3 | Ultimate Mortal Kombat 3 | six buttons, captured UMK3 463 PIC |
| 4 | NBA Hangtime | 2P/4P basketball controls and DIP layout, development-528 PIC |
| 5 | NBA Maximum Hangtime | Hangtime controls/DIPs, development-528 PIC |
| 6 | Rampage World Tour | three players, captured 465 PIC, 16 MHz CPU enable |

The hardware baseline retains the cabinet-proven UMK3 SRT/erase renderer and
the 256-entry Wolf command queue. Scaled sprite address advancement is now
pipelined through the existing pixel state, eliminating its timing waiver
without changing pixel cadence. The build also corrects the software-visible
completion cadence so a game's timeout pair cannot truncate a still-rendering
component.

This is a production image: no boot, queue, geometry, or other diagnostic
overlay is compiled in. Its RBF name intentionally differs from the earlier
`QDIAG` image so MiSTer creates a fresh settings entry with Test Switch
defaulting to Off.

The Video Timing menu uses MiSTer's encoded `OG` selector for status bit 16;
selecting PVM 59.9 Hz therefore drives the same bit consumed by the CRT
retimer.

The game profiles were checked against the original Midway sources and current
MAME implementation:

- Open Ice's original
  [PIC code](https://github.com/historicalsource/open-ice/blob/761bb8c92c2038c0f6317307db131e4d7e5df7c6/CODE/HHPIC.ASM#L299-L360)
  documents the 16-byte command/acknowledge protocol and accepts the development
  serial 528; its
  [DIP definitions](https://github.com/historicalsource/open-ice/blob/761bb8c92c2038c0f6317307db131e4d7e5df7c6/CODE/HHDIP.H#L12-L61)
  put the 2P/4P cabinet selector on bit 12 and Test on bit 15.
- Hangtime's original
  [security check](https://github.com/historicalsource/nba-hangtime/blob/7748fbae7bd695bc2316f48f08a3e2b848842850/SRC/DIAG.ASM#L609-L629)
  accepts 528 for both Hangtime and Maximum Hangtime.
- MAME's
  [Wolf Unit machine code](https://github.com/mamedev/mame/blob/c531ffa701750a5345a856ec205c6428057aa63a/src/mame/williams/midwunit_m.cpp#L190-L309),
  [controls and DIP definitions](https://github.com/mamedev/mame/blob/c531ffa701750a5345a856ec205c6428057aa63a/src/mame/williams/midwunit.cpp#L136-L613),
  and
  [DMA implementation](https://github.com/mamedev/mame/blob/c531ffa701750a5345a856ec205c6428057aa63a/src/mame/williams/midtunit_v.cpp#L438-L610)
  were used to cross-check security profiles, WWF's I/O shuffle, button wiring,
  DIP defaults, clipping, scaling, and source-address progression.

All seven MRAs use the unmodified MAME 0.280 parent-set ROMs. Their names,
socket order, gaps, and CRCs were checked against MAME's
[Wolf Unit parent-set declarations](https://github.com/mamedev/mame/blob/c531ffa701750a5345a856ec205c6428057aa63a/src/mame/williams/midwunit.cpp#L714-L1655).
In particular, Open Ice deliberately uses the stock revision-1.21 U54/U63
pair. The earlier cabinet-working `any-u64` pair differs by only 11 bytes
(version text plus security-bypass edits); the master core supplies the
accepted development-528 serial response itself, so those ROM patches are no
longer needed.

Each MRA replaces the generic core button names with the exact game controls
and default controller mapping. The OSD Sports Cabinet switch affects only
Open Ice, NBA Hangtime, and NBA Maximum Hangtime; it is ignored by the fixed
two-player and three-player profiles.

## Install

1. Copy `Arcade-WolfUnit-CRT-PVM-MOTARO.rbf` to `/media/fat/_Arcade/cores/`.
2. Copy the seven `.mra` files to `/media/fat/_Arcade/`.
3. Copy the seven files from `nvram/` to `/media/fat/config/nvram/`.
   Create `config/nvram` if it does not already exist.
4. Keep the matching MAME ROM ZIPs in `/media/fat/games/mame/`.

The supplied 49,152-byte NVRAM images start at full cabinet volume 255/255.
Each game's own adjustment record, one's-complement checksum, and WWF's
additional integrity byte were updated together; all seven full-volume images
retain `0xFF` after a clean MAME boot.
The original
[Open Ice sound code](https://github.com/historicalsource/open-ice/blob/761bb8c92c2038c0f6317307db131e4d7e5df7c6/CODE/HHSND.ASM#L1249-L1361)
and
[Hangtime sound code](https://github.com/historicalsource/nba-hangtime/blob/7748fbae7bd695bc2316f48f08a3e2b848842850/SRC/SOUNDS.ASM#L512-L579)
confirm that this is the game's CMOS-backed cabinet volume slider, not an FPGA
or PCM gain. The same files subsequently retain settings, audits, character
unlocks, and high scores through the MRA index-4 save bridge.

With Autosave enabled, a complete NVRAM upload is requested after CMOS has
been quiet for one second. This saves unlocks and high scores without requiring
the player to open the menu. Autosave also occurs immediately on either OSD
edge after CMOS has changed, so a volume change made while the menu is open is
saved when the menu closes. The OSD offers explicit Save NVRAM and Clear NVRAM
actions as well.

The optional MiSTer RTC battery is not involved in this save path; it keeps
wall-clock time only. Wolf CMOS data is persisted to the SD card in
`/media/fat/config/nvram/`.

## Build validation

The production Quartus build completed on 2026-07-28 from source commit
`574cbcb3923d0387cd762f3064d4758dc9e06d01`.

```
Arcade-WolfUnit-CRT-PVM-MOTARO.rbf
size:   4,127,832 bytes
sha256: aa76a64daafd920d7e57350462ccf3d5c27cabbd88ed8935fbe2b5537cb42400
```

The exact map command enabled:

```
WOLF_MASTER=1
CRT_RETIME=1
USE_DDR3_GFX=1
USE_DDR3_VRAM=1
```

No `DIAG_*`, synthetic DCS test, or dedicated-game macro was present. The
production build gate requires `WOLF_MASTER=1` and rejects those non-production
configurations for this package.

Quartus completed map, fit, all-corner TimeQuest, and assembly with zero
errors. Every reported setup, hold, recovery, removal, and minimum-pulse margin
was positive:

| Corner | Setup | Hold | Recovery | Removal | Min pulse |
| --- | ---: | ---: | ---: | ---: | ---: |
| Slow 1100 mV, 100 C | +0.232 ns | +0.237 ns | +3.893 ns | +0.779 ns | +1.122 ns |
| Slow 1100 mV, -40 C | +0.284 ns | +0.185 ns | +4.014 ns | +0.738 ns | +1.122 ns |
| Fast 1100 mV, 100 C | +3.295 ns | +0.131 ns | +4.962 ns | +0.403 ns | +1.122 ns |
| Fast 1100 mV, -40 C | +3.595 ns | +0.115 ns | +5.236 ns | +0.344 ns | +1.122 ns |

Fitter use was 33,065/41,910 ALMs (79%), 29,327 registers,
3,094,100/5,662,720 block-memory bits (55%), 406/553 M10K blocks (73%),
52/112 DSP blocks (46%), and 3/6 PLLs (50%).

The fitter RAM table confirms that the CRT framebuffer's 200x64 write-line
store and 200x48 display-line store are each implemented in two M10Ks, for
12,800 and 9,600 bits respectively. They are not flip-flop arrays.

The copy in this directory and the copy in `releases/` are byte-identical.
`quartus/verify_rbf.sh` reports `VERDICT: FRESH` against the successful fit and
assembler logs.

Regression coverage includes all seven control/DIP profiles, exact game boot
traces, PIC protocols, WWF I/O shuffle, full-image NVRAM save/restore,
checksum-valid full-volume seeds, 203 DMA cases,
scaled timeout/cadence behavior, signed startup-audio fading and exact full-gain
bypass, two-frame SRT liveness, real graphics-download RTL, and a paced
byte-exact 20 MiB graphics transfer.
