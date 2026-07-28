# HANDOFF — Wolf unit + CRT retimer, 2026-07-27/28

For an agent picking this up cold. Read the **DO NOT REPEAT** section before touching anything.

---

## 1. WHAT IS DONE AND CONFIRMED ON HARDWARE

**The Open Ice "black ice" is FIXED and cab-confirmed.** Commit `7d2d6b8` in the golden tree.

Root cause: `midtunit_v.cpp:454` declares `uint32_t o = offset;` **inside** the height loop, so
the source bit pointer reloads from the row base every row — how far the previous row *drew* is
irrelevant to where the next row *reads*. wolf_dma's `bpp==8` fast source look-ahead carried an
address across that boundary (`fast_src_carry_r` cleared only on `kill_enter_w`/`src_ack`, never on
a row transition). It only bites when a row ends EARLY: the rink is w=860 endskip=460, so 400 of
860 pixels draw and the carry landed 460 pixels short. Rink-only because the look-ahead is bpp==8
gated and **the rink is the only 8-bpp blit in the game** — which is why one object vanished while
every 4-bpp sprite drew perfectly.

Fix: clear `fast_src_carry_r` + `fast_src_prefetch_ready_r` on `state_n == S_ROWPREP`.

**Shipped images** (both predate the palram work, unaffected by it):
```
Arcade-WolfUnit.rbf          sha256 744620acb01e26842d067f7b82c37c4b3ee0207486c9a222477f63818cc444d9
Arcade-OpenIce-RC4-20260727  sha256 5243e7a884d562f1a88fd10ab6a1659523bf17aaac9766fb80ec2a77ff07ee03
```
Published (source only, no ROM data): https://github.com/blahm1d/wolf-unit

---

## 2. TREES

| path | what |
|---|---|
| `umk3/wolf-game-profiles` | **golden**, tag `wolf-golden-20260727`. Pure Wolf core, no CRT work. |
| `wolf-crt` | fork for the CRT retimer. `origin` = golden, tag visible. |

Golden is a **git worktree of `Arcade-UMK3_MiSTer`** — it shares an object store with 7 other
branches. That is why the GitHub publish used a fresh single-commit repo, not a push.

---

## 3. THE METHOD THAT ACTUALLY WORKED

Reusable, and it is what closed the ice after four failed hypotheses:

1. **Measure the game's REAL register values out of MAME.** Do not invent parameters.
   `sim/run_openice_rink_lrskip.sh`, `sim/run_wolf_dma_regime.sh`.
2. **Build controls that isolate the ingredients.** Same geometry at 4 bpp PASSES; same width at
   endskip=0 PASSES ⇒ the defect needs `bpp==8` AND `endskip!=0` together.
3. **Root-cause by EXPERIMENT before writing a fix.** Disabling the look-ahead made both failing
   cases pass — that located it instead of patching a plausible-looking line.
4. **Establish WHICH SIDE IS WRONG before patching.** RTL and the independent Python model both
   advance the row by the full width and agree, confirmed against production MAME `:568-581`.
5. **Mutation-test.** Revert ⇒ rink case fails, 4-bpp control still passes.

**Coverage lesson that outlives the bug:** the golden cross-diff had 113 hand-authored cases
covering **6 of the 87 blitter regimes the seven ROMs actually issue** — 91.8% of real blit volume
was never diffed. Fixed by deriving cases from the ROMs' own DMA register writes:
`sim/run_wolf_dma_regime.sh` + `sim/gen_regime_cases.py`. Coverage 8.2% → 94.3%, matrix 203/203.

---

## 4. CRT RETIMER — STATE

Goal: a PVM-friendly fixed output rate **without altering core timing** (Wolf is ~54.7 Hz; a PVM
will not lock to it). Retuning the PLL would change game speed, blitter budgets and audio cadence —
do not do that.

| module | state |
|---|---|
| `rtl/video/crt_retime.sv` | integer scale / crop / nudge; gates green, mutation-tested |
| `rtl/video/crt_fb_ddr.sv` | DDR3 frame store; round-trip gate green |
| `rtl/sdram/wolf_ddr3_arb3.sv` | 3-way composition; gated, mutation-tested (**built but NOT used** — wolf_top uses a 4th nested `wolf_ddr3_arb` instead, matching the file's existing idiom) |
| top-level integration | **NOT DONE** — `crt_retime` is not yet in the video path |

**Why DDR3 and not on-chip — this is the load-bearing measurement:**
```
400x254 12bpp double buffered = 2,438,400 bits = 239 M10K blocks
core already uses 414 of 553  ->  139 free        IMPOSSIBLE
DDR3 + 2 line buffers = 12,800 bits = 2 blocks    100x less
```
Vertical scaling costs **no extra DDR3 traffic** — a source line is fetched once and replayed from
the line buffer.

**Priority: VRAM > GFX > CRT framebuffer.** Counter-intuitive but correct: the framebuffer has the
MOST slack (~63 µs per line, and it stages a whole line before asking for the bus), VRAM has a
per-scanline deadline, and starving GFX stalls the blitter. **Slack ordering IS priority ordering.**

**Geometry is integer replication ONLY.** No interpolator, ever — the point of a CRT is a crisp
1:1 or exact N:N pixel. If the source does not fit, CROP and let the user aim. `tb_crt_geometry`
asserts every drawn pixel is a VERBATIM source pixel (marker byte survives), so a future blend
fails the gate.

**PVM arithmetic you will need:**
```
15.734 kHz / 59.94 Hz = 262.5 total lines
254 active ->  8.5 lines blanking   NOT ENOUGH (retrace needs ~15-20)
240 active -> 22.5 lines blanking   OK
254 active at 59.94 Hz needs 17.32 kHz H -> outside a 15 kHz PVM
```
So 59.94 Hz + 15.7 kHz + 254 active cannot coexist. Either crop to 240, or accept ~57 Hz. The
owner has said 54 Hz is not PVM-compatible.

---

## 5. OPEN / UNRESOLVED

- **DCS "blip" on the cabinet, all seven titles.** NOT closed. The de-click fix (`d3e2909`) is real
  and measured against REAL firmware (the envelope advanced on every DAC slot, so it expired
  during the silent boot), but it is **NOT GATED** and its signature is a *click* while the owner
  describes a *blip*. Do not claim it.
- **Motaro / MK3 glitches, UI vanishing.** Suspected bandwidth. MK3 is the heaviest measured title
  (111 blits/frame vs Open Ice 54). `dbg_q_overflow` and `dbg_q_highwater` EXIST in `wolf_dma` but
  are plumbed only to `wolf_memsys` — **not to any overlay**, so the core detects queue overflow and
  cannot tell you. ~10 lines to surface them. NARC's parallel: `MPROC.ASM:188-191 GETPRC` returns
  A0=0 silently on process-pool exhaustion, so slow blits drain the pool and the last-allocated
  objects (the UI) vanish.
- **`wolf_mem.sv` `pal`** still carries `no_rw_check` with 3+ access points, deliberately untouched.
- **`m_log_png` oracle not wired.** `midtunit_v.cpp:802/:868` is MAME's own rendered-frame output.
  Until it is used, 203/203 measures **agreement between two transcriptions I wrote**, not
  correctness. Gladiator lost 1.16M agreeing pixels and six mutation kills to exactly that.

---

## 6. DO NOT REPEAT — errors made this session

- **Four RCs built with `OPEN_ICE=1`** when the deliverable was the seven-title master. The config
  convenient to ITERATE on is not automatically the DELIVERABLE's. `tools/prebuild_check.sh` item A.
- **A timing-FAILED RBF was emitted** at setup −0.031 and passed every freshness/provenance check.
  `quartus_sta` EXITS 0 ON A FAILING DESIGN — it reports slack, it does not judge it. Fixed by
  `quartus/check_timing.sh` running BETWEEN sta and asm so a failure yields **no RBF at all**.
- **`find … -delete` chained behind a `cd` that never ran** deleted READMEs across 44 repos. All
  tracked files recovered; `/d/deck/fpga/.assistant/worktrees/` was untracked and is gone.
  **Verify the directory as its own call; delete by explicit path list.**
- **`cat owner ; rm -rf lock` as one command** deleted another session's live lock — the ownership
  check printed after the delete it was meant to gate.
- **Queue tickets registered with `$$` from a tool call** are stale on creation. Use a
  harness-backed background process that re-enqueues itself.
- **Trusted a script's "written" message** instead of reading the file back; the edit had not
  landed. A count, a size, a hash and a success message all survive the absence of the thing they
  describe.
- **Palram: dropping `no_rw_check` BLOWS THE DEVICE.** Gladiator measured it: registers
  21,006 → 71,459, Error 170012, fit failed. Keep the attribute, remove the COLLISION with an
  explicit RDW bypass (`wolf_palram.sv`). New-vs-old forwarding is a DETERMINISM choice — there is
  no gospel citation and there cannot be one.

**Stale comments cost three investigations**: a `wolf_pkg` TODO claiming gospel was unavailable when
it had been vendored; a `no_rw_check` justification that outlived the port it described; and
`rtl/sdram.sdc` claiming "~96 MHz" when the PLL says **80 MHz / −3515 ps**. When quoting a
configuration, quote the GENERATOR, never a human-written header. And phase is an **angle**, not a
duration — −3515 ps @ 80 MHz is −101°, which is not −3515 ps @ 96 MHz.

---

## 7. SHARED BOX PROTOCOL

Four sibling sessions share one Quartus licence and one FPGA box.
```
/tmp/fpga_quartus.lock        mkdir-claim + owner file
/tmp/fpga_quartus.queue/      FIFO, _notify.sh {status,queue,enqueue,myturn,dequeue}
```
- **Liveness is a `quartus_*` PROCESS check, never an owner-PID check.** The owner file says WHO;
  the process table says WHETHER. A build that relaunches its top-level script breaks the PID
  correspondence while remaining entirely legitimate — that has bitten twice.
- **Refresh the owner file on every relaunch.**
- **Never patch a running shell script** — bash reads incrementally; editing one mid-run corrupts
  the live process. `bash -n` passes because it checks the FILE, not the PROCESS.
- **Run `tools/prebuild_check.sh <MACROS> <OUTNAME>` and get exit 0/2 before claiming the box.**
  KNOWN GAP: its elaboration item runs the SIMULATION file list, not `build_sv2v.sh`. It therefore
  missed two build-plumbing failures. **Fix this first** — point item B at `quartus/build_sv2v.sh`.

---

## 8. FIRST CRT BUILD — RESULT (2026-07-28 11:40). NO RBF.

```
map     SUCCESSFUL   0 errors
fit     SUCCESSFUL   0 errors, 34 min
sta     Slow 100C -0.100 | Slow -40C -0.283 | Fast +2.692 | +3.400
gate    TIMING: FAIL -- refused to assemble.   BUILD_EXIT=5
```
Failing clocks: `pll_hdmi` AND the CORE clock `emu|pll...gpll` (-0.283, TNS -0.559).

### THE ARCHITECTURE WAS RIGHT; THE IMPLEMENTATION SPENT THE SAVINGS ELSEWHERE
```
Total block memory bits : 3,170,004  -- IDENTICAL to baseline, ZERO added
Logic (ALMs)            : 41,483 / 41,910 = 99%   (baseline ~75%)
crt_fb_ddr mentions in map.rpt : 4,470
```
DDR3 genuinely cost no block RAM -- the whole point of section 4, confirmed. But
**`wline`, the line staging array, synthesised into FLIP-FLOPS.** At HACT=400,
`2 * BEATS_PER_LINE` = 200 entries x 64 bits = **12,800 flops**. That is what took
the device to 99% and broke timing.

**WHY**: `a_wdata = wline[...]` is an ASYNCHRONOUS read, required by the
stv_vram_ddr_agent FWFT contract (it needs the current beat presented
combinationally). An async read CANNOT infer M10K, so Quartus built registers.

**THE FIX (not attempted yet, and it is structural not a tweak)**: stage the line
in a real single-clock BRAM with a REGISTERED read, and prefetch one beat ahead
so the agent still sees its beat combinationally. That keeps the FWFT contract
while letting the array infer M10K. Rework of crt_fb_ddr's write path.

### THE LESSON, WHICH IS THE SAME ONE TWICE IN ONE BUILD
No simulation gate can see this. `run_crt_fb_ddr.sh` proves the BEHAVIOUR and
passes green either way; only synthesis reveals whether an array becomes RAM or
registers. The same build also caught `line_pending` driven from two always_ff
blocks -- legal in iverilog (last write wins), illegal in synthesis. **Both are
silicon-only classes, alongside no_rw_check RDW and the CDC the STA never timed.**

I designed around the M10K limit and then violated it in a different currency.
Check the FITTER's resource report, not just the gate, before believing a
memory-architecture decision paid off.

### STATE AT PAUSE
- Nothing shipped or altered; the owner's working images are untouched.
- Golden tree unaffected -- all CRT work is confined to `wolf-crt`.
- Box and queue released cleanly; lock cleared, ticket dequeued.
- `crt_retime` is still NOT in the video path (2 mentions in map = declaration
  only), so this build measured the frame store + 4th arbiter stage ONLY.
