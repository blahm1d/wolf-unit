# UMK3 CPU-rate (game-speed) tuning — measured analysis

**Status: MEASUREMENT + ANALYSIS COMPLETE (pre-boot). RTL change NOT applied, NOT flashed.**
This is POST-BOOT-list item 1 (see `project_umk3_boot_derail.md`). It is a game-**speed** item,
not a crash fix, and is **gated**: the boot-derail fix (DPYINT `ce`-gating, uncommitted in the tree)
is not yet cab-confirmed to reach attract/gameplay. Do the cab-verify half only after the game boots.

## The question
`cpu_ce = clk_sys/4 = 24 MHz` (`rtl/wolf/wolf_top.sv:173-175`, `ce_div` 2-bit counter). Is that the
right rate, or does UMK3 run too fast / too slow vs the real board once it boots?

The game is vblank-synced (DPYINT). Its speed — including authentic busy-scene slowdown — is set by
**instructions retired per video frame**. Match MAME's instr/frame and the speed matches.

## What is measured, exactly (MAME 0.280, the gospel version; runnable here)
- **Frame rate = 54.7068 Hz**, identical on both sides. MAME `-listxml umk3`: pixclock 8 MHz,
  htotal 506, vtotal 289 → 8e6/(506·289) = 54.707 Hz. The FPGA video (`rtl/wolf/wolf_video.sv:40-42`)
  is a byte-exact copy of the same `set_raw`. So frame rate is NOT a variable here — only CPU rate is.
- **MAME `:maincpu` instr/frame = ~20,998 (≈21,000)** during attract. Measured by tracing every
  retired instruction (debugger `trace ...,,noloop`, no loop-collapse) over 60 attract frames:
  1,259,907 instrs / 60. Instruction mix is MMTM / CALLA / field-op heavy (context save-restore).
- Cross-check: TMS34010 CLKIN 50 MHz, internal /8 → 6.25 MHz → 114,245 machine-cycles/frame →
  **CPI_mame ≈ 5.44 machine-cycles/instr** — a sane TMS34010 average, so the /8 model checks out.

## What is measured on our core (sim floor)
Boot smoke (`sim/run_questa_wolf_boot.sh`, real `tms34010_core` + `wolf_memsys` + umk3 ROM) retires
the first 8000 instructions bit-exact vs MAME and reports **`cyc=76697` for 8000 instrs**.
The TB leaves `ce_cpu` unconnected → the core runs one FSM state per clk, so:

> **Intrinsic core cost S_instr = 76697/8000 = 9.59 cpu_ce (FSM states) per instruction.**

This is ≥ the 4-state FSM minimum (FETCH→DECODE→EXECUTE→WRITEBACK) ✓. It is a **low-contention FLOOR**:
the boot TB serves ROM from an internal array (`wolf_mem.sv:479 read_word = rom[...]`, ~1 clk) and RAM
from ideal BRAM (USE_SDRAM_RAM not defined) — i.e. **no SDRAM ROM-fetch latency and no blitter
contention**, both of which raise CPI on the cab.

## The divisor formula (the 6.25 MHz cancels out — only measured terms remain)
```
match:  instr/frame_fpga = (cpu_ce_rate / 54.707) / S_cab  ==  21,000
        cpu_ce_rate = 21,000 · 54.707 · S_cab = 1.149e6 · S_cab
        divisor  N  = 96e6 / cpu_ce_rate = 83.57 / S_cab      (cpu_ce = clk_sys/N)
```
`S_cab` = our core's true **cab** cpu_ce/instruction (intrinsic 9.59 + SDRAM ROM-fetch stall +
blitter contention). The whole tuning reduces to this one unknown, which is only fully measurable on
the booting cab.

| divisor | cpu_ce | instr/frame IF S_cab=9.59 (floor) | vs MAME | S_cab that makes THIS divisor exact |
|--------:|-------:|----------------------------------:|--------:|------------------------------------:|
| **/4 (current)** | 24.0 MHz | 45,759 | **2.18× too fast** | 20.89 |
| /5 | 19.2 MHz | 36,608 | 1.74× | 16.71 |
| /6 | 16.0 MHz | 30,506 | 1.45× | 13.93 |
| /7 | 13.7 MHz | 26,148 | 1.25× | 11.94 |
| /8 | 12.0 MHz | 22,880 | 1.09× | 10.45 |
| /9 | 10.67 MHz | 20,338 | 0.97× | 9.29 |

## Finding
- **At the current /4, the CPU is running FASTER than the real board — 2.18× at the sim floor.**
  For /4 to be correct the cab CPI must be **20.9 cpu_ce/instr = 2.18× the intrinsic 9.59**, i.e.
  SDRAM/contention stalls would have to more than double the core's per-instruction cost, sustained.
- Realistic cab CPI = 9.59 intrinsic + a few cpu_ce of SDRAM ROM-fetch stall (every instruction
  fetches; cab ROM is in shared SDRAM ~6-10 clk ≈ 2-3 cpu_ce) + blitter contention ⇒ roughly
  **12–16 → divisor /6–/7**. Bracket **[/5 heavy-contention .. /9 ideal]**.
- **Correction direction = a BIGGER divisor (slower cpu_ce).** That also **relaxes** the marginal
  SDRAM/CPU setup path (worst slack −0.49 ns; the SDC `cpu_ce→memsys` 4:1 multicycle becomes 6:1/8:1
  and gains budget) — the OPPOSITE of the task's "faster tightens timing" worry. A rate *increase*
  (smaller divisor) would only be needed if the cab CPI turns out ≥ 20.9; not indicated by any sim.
- **Caveat — CPI is workload-dependent.** Peak-fight SDRAM saturation (commit `e53ac87` flags
  "2x-clock MANDATORY") stalls the CPU most during busy fights — the same scenes where the real
  chip slows too. So the low-contention floor (/8–/9) is the *fast-scene* bound; a representative
  fight sits lower (toward /5–/6). Tune against a representative fight, not attract idle.

## POST-BOOT procedure (do after the game boots to attract/gameplay)
1. **First cab trial: /6** (central estimate). Edit `rtl/wolf/wolf_top.sv:173-175`:
   ```systemverilog
   logic [2:0] ce_div;                                  // widen 2->3 bits
   always_ff @(posedge clk) if (rst) ce_div <= '0; else ce_div <= (ce_div==3'd5) ? 3'd0 : ce_div+3'd1;
   wire cpu_ce = (ce_div == 3'd0);                        // /6 = 16 MHz
   ```
   (For other divisors: /5 → cmp `==3'd4`; /7 → 3-bit cmp `==3'd6`; /8 → `[2:0]` free-run `==0`.)
2. **Re-close timing** before flashing (a slower cpu_ce should HELP): update the SDC multicycle in
   `rtl/sdram.sdc` from 4 to the new N on the `cpu_ce→memsys` paths (`_timing_debt/extract_paths.tcl`
   to confirm the CPU/SDRAM path); verify the wolf_dma blitter path (a separate, non-cpu_ce path) is
   unaffected.
3. **Measure cab speed vs MAME side-by-side.** Golden reference: MAME umk3 attract/demo at 54.71 Hz.
   Time an identical, deterministic segment (e.g. the attract-demo round-timer counting down, or a
   fixed intro animation) on cab vs MAME. Adjust the divisor by the measured ratio (cab too fast →
   bigger N; too slow → smaller N) and re-close timing. Re-check under a busy fight, not just idle.
4. Reproduce the MAME golden any time with the scripts in `sim/` /the scratchpad
   (`measure_trace.lua`: `-debug -debugger none -autoboot_script measure_trace.lua`).

## One-line takeaway
MAME golden = **21,000 instr/frame @ 54.71 Hz**. Our core intrinsic floor = **9.59 cpu_ce/instr**.
`divisor = 83.57 / S_cab`. Current **/4 is ~1.5–2.2× too fast** for light scenes; the correct value
is **/6–/7-ish**, workload-dependent, **finalized by a cab-vs-MAME speed match once the game boots** —
and it makes timing easier, not harder.
