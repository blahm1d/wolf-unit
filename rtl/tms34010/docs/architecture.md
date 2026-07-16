# Architecture

> Status: **scaffold**. Nothing in the RTL/ directory is implemented yet beyond
> a top-level skeleton. This file is the design intent. Each section is marked
> with implementation status. As modules land, the corresponding section is
> expanded with concrete signal lists, FSM tables, and timing diagrams.

## Specification source

Primary reference: `third_party/TMS34010_Info` (submodule, pinned commit).

Authoritative documents inside the submodule:

- `docs/ti-official/1988_TI_TMS34010_Users_Guide.pdf` — architecture and ISA
  reference. **Treat this as the spec** when documentation conflicts.
- `docs/datasheets/SPVS002C_TMS34010_Graphics_System_Processor_199106_altscan.pdf`
  — electrical and pin-level spec; useful for memory cycle timing and host
  interface signaling.
- `docs/ti-official/1986_SPVU001_TMS34010_Users_Guide_first_edition.pdf` —
  earlier edition; useful for cross-checking ambiguities.
- `docs/ti-official/TMS34061_Users_Guide.pdf` — VRAM/CRTC companion; informs
  the video/display subsystem boundary.
- `emulation/mame/UPSTREAM.md` — pointer to MAME's `tms34010` core for
  behavioral cross-checks **only**. Software emulator structure is not copied
  into RTL.

Every implementation decision must cite a section/page/file from the
submodule. If it cannot, the assumption goes into `docs/assumptions.md` with
a `TODO/spec-uncertain` marker.

## Top-level block diagram (planned)

```
                              tms34010_core
        ┌──────────────────────────────────────────────────────┐
        │                                                      │
clk ───▶│  ┌─────────┐    ┌──────────┐    ┌─────────┐          │
rst ───▶│  │  PC     │───▶│  Fetch   │───▶│ Decode  │          │
        │  └─────────┘    └──────────┘    └────┬────┘          │
        │       ▲                              │               │
        │       │                              ▼               │
        │  ┌────┴────┐    ┌──────────┐    ┌─────────┐          │
        │  │  Flags  │◀───│  ALU /   │◀───│ Control │          │
        │  │   (ST)  │    │ Shifter  │    │  FSM    │          │
        │  └─────────┘    └──────────┘    └────┬────┘          │
        │                       ▲              │               │
        │                       │              ▼               │
        │                  ┌────┴────┐    ┌─────────┐          │
        │                  │ Regfile │◀──▶│ Mem IF  │──┐       │
        │                  │ (A,B,SP)│    └─────────┘  │       │
        │                  └─────────┘                 │       │
        └─────────────────────────────────────────────│───────┘
                                                       │
                            ┌──────────────────────────┴────┐
                            │   bus_arbiter / cache /        │
                            │   pixel_addr / pixblt / line   │
                            │   host_if / video_timing       │
                            └────────────────────────────────┘
```

Solid blocks belong to Phase 1–2. Dashed (lower) blocks are Phase 3–9.

## Test substrate

For tests beyond pure FSM-state checks, a behavioral memory model under
`sim/models/sim_memory_model.sv` provides a request/ack-handshake-compliant
16-bit-word store with one-cycle ack latency. The model is **not RTL** —
it exists only to drive the core's memory interface with predictable
content in simulation. It is replaced by `rtl/memory/tms34010_mem_if.sv`
plus an external Cyclone V BRAM/SDRAM controller in Phase 6.

## Module map (planned)

| Path                                    | Phase | Status      | Notes |
|-----------------------------------------|-------|-------------|-------|
| `rtl/tms34010_pkg.sv`                   | 0     | **landed (skeleton)** | widths, basic typedefs; expanded each phase |
| `rtl/core/tms34010_core.sv`             | 0–1   | **landed (skeleton)** | top-level wrapper; FSM scaffold; mem-IF stub |
| `rtl/core/tms34010_pc.sv`               | 1     | **landed**  | bit-addressed PC: reset/load/advance, advance amount in bits |
| `rtl/core/tms34010_regfile.sv`          | 2     | **landed**  | A0–A14, B0–B14, shared SP (A15/B15 alias); 2R/1W; async read |
| `rtl/core/tms34010_alu.sv`              | 2     | **landed**  | combinational ADD/ADDC/SUB/SUBB/CMP/AND/ANDN/OR/XOR/NOT/NEG/PASS_A/PASS_B + N/C/Z/V flags |
| `rtl/core/tms34010_shifter.sv`          | 2     | **landed**  | 32-bit barrel shifter: SLL/SLA/SRL/SRA/RL/RR + N/C/Z flags |
| `rtl/core/tms34010_status_reg.sv`       | 2     | **landed**  | 32-bit ST: selective N/C/Z/V update vs full POPST-style write; named flag outputs |
| `rtl/core/tms34010_decode.sv`           | 3     | **MOVI IW landed** | combinational decoder; recognizes MOVI IW (encoding A0012). Other encodings route to ILLEGAL. |
| `rtl/core/tms34010_control.sv`          | 3     | merged into core.sv (revisit if it gets large) | top-level control FSM |
| `rtl/memory/tms34010_mem_if.sv`         | 1, 6  | not started | request/valid memory interface |
| `rtl/memory/tms34010_cache.sv`          | 6     | not started | optional instruction cache |
| `rtl/memory/tms34010_bus_arbiter.sv`    | 6     | not started | core vs. graphics vs. host arbitration |
| `rtl/graphics/tms34010_pixel_addr.sv`   | 5, 7  | not started | bit-addressed pixel address generator |
| `rtl/graphics/tms34010_pixblt.sv`       | 7     | not started | block transfer FSM |
| `rtl/graphics/tms34010_window.sv`       | 7     | not started | window clip / hit-test |
| `rtl/graphics/tms34010_plane_mask.sv`   | 7     | not started | plane mask + transparency |
| `rtl/graphics/tms34010_line_draw.sv`    | 7     | not started | Bresenham line FSM |
| `rtl/host/tms34010_host_if.sv`          | 6     | not started | HSTCTL / HSTDATA / HSTADRH/L |
| `rtl/io/tms34010_io_regs.sv`            | 6     | **landed + wired** | 32×16-bit memory-mapped I/O register file (1988 UG Fig 6-1); plain R/W storage, I/O-space decode + index. Instantiated inside the core (Task 0082): I/O-space accesses are serviced on-chip — external write gated off, read data muxed/latched in. Side-effect/read-only register behaviors deferred (A0028). |
| `rtl/video/tms34010_video.sv`           | 9     | **landed (standalone)** | HSYNC/VSYNC/blanking generator: free-running HCOUNT/VCOUNT off VCLK, wraps at HTOTAL/VTOTAL, sync/blank window compares, DPYINT scan-line strobe. Not yet wired to the I/O register timing values or a pixel clock (Task 0097). |
| `rtl/video/tms34010_refresh.sv`         | 9     | **landed (standalone)** | DRAM-refresh address generator: prescaler off CONTROL.RR (every 32/64 clocks, or disabled), 8-bit REFCNT row counter, one-clock refresh strobe (Task 0099). Not yet wired to the memory arbiter. |
| `rtl/fpga/bram_1r1w.sv`                 | 1     | not started | Cyclone V BRAM wrapper, 1R1W, sync read |
| `rtl/fpga/bram_rom.sv`                  | 1     | not started | sync-read ROM wrapper |

Every module listed will be added as part of its phase's task series. None
are stubbed silently — if decoded but unimplemented, decode raises an
illegal-opcode trap (Phase 3 onward).

## Datapath strategy (planned, Phase 1–2)

- **Width**: TMS34010 is a 32-bit architecture with a 16-bit external
  multiplexed bus. Internally, ALU is 32 bits; external bus is 16 bits and
  cycles are multi-phase. The exact phasing comes from the 1988 User's
  Guide chapter on bus cycles — captured in `docs/timing_notes.md` once
  Phase 6 starts.
- **Pipelining**: initial implementation is multi-cycle FSM, not pipelined.
  This keeps the first ISA implementation reviewable. Pipelining is a
  Phase 10 candidate.
- **Bit-addressed PC**: the TMS34010 PC addresses bits, not bytes or words.
  This is the central architectural quirk. Address handling is captured in
  `docs/memory_map.md`.

## Control structure (planned)

Top-level FSM (Phase 1 skeleton, expanded in Phase 3):

```
CORE_RESET  ──▶ CORE_FETCH
CORE_FETCH  ──▶ CORE_DECODE         (when mem returns instruction word)
CORE_DECODE ──▶ CORE_EXECUTE
CORE_EXECUTE──▶ CORE_MEMORY         (if instruction touches memory)
            └─▶ CORE_WRITEBACK      (otherwise)
CORE_MEMORY ──▶ CORE_WRITEBACK
CORE_WRITEBACK ─▶ CORE_FETCH
```

Multi-cycle graphics operations are sub-FSMs invoked from `CORE_EXECUTE`
and return to `CORE_WRITEBACK` only when done.

**Maskable-interrupt entry** (Task 0100): `tms34010_int_ctrl` is instantiated
in the core; `int_req` (ST.IE=1 and an enabled INTPEND bit set, via the
INTENB/INTPEND taps on `tms34010_io_regs`) is sampled at `CORE_FETCH`. If
asserted, the core does not fetch — it runs a four-state entry sequence:

```
CORE_FETCH (int_req) ─▶ CORE_INT_PUSH_PC  (mem[SP-32] ← PC)
                     ─▶ CORE_INT_PUSH_ST  (mem[SP-64] ← ST)
                     ─▶ CORE_INT_VECTOR   (PC ← mem[vector])
                     ─▶ CORE_INT_DONE     (SP -= 64; ST ← 0x10) ─▶ CORE_FETCH
```

The push order (PC high, ST low) matches RETI's pop, so interrupt+RETI
round-trips. On entry ST is reset to 0x00000010 (IE=0, FE0=0/FS0=16, FE1=0/
FS1=0, flags=0), identical to TRAP — per 1988 UG §8.4 (page 8-5) and MAME
`RESET_ST()`. The full pre-interrupt ST is saved on the stack and restored by
RETI. (This corrects the former A0030 "clear only ST.IE" behavior; see
docs/assumptions.md A0030 for the differential-debugger evidence.)

**NMI** (Task 0103): a nonmaskable interrupt (host sets HSTCTLH.NMI) is sampled
at the same `CORE_FETCH` boundary with priority over maskable requests and
*ignores* ST.IE. It vectors through trap 8 (0xFFFFFEE0). HSTCTLH.NMIM picks the
mode: NMIM=0 takes the full push path above; NMIM=1 jumps straight to
`CORE_INT_VECTOR` (no push, SP/ST untouched). The device auto-clears
HSTCTLH.NMI on entry (a one-cycle `nmi_clear` into `tms34010_io_regs`,
asserted at `CORE_INT_DONE`) — mandatory, since a non-maskable request would
otherwise re-fire every cycle.

## Memory interface (planned)

A single `request/valid/ready` interface from the core to the external
bus. The on-chip bus arbiter (Phase 6) multiplexes core fetch, core data,
graphics engine, host interface, and video refresh into the same external
bus, in priority order matching the User's Guide.

| Signal     | Dir   | Width | Purpose                                |
|------------|-------|-------|----------------------------------------|
| `mem_req`  | out   | 1     | core asserts on a new request          |
| `mem_we`   | out   | 1     | write enable                           |
| `mem_addr` | out   | 32    | bit address (low bits = bit-offset)    |
| `mem_size` | out   | 6     | field size in bits (1–32)              |
| `mem_wdata`| out   | 32    | write data                             |
| `mem_rdata`| in    | 32    | read data, aligned to field            |
| `mem_ack`  | in    | 1     | one-cycle pulse: data valid / write done |

Concrete signal list is provisional. Updated when `rtl/memory/tms34010_mem_if.sv`
lands in Phase 1.

## Graphics subsystem (planned, Phase 7)

Hardware datapath, not software loop. Each high-level operation (PIXBLT,
FILL, LINE) is its own FSM with explicit:

- pixel-address generator (bit-addressed)
- plane mask + transparency stage
- window-clip stage
- memory-request issuer

Throughput and latency targets are captured in `docs/timing_notes.md`
when the modules land.

## Host interface (planned, Phase 6)

The TMS34010 exposes HSTCTL, HSTDATA, HSTADRH/L registers to a host CPU
for control and shared-memory access. Initial implementation is a
synchronous slave port; signal-level pin-compat with the original device
is **not** a goal — the project is an FPGA core, not a drop-in replacement.

## Video / display (planned, Phase 9)

Video timing is a separate FSM driven by VTIM/HTIM-class registers.
Initial target is producing HSYNC/VSYNC/BLANK + pixel-clock at standard
arcade resolutions. VRAM shift-register cycles (the original device's
TMS34061-style serial output) are reproduced functionally; the exact
DRAM/VRAM electrical interface is not.

## Clock / reset strategy

- Single core clock (`clk`). All sequential logic is positive-edge.
- Active-high synchronous reset (`rst`). Reset state is documented per
  module.
- Any clock-domain crossings (host interface, video output) are wrapped
  in a clearly-named CDC module and flagged in `docs/timing_notes.md`.

## FPGA resource strategy

- All architecturally-sized memories use the `rtl/fpga/bram_*.sv` wrappers
  so the BRAM inference style is in one place and easy to retarget.
- Avoid wide muxes where a small FSM can sequence the choice across
  cycles instead.
- No vendor-locked primitives in core RTL. Cyclone V-specific primitives
  live only under `rtl/fpga/` and are wrapped.

## What is NOT implemented yet

Everything below the FSM scaffold. The current skeleton elaborates and
clears reset; it does not fetch real instructions, has no register file
content, and the memory interface is a stub. This is intentional and
tracked in `tasks.md`.
