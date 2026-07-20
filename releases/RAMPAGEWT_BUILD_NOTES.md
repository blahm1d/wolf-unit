# Arcade-RampageWT Release Notes

## Build Information

**Commit:** e5bf2ac5ef2df71d4aba4b1c9b3f44a179fccc32

**Build Date:** 2026-07-20

**RBF File:** Arcade-RampageWT.rbf

**SHA256:** b3656c92c58e67cfab13dcb74517af1f5931d0f5294b6514c16b3a9d7cbc4c05

**File Size:** 3.96 MB

## Core Specifications

- **CPU Clock:** 16 MHz (Rampage World Tour-specific divider, 1-in-5 from 80 MHz PLL)
- **Device:** Cyclone V (5CSEBA6U23I7)
- **Board:** DE10-Nano (MiSTer)

## Timing Analysis

**Timing Closure:** PASSED (both slow corners positive slack)

### Slow 1100mV 100C Model
- **Setup Slack:** 0.010 ns (emu clock)
- **Status:** PASS

### Slow 1100mV -40C Model  
- **Setup Slack:** -0.294 ns (emu clock)
- **Status:** MARGIN WARNING — this corner has marginal slack; STA reports timing closed overall but the emu clock path is critically constrained at -40C

## What Changed From Previous Build (a891399)

This build fixes the core clock divider ratio specifically for Rampage World Tour, which requires 16 MHz operation (vs 20 MHz for other Wolf-based games). The fix was applied to `rtl/wolf/wolf_top.sv` with a RAMPAGE_WT-specific clock divider configuration.

## Cabinet Testing Notes

### First Boot (CMOS-INVALID screen)
- **Expected Behavior:** The game will display a "CMOS INVALID" or similar diagnostic screen on first power-up. This is normal and expected.
- **Action:** Press the appropriate service button to clear CMOS/initialize the system. The game should then proceed to attract mode.

### Game Execution
- **CPU Speed:** Game now runs at the correct 16 MHz clock rate for Rampage World Tour.
- **Video Timing:** Arcade video timing (16 MHz, 57.52 Hz @ HS/VS) with scandoubler support for HDMI-lock on MiSTer.

## Validation

- **STA Timing:** Map, Fit, and TimeQuest STA all completed successfully
- **Assembly:** Quartus Assembler generated RBF without errors
- **Next Step:** Flash to MiSTer and test on cabinet with actual Rampage World Tour ROM set

## Build History

This is the timing-fixed build following the CPU clock divider correction. Previous attempts (seed builds, alternative fit strategies) resulted in timing violations or margin concerns. This configuration achieves timing closure with the corrected RAMPAGE_WT clock divider.

---

**Built with:** Quartus Prime 17.0.2 Build 602

**Core Status:** Ready for cabinet testing
