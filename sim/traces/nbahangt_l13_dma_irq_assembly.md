# NBA Hangtime L1.3 DMA IRQ assembly oracle

This ledger closes the assembly gap left by the bounded boot trace. It uses the
complete, verified `nbahangt.zip`, MAME's TMS34010 execution state, the original
`CODE113L/NDSP1.ASM` source, and the real RTL CPU plus `wolf_memsys`.

## Source contract

`CODE113L/NDSP1.ASM:151-176` defines `dma_irq` at `FF800000`:

- `B12` points just past the DMA register block.
- `B13` is the queued-cell count minus one, or negative when empty.
- `B14` points just past the next six-long queue cell.
- Six `move -*b14,-*b12,L` operations submit SCALE, palette/color,
  width/height, X/Y, mirrored source, and mirrored LRSKIP/COMMAND.
- `or b8,b12` selects the `01A80000` mirror for the final two longs.
- The empty path disables X1, sets `B13=-1`, and executes `RETI`.

`CODE113L/UTIL.ASM:1787-1814` independently confirms that software polls
`DMACTRL` bit 15 and waits for both the software queue and final DMA to finish.

## MAME capture

`sim/capture_nbahangt_dma_irq_seed.lua` breaks on the real handler entry,
dumps all architectural registers and 1 MiB main RAM, and records ROM fetches
and DMA accesses. First-entry state:

```text
PC=FF800000  ST=00000010  SP=01001C20
B12=01A000C0 B13=00000000 B14=0105D3E0
```

The first queue cell generates these six CPU long writes:

```text
PC        address    data
FF800010  01A000A0   01000100
FF800020  01A00080   00000A0A
FF800030  01A00060   007B0064
FF800040  01A00040   01000164
FF800060  01A80020   05D40857
FF800070  01A80000   80020000
```

MAME then reaches the handler's return target with:

```text
PC=FF801CF0  ST=60000030  SP=01001C60
B12=01A000C0 B13=FFFFFFFF B14=0105D320
```

Capture hashes:

- `irq_seed_regs.txt`: `C6F747342769918BB96FE1DDC0A50AF1962D75530078F4FC3886F7E491E14337`
- `irq_seed_ram.hex`: `5C28984CCDDB34D1A889E45EDCF146EABC8C76EF09546A9FC9CFCBDF6CC9D715`
- `irq_full_state.txt`: `A7A57230B91B0B42E236967E9A671615C52804CB867CE2AE7E50DAA110C90B8C`
- `irq_dma_bus.txt`: `73C0E42BAD9228B87ABCBA6B7BDDA0B8A0A7FB32D2EA759FD42887CD2167B88E`

## RTL assembly replay

`sim/tb_wolf_hangtime_irq_replay.sv` loads the captured RAM, stack, DMA
registers, A/B registers, ST, and SP, redirects the reset vector to
`FF800000`, and then lets the real `tms34010_core` execute the real Hangtime
ROM through the real `wolf_memsys` and `wolf_dma`.

The replay checks:

- all six 32-bit transactions, addresses, data, and order;
- 15 like-for-like MAME/RTL instruction-fetch states with zero state mismatch;
- MAME's `FF8000D0`/`FF8000E0` extension reads are correctly treated as
  coalesced into the RTL's `FF8000C0` instruction fetch, not as missing code;
- the complete post-`RETI` `ST`, `SP`, `B12`, `B13`, and `B14` state;
- X1 disabled on the empty-queue path;
- the final COMMAND/SAG/XY/WH register image; and
- real DMA busy asserted by COMMAND `8002`.

Result:

```text
RESULT PASS: real Hangtime assembly dma_irq matched MAME calls/state/order through RETI
```

Replay log SHA256:
`EF7A5DAABA04580458076CB77A5938C697B3CD3355B00B2260D661E3F5E6EC18`

This proves the first Hangtime graphics dispatch at the assembly, CPU,
register-decode, and DMA-start boundaries. It does not prove that a physical
MiSTer run reaches that handler or that completed framebuffer writes become
visible to DDR3 scanout; `Arcade-NBAHangtime_DIAG_GFX` is the cabinet gate for
those remaining boundaries.

