# HANDOFF B — CRT retimer, BRAM rework in progress

Supersedes nothing. Read `HANDOFF-2026-07-28-wolf-and-crt.md` first for Wolf-wide
state, the DO-NOT-REPEAT list, and the shared-box protocol. This file covers only
where the CRT work stands and what to do next.

**Status: `crt_fb_ddr` is RED. Do not build. The fix is bounded, not mysterious.**

---

## 1. WHAT THE FIRST FIT PROVED

```
map          SUCCESSFUL, 0 errors
fit          SUCCESSFUL, 0 errors, 34 min
sta          Slow 100C -0.100 | Slow -40C -0.283 | Fast +2.692 | +3.400
timing gate  FAIL -> refused to assemble.  BUILD_EXIT=5, NO RBF
```
Failing clocks: `pll_hdmi` **and** the core clock `emu|pll...gpll` (-0.283, TNS -0.559).

**The DDR3 architecture is VINDICATED. The implementation is not.**
```
Total block memory bits : 3,170,004 / 5,662,720  -- IDENTICAL to baseline
Logic (ALMs)            : 41,483 / 41,910 = 99%  (baseline ~75%)
```
Zero block RAM added, exactly as designed. But logic exploded, because the line
staging array `wline` synthesised into **flip-flops**: `2 * BEATS_PER_LINE * 64`
= **12,800 flops** at HACT=400.

**Cause:** `a_wdata = wline[...]` was an **asynchronous** read, required by the
`stv_vram_ddr_agent` FWFT contract (it needs the current beat presented
combinationally). An async read cannot infer M10K, so Quartus built registers.

I designed around the M10K limit and then violated it in a different currency.

---

## 2. WHAT COMMIT `11a5f90` CHANGED, AND WHERE IT STOPS

Done:
- `wline` is `(* ramstyle = "M10K" *)` with a **registered** read (`wline_q`)
- the agent now sees a register (`wbeat_q`), so FWFT is preserved
- a lead-in state machine (`wr_arm`) prefetches beat 0 before the request asserts
- elaborates clean

**Not done — the prefetch is off by one, and I bounded it from both sides:**

| lead-in | symptom |
|---|---|
| 2 cycles | x0..x5 correct, then **x6/x7 carry beat 0's pixels 2/3** |
| 3 cycles | beat 0 reads as **zeros**, beat 1 carries beat 0's data |

So the correct depth is between the two. **But note the anomaly**: in the 2-cycle
case x4/x5 are RIGHT while x6/x7 are WRONG *inside the same 64-bit beat*. A pure
beat-ordering off-by-one cannot do that — a beat is atomic. Something about when
`wline_raddr` advances relative to `a_wnext` is corrupting the second half of a
beat, or `wbeat_q` is being promoted mid-beat.

**Next step, and do this before changing any more logic:** instrument
`tst_wnext`, `wline_raddr`, `wline_q` and `wbeat_q` per beat in
`sim/tb_crt_fb_ddr.sv` and look at the actual sequence. I changed the lead-in
depth twice by reasoning; that produced two wrong answers. Measure it.

**The last GREEN `crt_fb_ddr` is the PARENT of `11a5f90`** — async read, gate
passes, synthesises to flops. Use it as the behavioural reference: the BRAM
version must reproduce it bit-for-bit on `sim/run_crt_fb_ddr.sh` before it is
worth a fit.

---

## 3. WHAT ELSE THE FIT TOLD US

- `crt_retime` appears **twice** in the map report — declaration only. It is NOT
  in the video path yet, so this fit measured the frame store + 4th arbiter stage
  ALONE. The 99% figure is therefore the cost **before** the retimer is wired in.
- At 99% ALM there is no room for the retimer, the Motaro queue-overflow
  instrumentation, or an OSD. **Fixing the flops is a precondition for the rest of
  the feature, not an optimisation.**
- `pll_hdmi` failing again is consistent with earlier seeds; it closed on a
  re-seed before (`-0.340 -> -0.194 -> +0.285` with no RTL change). Do not chase
  it until the ALM problem is fixed — T-unit measured a **1.35 ns spread across
  five seeds on identical RTL**, so one placement is one sample.

---

## 4. THE TWO SILICON-ONLY DEFECTS THIS BUILD CAUGHT

Both were **green in simulation** and could only be found by synthesis:

1. **`line_pending` driven from two `always_ff` blocks.** Legal in iverilog (last
   write wins), illegal in synthesis: *"Can't resolve multiple constant drivers"*.
   Fixed with a single-owner handshake (`line_taken`).
2. **An array becoming flops instead of RAM.** No behavioural gate can see this.
   **Check the FITTER's resource report before believing a memory-architecture
   decision paid off.**

Same family as `no_rw_check` read-during-write and the CDC the STA never timed.

---

## 5. STATE AT PAUSE

- Box and queue **released**; lock cleared, ticket dequeued, holder retired.
- Golden tree untouched; all CRT work confined to `wolf-crt`.
- Owner's shipped images unaffected — nothing here has ever been flashed.
- `wolf_ddr3_arb3.sv` remains built and gated but **unused**: `wolf_top` uses a
  4th nested `wolf_ddr3_arb` instead, matching the file's existing idiom.
- Build plumbing now self-sufficient: `build_hw.sh` regenerates `build_id.v`,
  and `rtl/video/*.sv` is in the sv2v list. A fresh clone builds without either
  manual step.

**Known gap in the safety net:** `tools/prebuild_check.sh` item B elaborates with
the SIMULATION file list, not `quartus/build_sv2v.sh`. It therefore passed while
the synthesis list was missing modules, and cost two claimed-box failures. **Point
it at `build_sv2v.sh` — that is the highest-value fix in this tree and it is ten
minutes.**
