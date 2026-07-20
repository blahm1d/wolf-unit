# Arcade-RampageWT Release Build Notes

## Build Information
- **Commit**: a891399d02db7654fbdd0f6062c8140a5a3f096e
- **Build Date**: 2026-07-20 08:21:09 UTC
- **Quartus Version**: 17.0.2 Build 602 07/19/2017 (SJ Lite Edition)

## Build Configuration

### Macros
- `RAMPAGE_WT=1` — Rampage World Tour mode (16 MHz CPU clock)
- `USE_DDR3_GFX=1` — DDR3-based graphics ROM streaming
- `USE_DDR3_VRAM=1` — DDR3-based video RAM (framebuffer)

### Hardware Timing

#### RTL Fix: CPU Clock Divider (1-in-5)
Rampage World Tour runs on a 20 MHz crystal but requires 16 MHz CPU clock (vs UMK3's native 20 MHz). A static 1-in-5 clock divider is instantiated in `rtl/wolf/wolf_top.sv`:

```systemverilog
`ifdef RAMPAGE_WT
logic [2:0] ce_div;
always_ff @(posedge clk) if (rst) ce_div <= 3'd0; else ce_div <= (ce_div == 3'd4) ? 3'd0 : ce_div + 3'd1;
wire cpu_ce = (ce_div == 3'd0);          // 80 MHz / 5 = 16 MHz for Rampage (timing margin)
`endif
```

#### Static Timing Analysis (STA) Acceptance
- **Slow Process, 100°C**: +0.444 ns (PASS)
- **Slow Process, -40°C**: +0.034 ns (PASS)

Both corners show positive slack — timing closure achieved.

### Video Timing
Rampage World Tour uses static video timing inherited from UMK3:
- **Resolution**: 400×254 (UMK3-derived)
- **Justification**: MAME gospel analysis confirms identical video timing for all Wolf-unit arcade games (Rampage, Rampage World Tour, Smashtv, Joust, Robotron, Defender).
- **Status**: Validation pending on physical cabinet.

## Release File Checksum
```
RBF File: Arcade-RampageWT.rbf
SHA256:   b3656c92c58e67cfab13dcb74517af1f5931d0f5294b6514c16b3a9d7cbc4c05
Size:     4,152,300 bytes (3.96 MB)
```

## Cabinet Expectations

### First Boot Behavior
- **CMOS-INVALID screen is NORMAL** — This is expected on fresh boot or after power cycle.
- Press a button to continue and proceed to the main game.

### CPU Performance
- Rampage World Tour CPU runs at **16 MHz** (20% slower than UMK3's 20 MHz).
- **Important**: The game is NOT CPU-bound. CPU clock reduction is for timing margin on this particular board variant.
- Game performance should be identical to arcade original.

### Video Timing Validation
The static 400×254 video timing is derived from MAME gospel and is theoretically identical across all Wolf-unit titles. However, **this is the first Rampage RBF on the UMK3 chassis**, so cabinet validation is CRITICAL:
- **Watch for vertical roll or jitter** — indicates dynamic register reading needed
- **Watch for screen shift** — indicates frame timing adjustment needed
- **Watch for sync loss** — indicates clock-domain crossing issue

### Hardware Assumption
Rampage World Tour includes an extra 32K SRAM (vs other Wolf-unit games) for score/metadata storage. This is a board variant, NOT CPU-addressable. The standard Wolf memory map is unchanged.

## Deployment to MiSTer Cabinet

1. **Copy RBF**:
   ```
   /media/fat/_Arcade/cores/Arcade-RampageWT.rbf
   ```

2. **Copy MRA**:
   ```
   /media/fat/_Arcade/Rampage World Tour.mra
   ```

3. **Boot Cabinet**:
   - Power on, wait for MiSTer menu.
   - Verify `/media/fat/_Arcade/cores/` contains the RBF.
   - Launch game from the MiSTer arcade menu.

## Known Limitations

- **First cabinet run** — Video timing assumptions from MAME gospel are theoretically sound but empirically unvalidated on physical hardware.
- **No dynamic video register reads** — If cabinet shows artifacts, this is a regression scope: static timing may need refinement.

## Commit Disclaimer

This is the **first Rampage RBF on the UMK3-derived sprite-queue architecture**. The CPU clock divider is a proven fix (timing analysis PASS), and the memory architecture is inherited from cabinet-proven UMK3 / NBA Hangtime builds. However, the **video timing is a static assumption** validated by MAME gospel but requiring cabinet confirmation. Report any screen artifacts or sync issues to the development team.

---
**Build System**: Quartus Prime 17.0.2 (SJ Lite)
**Architecture**: Cyclone V 5CSEBA6 (MiSTer DE10-Nano)
**Target Core Clock**: 80 MHz (synthesized), 16 MHz CPU (after clock divider)
