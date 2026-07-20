# NBA Hangtime L1.3 boot ledger on the shared Wolf RTL

Date: 2026-07-17

Scope: simulation/software-oracle work only.  This does not create a Hangtime
hardware build and does not replace the UMK3 DCS hardware gate.

## Program provenance

- Source checkout: `D:/deck/fpga/umk3/nba-hangtime`
- Program pair: `ROMS/7M_13L.U54` + `ROMS/7M_13L.U63`
- U54 SHA-1: `fc38d2440dd0712d7d5e2d2cca9635efd63a3d85`
- U63 SHA-1: `7cc127c7db7a68ea716914f7ddbbaf1356937f97`
- MAME 0.287 match: `nbahangt`, NBA Hangtime L1.3 (10/10/96)
- Reset vector from the interleaved image: `FF8B07B0`

The local checkout does not contain the Hangtime graphics, DCS, or U64 PIC
ROMs.  The MAME fixture therefore uses the exact L1.3 CPU pair and generated
zero-filled non-CPU regions.  Its main-CPU trace is authoritative through the
first PIC transaction only.  It is not a graphics or DCS oracle.

## Assembly-to-address anchors

The L1.3 binary matches `BACKUP/CODE113L` instruction-for-instruction at these
anchors:

- `init_prog`: reset entry at `FF8B07B0`; first debugger-recorded instruction
  at `FF8B07C0`.
- `MAIN.ASM:InitPIC`: `FF89F0E0`.
- First `PIC_COMMAND=0x10` write: instruction `FF89F1B0`.
- Second `PIC_COMMAND=0x10` write: instruction `FF89F340`.
- Second PIC-ready poll: `FF89F3A0..FF89F440`.
- `DIAG.ASM:RAMCHECK`: `FFAF8E00`.
- `DIAG.ASM:RAMLOOP`: `FFAF8E60`.
- `DIAG.ASM:RAC3` read/compare loop: `FFAF91A0..FFAF92B0`.
- RAM mismatch branch: `FFAF92C0`.
- RAMCHECK return: `FFAF9500`.

## Bounded MAME oracle

`nbahangt_l13_main_pc.ref` contains the first 8,000 debugger-recorded main-CPU
PCs.  The current shared TMS34010 + `wolf_memsys` RTL matches all 8,000 in
order, including both PIC command writes and the status-poll loop.  No opcode
or control-flow divergence occurs in that prefix.

## Game-specific Wolf profile

The generic Wolf plumbing is shared. Hangtime selects only the game contracts:

- Raw idle inputs: `{DSW,IN2,IN1,IN0} = 7F7D_FFFF_FFFF_FFFF`. This is the
  MAME default with Powerup Test off, 2-player cabinet, and CMOS coinage.
- PIC response: game-528 development profile, serial 123456, generated from
  MAME's first-generation serial-PIC encoding. Hangtime explicitly accepts
  528 and production number 459 (`CODE113L/DIAG.ASM:622-624`).
- Controls: four players, each with Turbo, Shoot/Block, Pass/Steal, Start, Coin.
- Program download: U54 low byte lane, U63 high byte lane (unchanged).
- Graphics download: the same 20 one-megabyte chip order and U114-U117 gap as
  UMK3 (unchanged interleaver).
- DCS download: dense U2|U3|U4|U5 four-megabyte stream (unchanged).

`wolf_pic`/`wolf_memsys`/`wolf_top` now accept a response-table parameter while
retaining the captured UMK3 table as the default. `Arcade-SmashTV.sv` selects
the Hangtime PIC/input/DIP profile only under `NBA_HANGTIME`.

## Superseded all-ones-DIP baseline

Probe: `tb_wolf_hangtime_boot.sv`

Result:

```text
retired instructions : 1,196,776
reset fetch seen      : yes
MAME PCs matched      : 8,000 / 8,000
illegal opcodes       : 0
PIC writes            : 2 (both 0x10)
DCS writes / reads    : 0 / 0
DMA triggers          : 0
RAMCHECK records      : 2 entered
RAMCHECK errors       : 0
```

RAMCHECK record 1 began at cycle 1,855,831 (`A14=FFB09910`) and completed.
Record 2 began at cycle 6,034,453 (`A14=FFB099A0`).  At the cycle limit it was
in the record-2 readback pass with:

```text
A8  = 0188D998  current address
A9  = 00007267  cells remaining
A11 = 00000010  interleave
A12 = 01880008  record start
A13 = 00008000  total cells
```

The apparent `FFAF91A0` loop was therefore not a hang.  It was the published
`RAMCHECK/RAC3` pseudo-random readback loop.  The RTL has completed the first
palette/color-RAM lane and part of the second without a compare failure. This
run intentionally drove `DSW=FFFF`, which requests the optional power-up test;
it is retained as a memory-field baseline but is no longer the normal boot
profile.

## Current normal-profile reach

Faithful 12,000,000-clock run, normal MAME DIP defaults:

```text
reset sequence        : power-on released; 0030 asserted; 0020 released
MAME PCs matched      : 8,000 / 8,000
illegal opcodes       : 0
PIC writes            : 39 (three InitPIC pairs + complete 16-byte read)
security result       : passed game-528 check
RAMCHECK records      : 0 (normal Powerup Test bypass)
DCS writes / reads    : 1 / 0
first DCS byte        : 00 (published diagnostic bypass)
DMA triggers          : 0
final PC              : FFAF06E0 (published 500,000-iteration settle loop)
```

This is a timing loop, not a wedge. The default probe leaves it intact.

An explicit `+FAST_SETTLE` simulation mode changes only that A1 delay counter
to 16. It does not skip the following CPU instructions or mailbox accesses.
The 8,000,000-clock accelerated control-flow run reached:

```text
cycle 3,705,983       : DCS reset asserted
cycle 3,766,010       : DCS reset released
cycle 3,826,043       : DCS write 00 (bypass diagnostics)
cycle 3,826,703       : DCS write 03
cycle 3,826,859       : DCS write E7 (track 999 revision request)
later                 : one DCS response read (stub returns measured revision 02)
cycle 6,429,096       : DCS write CA during later CMOS/audit progress
end                   : 852,851 retired; no illegal opcode; still advancing
```

The host-latch stub is meaningful for status/write/read/reset control flow only.
It is not an audio oracle. Exact Hangtime DCS execution needs the four standard
sound ROMs, which are not present locally.

## Fitted-clock correction

The fitted system clock is 80 MHz, not the wrapper's former 96 MHz assumption.
`wolf_dcs_board` now defaults to 80 MHz and uses a fractional phase accumulator
for an exact average 32 MHz ADSP enable cadence (2/5), plus `DAC_DIV=2560` for
31,250 Hz. The focused wrapper regression proves:

```text
ADSP enables in 80 clocks     : 32
DAC slots in 5,120 clocks     : 2
mailbox/reset/FIFO checks     : PASS
```

The corrected cadence is now included in the isolated Q256 Hangtime fit below.

## Isolated Q256 hardware build

The accepted hardware build was made from a byte-matched snapshot of the
authoritative UMK3 `SPRITE_Q256` source under:

```text
nbahangt_build/project
```

That project owns its own `build_syn`, `db`, `incremental_db`, and
`output_files/nbahangt` trees. It does not reuse or overwrite UMK3's
`output_files/q256` database. The exact map command records:

```text
NBA_HANGTIME=1
USE_DDR3_GFX=1
USE_DDR3_VRAM=1
```

The isolated map proves that `normal_q_mem` is a 256 x 187-bit M10K RAM. The
focused queue regression issues 280 commands, reaches both pointer value 255
and the 255-to-0 wrap, and reproduces all 280 setups with zero mismatch. The
30-cycle DDR-latency attract replay retains all 198 blits, emits the exact
150,546-write framebuffer hash `0bc2983e86e3a0ea`, and finishes 95,624 clocks
before the physical frame deadline.

Seed 4 completed map, fit, all-corner TimeQuest, and assembly with zero errors:

```text
map estimate             : 29,798 ALMs
fitted ALMs              : 29,744 / 41,910 (71%)
fitted ALM headroom      : 12,166
registers                : 27,967
block memory bits        : 3,153,521 / 5,662,720 (56%)
RAM blocks               : 411 / 553 (74%)
DSP blocks               : 49 / 112 (44%)
worst all-corner setup   : +0.527 ns
worst all-corner hold    : +0.055 ns
```

Accepted release pair:

```text
releases/Arcade-NBAHangtime.rbf
SHA256 1F558591EA3F83E984F1A9EED746F49B95FD0BF77B98B350F936E9F40AE9D504

releases/Arcade-NBAHangtime.mra
SHA256 85E447EC986F49DB10E138A8844A01C2ACAFD7D9BD1CF76EF91279AB2740CC18
```

This proves synthesis, capacity, timing, and assembly. It is not cabinet proof
of Hangtime graphics or audio because the required real graphics/DCS payload
is not locally available for pre-release simulation.

## ROM manifest

`mra/NBA Hangtime (L1.3).mra` contains 26 MAME-verified filenames/CRCs: two
program, twenty graphics, and four DCS parts. It names the accepted
`Arcade-NBAHangtime` RBF. No ROM data is distributed by this project; a valid
user-supplied `nbahangt.zip` is required.

## Current boundary and next useful work

The CPU, normal DIP path, PIC security decode, DCS reset polarity, DCS host
mailbox, Q256 synthesis, fit, timing, and assembly gates are complete. No DMA
trigger has occurred in the bounded program-only run. The next evidence should
be one of:

1. Supply the standard Hangtime DCS ROMs and run the real ADSP path through the
   `03,E7` revision response at the corrected 80 MHz cadence.
2. Supply the standard Hangtime graphics ROMs and run the existing full
   20-chip download/interleave/readback gate, then stop on first DMA trigger.
3. Extend the accelerated CPU run to the first DMA command and compare the
   register write sequence with a complete-ROM MAME trace.
4. Load the accepted RBF/MRA with a valid `nbahangt.zip` and use the cabinet to
   establish first video, input, and DCS-audio behavior.

Do not replace or rebuild the confirmed UMK3 `SPRITE_Q256` release as part of
Hangtime validation. Its project database and output directory remain separate.
