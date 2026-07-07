# rtl/dcs — DCS / ADSP-2105 sound board (NET-NEW for UMK3)

UMK3 uses Midway's **DCS** audio (Analog Devices **ADSP-2105** @ 10 MHz + banked ROM +
DMA DAC). Smash TV's Williams 6809+CVSD board (`rtl/sound/`) does NOT apply — this is a
from-scratch soft-core, the one genuinely new piece of the UMK3 core.

## State (see `../../dcs-core/STATUS.md` for the live detail)
`adsp2105.sv` here is a snapshot of the WIP core. It is a **behavioral, instruction-atomic
model** validated by a recursive **MAME-diff loop**: it currently matches **1,166,678
instructions** of the real UMK3 DCS firmware bit-for-bit against MAME 0.280.

Implemented: full program sequencer + DO/UNTIL/CE loops, ALU + ASTAT flags, **MAC unit**
(40-bit MR, SS/SU/US/UU, RND, MV), shifter (LSHIFT + cond), interrupts/RTI + status stack,
secondary register bank, PM 24-bit PX access, bank-aware SYSCONTROL soft-reboot, hardware
boot (`load_boot_data`), the DCS memory system (banked ROM window, control regs), CALL/JUMP.

## Not ready to integrate yet — blockers before this drops into the core
1. **SPORT1 autobuffer DMA** (audio output engine) — the current stall; the firmware waits
   on it.
2. Remaining ISA polish (shifter ASHIFT/NORM, indirect JUMP/CALL, MAC dest-MF).
3. Timer + IRQ generation (replace the captured-IRQ replay → standalone).
4. **PCM bit-exact vs DCSExplorer golden WAVs** (the acceptance test — standalone).
5. **Synthesizable rewrite** — behavioral model → cycle-accurate RTL with clocked BRAM
   (PM/DM/iram) + the 8 MB sound ROM on **DDR3** (see `../../ARCHITECTURE-FITMENT.md`).

## Integration point
Replaces `williams_cvsd_board` in the top: takes the CPU sound-command latch (CDC across
the CPU→ADSP clock domains, same pattern as the Williams board), outputs PCM to the MiSTer
audio path. The DCS ROM is a separate ~8 MB region → **DDR3**, not the gfx SDRAM.

Full sim project (RTL + testbench + recursive loop + MAME Lua state-diff tooling + gospel):
**`../../dcs-core/`**.
