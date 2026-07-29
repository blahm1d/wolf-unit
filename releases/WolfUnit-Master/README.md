# Midway Wolf Unit master core

This package uses one FPGA core:

- `Arcade-WolfUnit-CRT-Adjust.rbf`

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

The cabinet-unstable 59.9 Hz full-frame retimer has been removed. Video stays
at Wolf's native 506x289 raster: 8 MHz / 506 / 289 = 54.707 Hz. The optional
core-side CRT Adjust menu resizes and repositions the picture with a line
buffer while preserving native refresh. Wolf's first-silicon-safe menu exposes
H-Size `0..-8`, H-Position `-4..+48`, and V-Shift `-13..+15`; the bounds are
regression-proven against Wolf's five-pixel horizontal and fifteen-line
vertical front porches so sync never enters live video. Leave it Off for the
direct native stream. The implementation follows
[MiSTer CRT Adjust](https://github.com/rmonic79/MiSTer-CRT-Adjust), resets its
read-rate generator from `hs_ref_out`, and does not modify MiSTer's `sys/`
framework.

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

1. Copy `Arcade-WolfUnit-CRT-Adjust.rbf` to `/media/fat/_Arcade/cores/`.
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
saved when the menu closes. Periodic cabinet writes that merely rewrite the
same bytes no longer mark the image dirty, preventing the OSD from repeatedly
cycling through `Saving` for identical data. The OSD also offers explicit Save
NVRAM and Clear NVRAM actions.

The optional MiSTer RTC battery is not involved in this save path; it keeps
wall-clock time only. Wolf CMOS data is persisted to the SD card in
`/media/fat/config/nvram/`.

## Build validation

The replacement production configuration is:

```
WOLF_MASTER=1
CRT_ADJUST=1
USE_DDR3_GFX=1
USE_DDR3_VRAM=1
```

`CRT_RETIME`, every `DIAG_*` mode, the synthetic DCS test, and dedicated-game
macros are rejected by the production build gate. The final source commit,
RBF size/hash, all-corner timing margins, and fitter use are recorded after the
queued Quartus build completes.

Regression coverage includes all seven control/DIP profiles, exact game boot
traces, PIC protocols, WWF I/O shuffle, full-image NVRAM save/restore,
checksum-valid full-volume seeds, 203 DMA cases,
scaled timeout/cadence behavior, real-ROM silent-boot measurement, final-pin
signed-zero startup guarding and exact full-gain bypass, two-frame SRT
liveness, real graphics-download RTL, and a paced byte-exact 20 MiB graphics
transfer.
