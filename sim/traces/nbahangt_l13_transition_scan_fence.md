# NBA Hangtime L1.3 transition / hidden-page publication proof

## What this proves

The purple basketball transition is a normal ten-command Wolf DMA sequence,
not a malformed ROM or an overloaded frame. MAME, original Midway assembly, and
the RTL replay agree on the command order and on every visible destination
write. A separate test then reproduces the cabinet-style failure: a cold scan
can observe an old hidden-page value after the bridge has accepted a write but
before DDR publishes it. The exact readback fence prevents that stale page from
being exposed.

## Assembly and MAME order

Original `NDSP1.ASM` `DISPLAY` draws BAKLST and OBJLST by calling
`dma_objlst2d`. Each object queues CTRL/SAG/SIZE/PAL/XY; `dma_irq` drains the
six-longword entry with COMMAND last. The first real purple transition capture
therefore produces these source slices, in order:

| SAG | Size | Palette |
|---:|---:|---:|
| 05D40857 | 100x123 | 0A0A |
| 05D14497 | 76x123 | 0808 |
| 05CED3F7 | 76x123 | 0606 |
| 05CC73F7 | 76x123 | 0404 |
| 05C8D817 | 76x123 | 0101 |
| 05D268B7 | 100x131 | 0909 |
| 05CFF817 | 80x131 | 0707 |
| 05CD9817 | 76x131 | 0505 |
| 05CB3817 | 76x131 | 0303 |
| 05C9FC37 | 76x131 | 0202 |

MAME costs the ten commands at 103,140 geometric pixels / 4.228740 ms, about
23% of one 54.5 Hz frame. The exact ordered visible-write oracle contains
102,254 writes and has FNV64 `AB53B17F4D92E29A`.

## RTL result

With the real Hangtime graphics image, the RTL executes exactly ten blits and
102,254 visible writes with the same FNV64. It completes in 550,908 clocks,
leaving 911,432 clocks of physical-frame margin.

The delayed-DDR test holds physical publication back for 3,000 clocks:

- legacy 2,047-clock timer: reads stale `0000` at final address `3FA82`
  instead of expected `020A`;
- exact readback fence: final-tail check passes;
- exact readback fence, complete hidden page: 115,824 visible reads, zero
  errors across rows 256..511 and columns 0..455.

The fence is page-wide, not sprite-specific. The purple wipe, two static intro
screens, Best Overall Player, Hangtime splash, player-select animation,
gameplay characters, and backgrounds all occupy the same two alternating
256-row display regions. Cabinet validation must therefore observe the whole
sequence; a single correct sprite or frame is not sufficient.

## Reproducible artifacts

- `sim/build/nbahangt_transition_replay.txt`
  SHA256 `58FBF5D3E58CDED74FC60907D28D910282DBBF546F4ACF3DCDEAE3D5BB21EE4`
- `sim/build/nbahangt_transition_mame_writes.txt`
  SHA256 `31520377795C41007793584234B3FFBFC770E14925C7C60164F3241440CF98AA`
- `sim/build/nbahangt_transition_expected_vram.hex`
  SHA256 `A6C24C9E2AFA9D03328D52F18D0344C53D5097EE42581349475E31D800DB1CAC`
- CPU predictive reports:
  `sim/build/nbahangt_predictive_unique_pcs.tsv` and
  `sim/build/nbahangt_predictive_illegal.tsv` (header only after P0025/P0026).
