# Wolf Sprite Blit Ledger

`sprite_ledger.py` turns one `CANDIDATE` frame from the MAME DMA capture into
deterministic JSON Lines: one self-contained record per blit, in draw order.
It imports the existing `sim/wolf_dma_model.py` oracle but does not modify RTL,
testbenches, traces, or the oracle.

From the repository root:

```text
python sim/sprite_ledger/sprite_ledger.py --self-check
python sim/sprite_ledger/sprite_ledger.py sim/traces/umk3_peak_bio_regs.txt --list
python sim/sprite_ledger/sprite_ledger.py sim/traces/umk3_peak_bio_regs.txt \
  --rank 4 --output bio-rank4.jsonl
```

Each record contains:

- `ordinal`, `capture_index`, and `order_fraction` for draw-order/heat-map use.
- All 18 logical DMA registers as unsigned 16-bit integers.
- Decoded command mode, BPP, flips, scaling, skip mode, clip values, and source
  bit offset.
- MAME portable-`EXTRACTGEN` call count, byte-read count, unique byte count,
  byte-address range, and out-of-range count.
- Ordered framebuffer-write count, actual framebuffer bbox, first/last write,
  per-blit FNV64, and cumulative frame-prefix FNV64.
- Controlled counterfactual counts for X/Y clipping, pixel-operation skips,
  compressed-row skips, and `LRSKIP` removal.

The FNV token is exactly the release-test token:
`{framebuffer_address[18:0], framebuffer_data[15:0]}`. The per-blit hash starts
at FNV-1a offset `0xCBF29CE484222325`; the frame-prefix hash starts there once
and continues across blits. A MAME/RTL comparison can therefore find the first
divergent ordinal without retaining every framebuffer write.

## Scope and limitations

- Source counts describe semantic MAME `EXTRACTGEN` reads. The optimized RTL
  has a two-byte cache and can issue fewer physical DDR requests; compare the
  source address span or semantic extract count unless the RTL ledger labels
  physical bus traffic separately.
- The destination bbox is the actual linear framebuffer result decoded as
  `x=address&511`, `y=address>>9`. Wolf permits a 10-bit walker X coordinate,
  so X values 512-1023 intentionally spill into later linear framebuffer rows.
- Skip and clip counts are derived by rerunning the same command with one
  controlled condition removed. They are exact for the golden model, but the
  compressed-row and `LRSKIP` deltas are ordered counterfactuals rather than
  independent attribution when both mechanisms are active.
- The ledger proves command/pixel behavior for a captured frame. It does not
  include RTL cycle timing, DDR wait states, queue occupancy, or final screen
  ownership; those belong in the matching RTL-side ledger.
