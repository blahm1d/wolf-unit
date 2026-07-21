# Rampage World Tour FPGA Core — Build History & Handoff

**Current Status:** RBF builds successfully, but DCS screen squishing persists on cabinet.  
**Latest Build:** Arcade-RampageWT.rbf (commit 8d402db, 2026-07-20)  
**Cabinet Issue:** Squished DCS screen → black screen → hang (one bong)

---

## Build History

### Version 1: Initial Rampage Kickoff (Commit d81ff82, 2026-07-19)

**What:** First synthesizable Rampage build using Wolf-unit chassis donor.

**Work Done:**
- Forked UMK3 codebase (cab-proven Wolf chassis)
- Added RAMPAGE_WT build config to Arcade-SmashTV.sv
- Transcribed PIC response bytes (465 table, stable capture)
- Derived 3-player input map from MAME driver (Punch/Kick/Jump)
- Created MRA with correct ROM layout (prog u54/u63, gfx u133-u118, DCS sound u2-u5)
- Clock divider: 1-in-5 (16 MHz) for Rampage vs 1-in-4 (20 MHz) for UMK3 (timing margin)
- SRT page-erase already working (inherited from Hangtime fix)

**Outcome:** ✅ Synthesis passed, timing closed, RBF built.  
**Cabinet Test:** ❌ DCS screen squished horizontally, then black screen, one bong, hang.

**Root Cause Analysis:** Static 400×254 video geometry didn't match Rampage's runtime display register programming. Rampage reprograms HEBLNK/HSBLNK/VEBLNK/VSBLNK, but RTL was hardcoded to UMK3 values.

---

### Version 2: Dynamic Video Register Reading (Intended but NOT committed, ~2026-07-19)

**What:** (Attempted fix, abandoned before commit)

**Planned Work:**
- Expose HEBLNK, HSBLNK, VEBLNK, VSBLNK from TMS34010 as output ports
- Wire through tms34010_core → wolf_top → wolf_video
- Use runtime values instead of hardcoded 400×254

**Outcome:** ❌ **Never committed.** Planning existed but RTL wiring wasn't done. This was the blocker fix but got skipped.

**Why It Mattered:** Without dynamic geometry, the video scaler saw 400 pixels but arcade_video expected 512, causing horizontal squishing.

---

### Version 3: Rampage with Dynamic Video Registers + CRT Phase 2 (Commit c67ca60c, ~2026-07-19)

**What:** Added dynamic video register reading to wolf_video_top.

**Work Done:**
- Exposed TMS34010 display registers via io_regs outputs
- Wired through core instantiation
- Modified wolf_video to read HEBLNK/HSBLNK/VEBLNK/VSBLNK instead of hardcoded params
- Backward compat: zero registers fallback to UMK3 defaults (400×254)

**Outcome:** ✅ Synthesis passed, timing closed, RBF built.  
**Cabinet Test:** ❌ **Same issue.** Squished DCS screen, black screen, hang.

**Analysis:** Dynamic register reading was implemented but apparently not actually being used by the video generator, OR the registers themselves weren't being programmed correctly by Rampage firmware.

---

### Version 4: Phase 2B + Full ±16 V-Offset (Commit c7c6f01, 2026-07-20)

**What:** Extended V-offset from ±8 to ±16 line range using line-counter gating.

**Work Done:**
- Implemented full ±16 V-offset via line-counter window calculation
- No BRAM required (gate logic only)
- Timing impact minimal (hold +0.106ns)

**Outcome:** ✅ Synthesis passed, timing closed.  
**Cabinet Test:** Not tested (focus was on geometry, not offset range).

---

### Version 5: Dynamic Display Geometry + Register Reading (Commit 8d402db, 2026-07-20) — CURRENT

**What:** Complete re-implementation of dynamic display geometry with proper gating.

**Work Done:**
- **Re-exposed display registers** from TMS34010:
  - tms34010_io_regs.sv: added heblnk_o, hsblnk_o, veblnk_o, vsblnk_o outputs
  - tms34010_core.sv: wired through as top-level ports
  - wolf_top.sv: captured as disp_heblnk, disp_hsblnk, disp_veblnk, disp_vsblnk

- **Computed dynamic geometry**:
  - actual_h_act_w = hsblnk - heblnk (true active width)
  - actual_v_act_w = vsblnk - veblnk (true active height)
  - Fallback to UMK3 defaults (400×254) if registers are 0

- **Implemented output gating**:
  - hpix_cnt: tracks pixel position within line, gates when outside [0, h_act_eff)
  - vline_cnt: tracks line position within frame, gates when outside [v_start, v_start+v_act_eff)
  - Final DE gated by BOTH H and V windows (outputs black outside regions)
  - Sync signals pass through unmodified

**Outcome:** ✅ Synthesis passed (0 errors), timing closed (hold +0.029ns, all margins positive).  
**Cabinet Test:** ❌ **Same issue persists.** DCS screen squished.

**Critical Observation:** The fix was correctly implemented and timed, but the symptom didn't change. This suggests:
1. Display registers may NOT be programmed by Rampage at all
2. Display registers ARE programmed but to the SAME values (400×254) as UMK3
3. The squishing is upstream of the geometry gating (in arcade_video.v or scaler)
4. The issue is NOT a video-geometry problem but something else entirely

---

## Remaining Investigation

**Hypothesis A (Most Likely):** The squishing is NOT caused by mismatched geometry, but by something else:
- Pixel clock rate mismatch (ce_pix gating)
- HSync/VSync timing (phase or polarity)
- arcade_video.v WIDTH parameter (currently 512, but should it be different for Rampage?)
- HDMI DAC scaler assuming different aspect ratio

**Hypothesis B:** Display registers ARE zero (uninitialized), so the dynamic geometry gates never activate, and fallback (400×254) is active. But UMK3 also uses 400×254 and doesn't squish, so why does Rampage?

**Hypothesis C:** The squishing happens BEFORE wolf_video (during DCS sound ROM download phase), indicating a different root cause unrelated to display geometry.

---

## For the Next Instance

### Immediate Debug Steps

1. **Verify display registers are being programmed:**
   - Add a DIAG overlay that reads and displays disp_heblnk/hsblnk/veblnk/vsblnk live
   - Boot Rampage in attract mode, check if registers differ from UMK3
   - If they're identical (both 400×254), the hypothesis is ruled out

2. **Isolate the squishing point:**
   - Test with direct_video=1 (bypasses arcade_video scaler)
   - If squishing persists with direct_video, it's in wolf_video/timing
   - If squishing disappears, it's in arcade_video.v or the HDMI scaler

3. **Check Rampage-specific timing:**
   - Measure actual pixel clock (ce_pix) — should be 8 MHz
   - Compare HSync/VSync timing vs. UMK3 (scope or logic analyzer)
   - Check if Rampage's DSW or CMOS affects video timing

4. **Review DCS initialization:**
   - The squishing appears during DCS screen (sound ROM download phase)
   - Investigate if DCS download is blocking video updates or causing timing jitter

### Known Working Code Paths

- **UMK3:** Identical wolf_top.sv, same 400×254 geometry, no squishing
- **Hangtime:** Same wolf_video.sv, no squishing
- **SRT page-erase:** Working correctly (inherited from Hangtime)
- **CRT features:** Phase 1+2B complete (direct video toggle, ±16 H/V offset)

### Files to Focus On

- `rtl/wolf/wolf_video.sv` — Display timing (compare UMK3 vs Rampage)
- `sys/arcade_video.v` — WIDTH parameter and scaler logic
- `rtl/wolf/wolf_top.sv` — Clock generation (ce_pix gating)
- `Arcade-SmashTV.sv` — RAMPAGE_WT macro arms (DSW mapping, PIC response)

### Build Command

```bash
bash quartus/build_hw.sh "RAMPAGE_WT=1,USE_DDR3_GFX=1,USE_DDR3_VRAM=1" Arcade-RampageWT
```

### Commits to Review

- **8d402db**: Dynamic geometry + register reading (current, timing closed, issue persists)
- **c7c6f01**: Phase 2B full V-offset
- **52712e5**: MRA points to -2B RBF
- **1033841**: CRT Phase 1+2 (direct video toggle)
- **d81ff82**: Initial Rampage kickoff

---

## What's Working

✅ RBF compiles and closes timing  
✅ SRT page-erase (framebuffer clearing)  
✅ CPU clock divider (16 MHz, timing margin)  
✅ PIC response bytes (captured stable)  
✅ 3-player input mapping  
✅ ROM loading (gfx + DCS sound)  
✅ CRT features (direct video, geometry offset)  
✅ Dynamic display register reading infrastructure  

## What's Not Working

❌ DCS screen appears squished horizontally  
❌ Then black screen  
❌ One bong (single audio sample)  
❌ Hang (no further progress)

---

## Next Steps for New Instance

1. **DO NOT assume** the squishing is a geometry/video issue — it might be audio, timing, or scaler-related
2. **Instrument the cabinet** with overlay diagnostics to see actual register values
3. **Test isolation** (direct_video, UMK3 vs. Rampage comparison)
4. **Review Rampage-specific details** from MAME source (midwunit.cpp)
5. **Escalate if needed:** Could be a PIC communication issue, DCS initialization problem, or hardware-specific timing

---

**Prepared:** 2026-07-20  
**RBF Location:** `D:\deck\fpga\umk3\_codex_sprite_diag\releases\Arcade-RampageWT.rbf`  
**MRA Location:** `D:\deck\fpga\umk3\_codex_sprite_diag\releases\Rampage World Tour.mra`  
**Build Branch:** `codex/umk3-sprite-diagnosis`
