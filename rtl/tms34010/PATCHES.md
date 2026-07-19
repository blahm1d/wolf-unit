# Local patches to the vendored TMS34010_sv core

The core is vendored from `birdybro/TMS34010_sv` (MIT, commit 39c7aaf). Keep
patches here small, documented, and upstreamable so `git pull` conflicts stay
localized. Prefer proposing them upstream.

Toolchain: the integrated core sim needs **Questa** (birdybro's toolchain). The
core uses SV struct assignment patterns (`'{n:…,c:…,z:…,v:…}`) and `unsigned'()`
casts (e.g. core.sv:1503–2370) that **Icarus 12 cannot parse**. Icarus is fine
for the Icarus-clean Y-unit wrapper unit tests (`sim/`), not for the core.

---

## P0001 — reset-vector read (REQUIRED to boot a real game)

**Status:** ✅ APPLIED 2026-07-03 (3 edits, marked `P0001` in-source). Verify with
Questa via `sim/tb_yunit_boot.sv` (Icarus can't compile the core). Applied edits:
- `rtl/tms34010_pkg.sv` — added `CORE_RESET_VEC = 6'd38` to `core_state_t`.
- `rtl/core/tms34010_core.sv` (mem-interface comb) — `CORE_RESET` now `→ CORE_RESET_VEC`;
  new `CORE_RESET_VEC` reads `mem[TRAP_VECTOR_BASE]` (`0xFFFFFFE0`, 32-bit), `→ CORE_FETCH` on ack.
- `rtl/core/tms34010_core.sv` (pc-load comb) — on `CORE_RESET_VEC && mem_ack`,
  `pc_load_en=1; pc_load_value=mem_rdata_eff` (loads PC = the vector word).
To re-apply after `git pull`: `grep -n P0001 rtl/**/*.sv` shows all three sites.

**Problem.** `CORE_RESET` (core.sv:2450) transitions straight to `CORE_FETCH`
with `pc = RESET_PC = '0` (pkg RESET_PC is flagged a placeholder). Real TMS34010
hardware, on reset, loads the PC from the 32-bit long-word at the level-0 trap
(reset) vector `0xFFFFFFE0` and begins execution there.

**Evidence.** Smash T.V. rev 8.00: the reset long-word at bit-addr `0xFFFFFFE0`
= `0xFFE0F5C0` (measured from the program ROM; the ROM tail is a clean
`0xFFE0xxxx` vector table). With `RESET_PC=0` the core fetches garbage at 0 and
never boots. Confirmed via `yunit_mem` (a 32b read @0xFFFFFFE0 returns
`0xFFE0F5C0`).

**Fix.** Model reset like the existing interrupt-vector read (`CORE_INT_VECTOR`,
core.sv:2497), which already does exactly this shape:

```
mem_req  = 1'b1;
mem_addr = <vector>;          // here: 32'hFFFF_FFE0  (TRAP_VECTOR_BASE, trap 0)
mem_size = MEM_SIZE_32;       // 32-bit
if (mem_ack) <latch mem_rdata -> PC>;
```

Concretely, add a `CORE_RESET_VEC` state entered from `CORE_RESET`:

1. `CORE_RESET → CORE_RESET_VEC` (instead of `→ CORE_FETCH`).
2. `CORE_RESET_VEC`: drive `mem_req=1`, `mem_addr=TRAP_VECTOR_BASE` (`0xFFFFFFE0`),
   `mem_size=MEM_SIZE_32`; on `mem_ack`, load PC from `mem_rdata` (reuse the
   `pc_load_value`/`popped_pc_q` path used by `CORE_INT_VECTOR`) and go to
   `CORE_FETCH`.

This is ~one state + the PC-load reuse — small and localized. It generalizes to
every T/Y/Z-unit game (each has its own reset vector), which is why it is
preferred over hardcoding `RESET_PC` per game.

**Verification (Questa).** In `tb_yunit_boot` (to write): core + `yunit_mem` with
the smashtv ROM; after reset, assert `pc_o == 0xFFE0F5C0` before the first real
fetch, then that fetches walk into the program (cross-check the first N fetch
addresses against `mame smashtv -debug`).

**Upstream note.** birdybro flags `RESET_PC` as a placeholder — this is the
natural next step for their core too. Offer it upstream once verified.

---

## P0002 — hoist forward-referenced declarations (Questa FSE 25.1std compat)

**Status:** ✅ APPLIED 2026-07-03. **Compile-verified** (full design, 0 errors under
Questa FSE 25.1std / 2025.2). Behavior-neutral; runtime verify pending license (date-gated).

**Problem.** `tms34010_core.sv` references 33 module signals *before* their textual
declaration (legal SV — module items are order-independent; fine on birdybro's FSE
25.1.1 and on Icarus/Quartus). **FSE 25.1std (Questa 2025.2) enforces
declaration-before-use** and rejects them (vlog-2730 "undefined", or vlog-2388 for
LHS-of-assign cases like `wvp_set`). No vlog flag / modelsim.ini key relaxes it
(verified: `-permissive`, `-mfcu`, unit-import, `-svinputport=var` — the last fixes a
*separate* typed-port issue only).

**Fix.** Move the 33 signals' declaration lines verbatim to a `// ===== P0002` block
right after the module port list (before first use). Pure declarations → order-neutral,
so no behavior change; the clean compile confirms no syntax/type breakage.

**Re-apply after `git pull`** (regenerates the hoist from a fresh core):
```
git -C rtl/tms34010 checkout rtl/core/tms34010_core.sv
python3 rtl/tms34010/patches/hoist_p0002.py \
        rtl/tms34010/rtl/core/tms34010_core.sv \
        rtl/tms34010/patches/p0002_signals.txt
# then re-apply P0001 (above) — the two P0001 edits target FSM/pc-load blocks the
# hoist does not touch, so apply order is hoist-then-P0001 or vice-versa.
```
The signal list `patches/p0002_signals.txt` is self-converging: if a future upstream
adds a new forward-ref, the compile prints it (vlog-2730/2388) — append it and re-run.

**Not needed on:** Icarus, Quartus synth, or Questa FSE **25.1.1**. Only 25.1std/2025.2.
Compile flag required regardless: `vlog -svinputport=var` (see `sim/run_questa.sh`).

---

## P0003 — ANDI immediate is one's-complemented (CORRECTNESS: every ANDI was wrong)

**Status:** ✅ APPLIED + VERIFIED 2026-07-04. One-token core fix + one test-vector fix.
Marked `P0003` in-source. Re-apply after `git pull`: `grep -rn P0003 rtl/`.

**Applied edits:**
- `rtl/core/tms34010_decode.sv` (`ANDI_IL_TOP11` block, ~line 691):
  `decoded.alu_op = ALU_OP_AND;` → **`ALU_OP_ANDN;`**
- `sim/tb/tb_immi_il.sv` (ANDI vector): the placed immediate `0x0FF0FF0F` →
  **`0xF00F00F0`** (= `~0x0FF0FF0F`), so the effective mask stays `0x0FF0FF0F`
  and the expected result `0x00F0F000` is unchanged. The old vector encoded the
  *wrong* convention (direct mask) and only passed because the core was also wrong.

**Problem.** On the TMS34010 the `ANDI` instruction stores the **one's complement**
of the mask in its 32-bit immediate field. The TI assembler emits `~K`, and the CPU
computes `Rd & ~(immediate_field) = Rd & K`. birdybro's decoder set `ALU_OP_AND`
(`a & b`) with the raw immediate, so it computed `Rd & ~K` — the complement of the
intended mask. **Every `ANDI` in every game was silently corrupted.** (`ORI`/`XORI`
store the immediate *directly* and were already correct; the register form `ANDN Rs,Rd`
was already correct — it uses `ALU_OP_ANDN`.)

**Evidence (real ROM + MAME, authoritative).** Smash T.V. boot RAM-test field-size
setup: `MOVE A11,A9 (=0x10); ANDI 1Fh,A9; EXGF A9,1` (sets FS1 from the stride).
- The ROM encodes "ANDI 1Fh" as raw immediate **`0xFFFFFFE0`** (`= ~0x1F`); both
  `unidasm -arch tms34010` and MAME disassemble it as `ANDI 1Fh`.
- **MAME** (`mame smashtv -debug`, trace with `tracelog A9`): after `ANDI 1Fh` on
  `A9=0x10`, **A9 = 0x10** (mask `0x1F` applied). → complement model, definitive.
- **This core, pre-fix** (Questa `tb_yunit_fsprobe`): `A9 = 0x10 & 0xFFFFFFE0 = 0`,
  so `EXGF` loaded **FS1=0** (=32-bit fields). The palette RAM test then filled with
  a **32-bit** stride where MAME uses **16-bit** — the first *observable* symptom.
- **This core, post-fix:** `A9=0x10` → `FS1=16` → palette stride **16**, byte-exact
  with MAME. `tb_immi_il` PASS, `tb_yunit_boot` PASS, RAM-test descriptor march
  (`tb_yunit_ramtest`) matches MAME's golden list on start-addr + count + stride.

**Why boot appeared to "work" before:** wrong `ANDI` results produced wrong *data*,
not illegal opcodes, so PC never derailed. The RAM test even "progressed" because
fill and verify used the same (wrong-but-consistent) field size. The bug only became
visible by diffing field *stride* against MAME.

**Upstream note.** This is a real core bug (not Y-unit-specific) — offer upstream to
birdybro along with the corrected `tb_immi_il` vector. Spec: TMS34010 User's Guide,
`ANDI` (the immediate is stored complemented). MAME `tms34010` executes the same.

---

## P0004 — JRP condition code mislabeled CC_LO (branches wrong)

**Status:** ✅ APPLIED + VERIFIED 2026-07-05. `grep -rn P0004 rtl/`.

**Applied edits (all in the vendored core):**
- `rtl/tms34010_pkg.sv`: `CC_LO = 4'b0001` → **`CC_P = 4'b0001`** (comment fixed).
- `rtl/core/tms34010_core.sv` (branch evaluator): `CC_LO: branch_taken = st_c;`
  → **`CC_P: branch_taken = !st_n & !st_z;`** (P = positive, ~N & ~Z).
- `rtl/core/tms34010_decode.sv` (3 accepted-set lists): `CC_LO` → `CC_P`.

**Problem.** TMS34010 jump condition code `0001` is **P (positive: ~N & ~Z)**, but the
core mapped it to `CC_LO` and evaluated it as `st_c` (unsigned-lower). "Unsigned-lower"
(borrow) is actually code `1000` = `CC_C`. So every `JRP` branched on the wrong flag.

**Evidence (real ROM + MAME).** Smash T.V. line-draw step-sign (`fff4fa00: JRP`): after
`CMP A3,A4` (A3=`F028`, A4=`FC30`), flags are N=Z=C=V=0 in **both** MAME and our sim, but
MAME **takes** the JRP (`P` true) and our core did not (`st_c`=0). Post-fix our core takes
it too; the line-draw step comes out `+1` (was `-1`), matching MAME, and the boot's
line-draw loop terminates instead of hanging.

---

## P0005 — SRL/SRA K-form shift by wrong amount (32-K)

**Status:** ✅ APPLIED + VERIFIED 2026-07-05. `grep -rn P0005 rtl/`.

**Applied edit:** `rtl/core/tms34010_core.sv` (`shifter_amount` mux) — add
`INSTR_SRA_K, INSTR_SRL_K: shifter_amount = (~decoded.k5) + 1;` (2's complement),
instead of falling through to `default: shifter_amount = decoded.k5;`.

**Problem.** The TMS34010 `SRL`/`SRA` **K-form** encodes its count field as the
**2's-complement (32-amount)** of the shift amount — e.g. "SRL 1Ch" (right-28) is
opcode `0x2c85`, raw K-field `0x04` (= 32-28). The `SLL`/`SLA`/`RL` K-forms store the
amount directly. The core 2's-complemented the *Rs*-form right shifts but passed the raw
`k5` for the *K*-form, so `SRL K` shifted right by `32-K` (e.g. `>>28` became `>>4`).

**Evidence (real ROM + MAME).** Smash T.V. sprite DYDX assembly: `SLL 1Ch,A5` →
`0x80000000`, then `SRL 1Ch,A5`: MAME `>>28` = `0x8`, our core `>>4` = `0x08000000`.
Post-fix `SRL 1Ch` gives `0x8` and DYDX assembles to `0x00080006` (matching MAME); the
draw loop then renders 231 attract objects (was 1) via PIXBLT.

**Upstream note (P0004+P0005).** Both are real TMS34010 core bugs — offer upstream to
birdybro. Neither is Y-unit-specific; they only surfaced running real game code (the
per-instruction unit TBs didn't exercise `JRP`-after-`CMP` or the `SRL` K-form encoding).

---

## P0006 — PIXBLT/FILL with a zero-dimension array hangs (must no-op)

**Status:** ✅ APPLIED + VERIFIED 2026-07-05. `grep -rn P0006 rtl/`.

**Applied edit:** `rtl/core/tms34010_core.sv` (`CORE_PBLT_SETUP` state transition) —
`state_d = (pblt_dx_q == 0 || pblt_dy_q == 0) ? CORE_FETCH : ...` (skip the draw).

**Problem.** A PIXBLT whose array has ΔX=0 or ΔY=0 transfers no pixels (TMS34010 UG:
"if either dimension of the array is 0, no pixels are transferred"). The core had no
guard, so `pblt_done = pblt_row_end && (pblt_y_q == pblt_dy_q - 1)` computed
`pblt_dy_q - 1 = 0xFFFF` for ΔY=0 and ran 65536 rows → effective hang.

**Evidence (real ROM).** Smash T.V. attract draws blank tiles: object #176's
dimension-table entry (`*A4` @ `FFF54B10+...`) is `0x00000000` → `DYDX=0`; the game
issues `PIXBLT B,XY` with it and relies on the 34010 no-opping it. Post-fix the draw
loop completes the full 263-object attract layer (was hanging at object 176).

**Note.** Only `CORE_PBLT_SETUP` is guarded (covers all PIXBLT forms — the check runs
before the binary/windowed sub-setups). FILL uses a separate FSM; if a 0-dimension FILL
ever appears, add the analogous guard to its setup.

---

## P0007 — MOVK/ADDK/SUBK constant field: value 0 encodes 32

**Status:** ✅ APPLIED + VERIFIED 2026-07-05. `grep -rn P0007 rtl/`.

**Applied edit:** `rtl/core/tms34010_core.sv` (`alu_b` mux) — split `MOVK/ADDK/SUBK`
out of the shared `DSJ*` arm and map a `k5` field of 0 to the value 32:
`alu_b = (decoded.k5 == 0) ? 32'd32 : {..,k5};`

**Problem.** The TMS34010 `MOVK`/`ADDK`/`SUBK` constant field holds 1..32, with a
field value of **0 encoding 32** (UG). The core used `k5` directly, so e.g.
`SUBK 20h` (subtract 32, field 0) subtracted **0**. (`DSJ*` share the field format
but always decrement by 1, so they keep k5 as-is.)

**Evidence (real ROM + MAME).** Smash T.V. attract char→glyph lookup:
`fff4fc70 SUBK 20h,A4` on char `'U'`=0x55 → MAME `0x35`, our core `0x55`
(unchanged). That cascaded to the wrong glyph-index (`0x18` vs `0x22`), wrong font
SADDR (`fff557e8` vs MAME `fff55ab8`), and garbled on-screen text. Post-fix the
whole chain matches MAME (SADDR `fff55ab8`) and the rendered attract text is legible
and correct (U-number ROM labels).

**Upstream note (P0004-P0007).** All four are real TMS34010 core bugs surfaced by
running real game code — offer upstream to birdybro. None is Y-unit-specific.

---

## P0008 — SUBI/CMPI immediate is one's-complemented (CORRECTNESS: every SUBI/CMPI was wrong)

**Status:** ✅ APPLIED + VERIFIED 2026-07-05. `grep -rn P0008 rtl/`.

**Applied edit:** `rtl/core/tms34010_core.sv` (`alu_b` mux) — split the
subtracting-immediate forms out of the shared `imm32` arm and feed the ALU the
complement:
```
INSTR_SUBI_IW, INSTR_CMPI_IW,
INSTR_SUBI_IL, INSTR_CMPI_IL: alu_b = ~imm32;   // one's-complement stored imm
INSTR_MOVI_IW, INSTR_MOVI_IL, INSTR_ADDI_IW, INSTR_ADDI_IL,
INSTR_ANDI_IL, INSTR_ORI_IL, INSTR_XORI_IL:     alu_b = imm32;   // stored as-is
```

**Problem.** On the TMS34010 the **subtracting** immediate instructions — `SUBI`
and `CMPI`, in **both** the IW (16-bit) and IL (32-bit) forms — store the **one's
complement** of the operand in the immediate field (the ALU forms `a - b` by
adding the complement + carry). The TI assembler emits `~K`. birdybro's decoder
fed the raw immediate to `ALU_OP_SUB`/`ALU_OP_CMP`, so `SUBI K` computed
`Rd - ~K` and `CMPI K` compared against `~K` — **every SUBI/CMPI in every game was
silently wrong.** (`ADDI`/`ORI`/`XORI`/`MOVI` store the immediate *directly* and
were already correct; `ANDI`'s complement is handled by `ALU_OP_ANDN`, P0003. This
is the exact same encoding-quirk family as P0003.)

**Evidence (real ROM + MAME, authoritative).** Verified across the *whole* program
ROM with `unidasm -arch tms34010` that the immediate word is the one's complement:
- `CMPI 505h` encodes `0b43 fafa` (`~0x0505 = 0xFAFA`); `CMPI 3h` = `0b40 fffc`;
  `CMPI 10EB4E0h` (IL) = `0b69 4b1f fef1` (`~0xFEF14B1F`).
- `SUBI 4h` encodes `0be0 fffb` (`~0x0004 = 0xFFFB`); `SUBI FFE7FD6Dh` (IL) =
  `0d00 0292 0018` (`~0x00180292`).
- `ADDI 90h` = `0b0e 0090`, `ORI Ah` = `0ba0 000a 0000`, `XORI 1h` = `0bc0 0001` —
  all **as-is** (control group; these must NOT complement).
- **The failure that surfaced it:** the custom-chip self-test (`FFF4E570`) reads
  back the blitted VRAM palette plane and does `CMPI 505h,A3` with A3=`0x0505`.
  Pre-fix the core compared `0x0505` against sign-extended `0xFFFFFAFA` → **Z=0**
  (measured: at `fff4eab0` JRNE, A3=`0x0505` but Z=`0`), so `JRNE` took the fail
  path → `CUSTOM CHIP U99 BAD`. Post-fix `~imm32 = 0x00000505`, Z=1, the compare
  passes, and the whole custom-chip test returns A0=0 (PASS), matching MAME
  (`sim/tb_yunit_custchip.sv`: cmp1 448/448, cmp2 224/224).

**Why boot appeared to "work" before:** like P0003, wrong SUBI/CMPI produced wrong
*data*/flags, not illegal opcodes, so PC rarely derailed outright — the boot even
reached the custom-chip test with all setup values matching MAME (the SUBIs on that
path didn't gate control flow), and only the explicit `CMPI`-against-a-known-constant
in the self-test exposed it.

**Upstream note.** Real core bug, not Y-unit-specific — offer upstream to birdybro
together with corrected SUBI/CMPI unit vectors (birdybro's per-instruction TBs pass
the *un-complemented* immediate, the same blind spot that hid P0003's ANDI).

---

## P0009 — PIXBLT leaves SADDR short by (pitch − width) bits

**Status:** ✅ APPLIED + VERIFIED 2026-07-05. `grep -rn P0009 rtl/`.

**Applied edit:** `rtl/core/tms34010_core.sv` (CORE_PBLT write-ack) — on the FINAL
pixel (`pblt_done`), advance `pblt_src_addr_q`/`pblt_dst_addr_q` to the next row
start (`src_row + SPTCH` / `dst_row + DPTCH`) instead of leaving them at
last-row-start + width. The row-end advance was gated `!pblt_done`, so the last
row's advance was suppressed.

**Problem.** After a PIXBLT the TMS34010 leaves SADDR pointing to the source of the
row PAST the array (`base + DY*SPTCH`), so consecutive PIXBLTs walk a sprite sheet /
proportional font. The core left SADDR at `last-row-start + width` = `base +
(DY-1)*SPTCH + width`, short by `SPTCH - width` bits.

**Evidence (real ROM + MAME).** Smash T.V. self-test font glyph: base `FFF557E8`,
DYDX `0x00080006` (8 rows, width 6), SPTCH 8. MAME advances SADDR to `FFF55828`
(`base + 8*8 = +0x40`); pre-fix the core gave `FFF55826` (`base + 7*8 + 6 = +0x3e`),
2 bits short. Post-fix B0 = `FFF55828`, matching MAME. Verified via the full-regfile
diff at `FFE0F8A0` (`sim/tb_yunit_derail.sv`).

---

## P0010 — PIXBLT with XY destination writes DADDR back as linear, not XY

**Status:** ✅ APPLIED + VERIFIED 2026-07-05. `grep -rn P0010 rtl/`.

**Applied edit:** `rtl/core/tms34010_core.sv` (`rf_wr_data` mux, `INSTR_PIXBLT_LL`) —
for `decoded.blt_dst_xy`, write DADDR back as the XY address of the row below the
array (`{ystart+DY, xstart}` from the latched `pblt_dst_xy_raw_q` + `pblt_dy_q`)
instead of the internal linear `pblt_dst_addr_q`.

**Problem.** For a PIXBLT with an XY destination the DADDR register holds an XY
address; the core converts it to linear at SETUP for addressing but then wrote the
LINEAR value back to B2. The TMS34010/MAME leave DADDR as XY (advanced by one array
height in Y).

**Evidence (real ROM + MAME).** Same font glyph: dest XY `008F00D8` (Y=0x8F, X=0xD8),
DY=8. MAME leaves B2 = `009700D8` (`{0x8F+8, 0xD8}`); pre-fix the core wrote the
linear `000976C0`. Post-fix B2 = `009700D8`, matching MAME — **all 31 registers now
match MAME at `FFE0F8A0`.**

**Upstream note (P0009+P0010).** Both are real TMS34010 PIXBLT-writeback bugs, not
Y-unit-specific — offer upstream to birdybro. (The XY-source SADDR writeback is the
analogous case for `blt_src_xy`; not yet exercised by this game, left as-is.)

---

## P0011 — MMTM register-list mask is REVERSED vs MMFM (was mapped identically)

**Status:** ✅ APPLIED + VERIFIED 2026-07-05. `grep -rn P0011 rtl/`.

**Applied edits (all in the vendored core):**
- `rtl/core/tms34010_core.sv` (mm iterator): the priority encoder now selects the
  **highest** set mask bit for **both** MMTM and MMFM (was: MMFM highest / MMTM
  lowest); new signal `mm_reg_idx = is_mmtm ? (4'd15 - mm_iter_idx) : mm_iter_idx`
  drives read-port-1 for the MMTM push (was `mm_iter_idx`). The bit-clear + address
  stepping keep using `mm_iter_idx` (the bit index).
- `rtl/core/tms34010_decode.sv`: corrected the MMTM/MMFM A0026 comments.
- `sim/tb/tb_mmtm.sv`, `sim/tb/tb_mmfm.sv`, `sim/tb/tb_mmtm_nflag.sv`: masks updated to
  the correct reversed-MMTM encoding (bit-reverse of the direct-map word), and a
  **reset-vector init** added (see "Harness" below).

**Problem.** MMTM and MMFM use **opposite** register-list bit orderings:
- **MMFM**: mask bit N = register R(N)      (direct).
- **MMTM**: mask bit N = register R(15−N)   (reversed).

So the TI assembler emits **mirror-image** list words for a matching push/pop pair.
birdybro (assumption A0026) mapped **both** as `bit N = R(N)`, which passes its own
round-trip TB (same word for push and pop → self-consistent) but is wrong on real
code, where a routine pushes and pops the **same** registers with **different**
(reversed) words. Result: MMTM pushed the mirror-image register set, so a later MMFM
popped garbage.

**Evidence (real ROM + MAME, authoritative).**
- **MAME `34010ops.hxx`:** `MMFM` loops `for(i=15;i>=0;i--){ if(l&0x8000) R(i)=RLONG(Rp); Rp+=0x20; l<<=1; }`
  → bit N controls R(N). `MMTM` loops `for(i=0;i<16;i++){ if(l&0x8000){ Rp-=0x20; WLONG(Rp,R(i)); } l<<=1; }`
  → bit (15−N) controls R(N), i.e. bit N = R(15−N).
- **`unidasm -arch tms34010` on Smash T.V.:** matching pairs carry bit-reversed words —
  `MMTM SP,A0,A7` = `0x8100` vs `MMFM SP,A0,A7` = `0x0081`; `MMTM SP,A0,A4,A6,A7`
  (`ffea8df0`) = `0x8b00` vs `MMFM SP,A0,A4,A6,A7` (`ffea8f70`) = `0x00d1`. `0x8b00`
  is the exact bit-reverse of `0x00d1`.
- **The failure that surfaced it:** the boot's string routine at `ffea8df0` does
  `MMTM SP,A0,A4,A6,A7` (`0x8b00`) … `MMFM SP,A0,A4,A6,A7` (`0x00d1`). Pre-fix the core
  read `0x8b00` as regs {A8,A9,A11,A15} and pushed those, so the MMFM popped a code
  address into **A0** (measured `A0<=0xFFEA57B0` at the `ffea8f90` pop, `tb_yunit_derail`).
  That made `ffea9090: JRLS` (after `CMP A10,A0`) fall through where MAME takes it →
  derail to an illegal opcode at `fff0a78a` (cyc 1745583). Post-fix `A0` is the correct
  small count, the JRLS is **taken** (matches MAME), and the boot runs with **no derail
  through 6M cycles** (was: derail at 1.75M).

**Why boot appeared to "work" before:** the code reaching `FFE0F8A0` used mostly
contiguous masks and/or didn't let a mis-popped register reach a compared value, so
all 31 regs still matched MAME at main entry (identical pre/post fix). The non-
contiguous `{A0,A4,A6,A7}` pair in the string routine was the first to route a
mirror-swapped register into a control-flow compare.

**Harness note (pre-existing, fixed here).** Our P0001 reset-vector read means the
core now fetches its initial PC from `0xFFFFFFE0`. The MM unit TBs never initialized
that vector; in their small NOP-filled memories it wrapped to a NOP word, so the
initial PC came up `0x03000300` and (for `tb_mmtm`) skipped the register-load
preamble — a **pre-existing** breakage independent of P0011 (`tb_mmtm` failed
identically on the un-patched core). Fixed by pointing the reset vector at word 0
(`mem[510]=mem[511]=0` in the 512-word TBs; `tb_mmfm`'s vector words were already 0).

**Verification.** `tb_mmtm` (absolute stack layout, 8 regs), `tb_mmfm` (TI-spec
example + round-trip), `tb_mmtm_nflag` all **PASS** under Questa FSE 25.1std; the
integrated boot (`tb_yunit_derail`) runs past the old derail.

**Upstream note.** Real core bug, not Y-unit-specific — offer upstream to birdybro
together with the reversed-MMTM unit vectors (birdybro's round-trip TB used the same
word for push and pop, the exact blind spot that hid this — same family as P0003/P0008).

---

## P0013 — an interrupt taken mid-fetch aborts the fetch → dropped PC push → RETI derail

**Status:** ✅ APPLIED + VERIFIED 2026-07-05. `grep -rn P0013 rtl/`.

**Applied edits (`rtl/core/tms34010_core.sv`):**
- New `fetch_inflight_q` register: set while `CORE_FETCH` holds `mem_req` with no ack,
  cleared on `mem_ack` or on leaving `CORE_FETCH`.
- `CORE_FETCH` interrupt gate: `if (int_take)` → `if (int_take && !fetch_inflight_q)`.
- (`rtl/tms34010_pkg.sv`: only the INT_VEC_* comments were clarified — the vector
  VALUES were already correct; see the false start below.)

**Problem.** `CORE_FETCH` asserts `mem_req` for the instruction fetch and, combinationally
each cycle, diverts to the interrupt-entry sequence if `int_take` is high. If `int_take`
rises AFTER the fetch request was already latched by the memory system (e.g. the display
interrupt firing mid-fetch — newly possible once **P0012** made `INTPEND.DI` asynchronous
to the CPU), the core abandons the fetch and jumps to `CORE_INT_PUSH_PC`. But the memsys
is still finishing the aborted read; its `mem_ack` then lands while the core is in
`CORE_INT_PUSH_PC` driving the return-PC WRITE, so the core mistakes the read-ack for its
write-ack and advances to `CORE_INT_PUSH_ST` — **the PC push is never latched/committed by
the memsys.** The return-PC stack slot keeps its old value (0), the ST push (next word)
commits fine, and `RETI` later returns to `0x00000000` → derail into VRAM.

**Evidence (cycle trace, `sim/tb_yunit_intstate.sv`).** At the derailing interrupt:
`cyc N` CORE_FETCH issues `mem_req` (read `ffe02090`); `cyc N+1` DI pends → `int_take`↑ →
abort to PUSH_PC; `cyc N+2` PUSH_PC drives `@010fff90 <= ffe02090` and sees `ack=1` in the
SAME cycle (that ack is the aborted read's), but `ram[FFF9]` stays `0000`; the following
PUSH_ST (`@010fff70 <= ST`) commits normally (RETI reads ST back correctly). A different
interrupt with the identical SP0 but no mid-fetch collision pushed + returned fine — same
address, different outcome, i.e. a handshake race, not addressing. Post-fix: the in-flight
fetch completes, the instruction executes, the interrupt is taken at the next boundary
(HW-correct), the PC push commits, and the boot runs the interrupt-driven main loop with
**NO derail through 6M cycles** — frame-advances (114) now track render-calls (114) 1:1
(was 6084 vs 18), ~one display interrupt per frame.

**False start (recorded so nobody repeats it):** the derail first *looked* like a wrong DI
vector — the DI vectors to `0xFFFFFEA0`, which I assumed "should" be `0xFFFFFF00" per a
mis-remembered vector map. Changing it hid the derail (routed DI to a benign short handler)
but was WRONG. **MAME `tms34010.cpp check_interrupt()` is authoritative: HI=0xFFFFFEC0,
DI=0xFFFFFEA0, WV=0xFFFFFE80, INT1=0xFFFFFFC0, INT2=0xFFFFFFA0, NMI=0xFFFFFEE0** — exactly
the core's original constants. Reverted; the real bug was the fetch-abort handshake above.

**Upstream note.** Real core bug, not Y-unit-specific — any interrupt that becomes pending
while a fetch is outstanding hits it. birdybro's per-instruction TBs never drove an async
interrupt during a fetch, so it stayed hidden until a real game (P0012) did. Offer upstream.

---

## P0012 — wire the display-interrupt source (INTEGRATION, was upstream Task 0097)

**Status:** ✅ APPLIED 2026-07-05 (integration, not a bug fix). `grep -rn P0012 rtl/`.

**Applied edits (both in `rtl/io/tms34010_io_regs.sv`):**
- Instantiate the vendored `rtl/video/tms34010_video` block, fed by the video-timing
  registers already stored in `io_reg[]` (HESYNC…VTOTAL, DPYINT); it produces
  `dpyint_pulse` (1-clock strobe at the start of the DPYINT scan line).
- In the register `always_ff`, set `INTPEND[INT_DI_BIT]` on `dpyint_pulse` (gated on
  `VTOTAL != 0` so the all-zero reset state doesn't spam it). Kept independent of the
  I/O-write else-if chain so a coincident write to another register can't drop a frame.

**Problem.** The core had **full interrupt-taking machinery** (`int_ctrl`: take when
`ST.IE && (INTPEND & INTENB)`, plus `CORE_INT_PUSH_PC/ST/VECTOR/DONE`) and a complete
`tms34010_video` timing block that emits `dpyint_pulse` — but **nothing instantiated
the video block or connected its pulse to INTPEND**, so `INTPEND.DI` was never set.
Smash T.V.'s main loop is frame-synced: it spins on a RAM flag (`@0x1086760`) that the
**display-interrupt handler** sets each frame (the handler also writes `DPYINT`
`@0xC00000A0` to reschedule and clears `INTPEND` `@0xC0000120`); the main loop clears
the flag and does per-frame work. With no DI ever firing, the flag never set → the loop
spun forever (the post-P0011 "settles into a steady loop" state).

**Evidence (measured, `sim/tb_yunit_intstate.sv`).** At the main loop our sim has
`ST.IE=1`, `INTENB=0x0404` (DINT bit10 + INT2), `DPYINT=0x9a`, `VTOTAL=0x120`,
`HTOTAL=0xfc` — i.e. the game fully programmed the display interrupt and is only
waiting for `INTPEND.DI`. After wiring: `INTPEND.DI` sets ~once per frame
(~72,576-clk period), the CPU **takes the display interrupt**, the handler sets the
flag, and the **main loop advances past its spin and calls the per-frame render**
(`ffeaefc0`) — 18 frames rendered before the new frontier below. MM unit TBs
(`tb_mmtm/mmfm/mmtm_nflag`) still PASS (no regression from the io_regs change).

**Clock-domain note.** The video block is clocked by the io_regs `clk` (CPU domain).
On real HW display timing lives in the VCLK (pixel-clock) domain; since the core is
not cycle-accurate yet, a CPU-clock-driven periodic DI is exactly what the frame-sync
loop needs. Moving it to VCLK is a Phase 6 (HW) concern.

**NEW FRONTIER this exposed — first real exercise of the interrupt/RETI path derails.**
After ~40 interrupts / 18 rendered frames the boot derails: a full-context interrupt
handler epilogue at `ffe0ef80` (`MMFM SP,A0-A14`; `MMFM SP,B0-B5`; `RETI` @`ffe0efc0`)
**RETIs to `0x00020010`** (VRAM garbage). SP does **not** drift at the main-loop top
(rules out a steady stack leak), so this is a bad interrupt return — the core's
`CORE_INT_PUSH_PC/ST` ↔ `RETI` pop, or nested-interrupt handling, is the suspect (this
is the very first time a real game drives the core's interrupt path). NEXT: MAME-diff
the push/RETI stack layout for this handler (dump the words RETI pops as ST/PC vs
MAME); check push order (PC then ST) and the RETI SP arithmetic against the UG.

---

## P0014 — MOVE @SAddr,@DAddr (memory-to-memory absolute field move) not implemented

**Status:** ✅ APPLIED + VERIFIED 2026-07-05. `grep -rn P0014 rtl/`.

**Applied edits:**
- `rtl/tms34010_pkg.sv`: new iclass `INSTR_MOVE_ABS_M2M = 7'd99`; new FSM states
  `CORE_FETCH_IMM2_LO = 6'd39` / `CORE_FETCH_IMM2_HI = 6'd40`.
- `rtl/core/tms34010_decode.sv`: decode `0x05C0`/`0x0DC0` (SETF field-op family,
  `instr[8]` set, sub-op `instr[7:5] == 110`) → `INSTR_MOVE_ABS_M2M`, `needs_imm32`
  (fetch SAddr) + `needs_memory_op`, no register writeback, flags Unaffected.
- `rtl/core/tms34010_core.sv`: second-immediate registers `imm2_lo_q`/`imm2_hi_q`
  (+ `imm2_32`); after `CORE_FETCH_IMM_HI` route ABS_M2M to `CORE_FETCH_IMM2_LO` →
  `CORE_FETCH_IMM2_HI` → `CORE_EXECUTE`; a two-step CORE_MEMORY transaction (step 0
  reads the `mv_fs`-bit field at `imm32`=SAddr into `move_data_q`, step 1 writes it to
  `imm2_32`=DAddr) modelled on `INSTR_MOVE_FIELD_M2M`.

**Problem.** The TMS34010 `MOVE @SAddr,@DAddr` (both operands absolute 32-bit
addresses) was never decoded — the core had the register-indirect M2M and the
single-address abs load/store, but not abs-to-abs. Its 5-word encoding is opcode +
SAddr(2) + DAddr(2). birdybro's 122-instruction set omitted it; the boot never hit it
until real inputs (Phase 4) put the game on its true attract path, where the
**display-interrupt handler** uses it for per-frame palette work
(`MOVE @1086210h,@18103D0h` at `ffe0e480` — a mainram→palette copy).

**Evidence.** With inputs stubbed to 0 the boot ran clean (degenerate state); wiring
real inputs (idle = active-low 0xFFFF, correct DSW) sent the DI handler down the
`CMPI 9Ah`/`JRNE` branch to `ffe0e480`, where the core hit `0x05C0` as an illegal
opcode (`sim/tb_yunit_inputs.sv`, first-illegal @pc=`ffe0e490`… the M2M spans two
words). `unidasm` decodes it as `MOVE @1086210h,@18103D0h`. Post-fix the instruction
executes, the boot runs the interrupt-driven main loop with **no illegal opcode**
(final pc=`ffe0a2e0`, the main loop). MM unit TBs (`tb_mmtm`/`mmfm`/`mmtm_nflag`) still PASS.

**Upstream note.** A real missing TMS34010 instruction, not Y-unit-specific — offer
upstream to birdybro. (The XY-address and F=1 variants share the datapath; F is honoured
via `mv_fs`. Only the abs-to-abs *linear* form is exercised so far.)

---

## P0015 — MOVE *Rs(SOff),*Rd(DOff) (mem-to-mem offset field move) not implemented

**Status:** ✅ APPLIED 2026-07-05 (verification run in flight). `grep -rn P0015 rtl/`.

**Applied edits (mirrors P0014):**
- `rtl/tms34010_pkg.sv`: new iclass `INSTR_MOVE_OFF_M2M = 7'd100`.
- `rtl/core/tms34010_decode.sv`: decode top6 `101110` (`0xB800` F=0 / `0xBA00` F=1;
  `[9]`=F, `[8:5]`=Rs, `[4]`=file, `[3:0]`=Rd) → `INSTR_MOVE_OFF_M2M`; `needs_imm16`
  + sign-extend (SOff), `needs_memory_op`, no writeback, flags Unaffected.
- `rtl/core/tms34010_core.sv`: `CORE_FETCH_IMM_LO` routes this iclass to
  `CORE_FETCH_IMM2_LO` (fetches the 16-bit DOff into `imm2_lo_q`; exits straight to
  EXECUTE — no HI word, unlike P0014's 32-bit DAddr); two-step CORE_MEMORY: step 0
  reads the `mv_fs` field at `rf_rs1_data + sext(SOff)` into `move_data_q`, step 1
  writes it to `rf_rs2_data + sext(DOff)` (`imm2_off_sext`). Pointers unchanged.

**Problem.** The TMS34010 `MOVE *Rs(SAddr),*Rd(DAddr)` — memory-to-memory with two
signed 16-bit bit-displacements (3-word encoding: opcode + SOff + DOff, SPVU001A
12-142) — was never decoded. Same family as P0014's abs-to-abs: birdybro implemented
the offset store (`0xB000`) and load (`0xB400`) but not the `0xB800` M2M form.

**Evidence.** THE COIN PATH USES IT: with Phase-4 inputs wired, inserting a coin
(IN1 bit0 low — read by the game as the upper half of a 32-BIT read at 0x01C00000
spanning {IN1,IN0}, which is why no absolute IN1-address reference exists for the
scan) triggers the coin handler: two sound-latch writes (`0xFD50`, `0xFF50` at
`ffe61220`/`ffe612b0` — the coin sound), then an ILLEGAL OPCODE at `ffe61000`:
`b800 0010 0020` = `MOVE *A0(10h),*A0(20h),0` (unidasm), a 32-cycle-later derail
(`tb_yunit_state`, cyc 24,537,864). Post-fix run in flight: expect the coin handler
to complete (no illegal) and post-coin CMOS credit/audit writes.

**Upstream note.** Real missing TMS34010 instruction, not Y-unit-specific — offer
upstream to birdybro together with P0014 (the two missing MOVE M2M forms).

---

## P0016 — external interrupt pin LINT1 wired (DMA-done -> blit-queue pump)

**Status:** ✅ APPLIED + VERIFIED 2026-07-05. `grep -rn P0016 rtl/`.

**Applied edits:**
- `rtl/core/tms34010_core.sv`: new input port `lint1_in` (external LINT1 pin level),
  passed to `u_io_regs`.
- `rtl/io/tms34010_io_regs.sv`: new input `lint1_in`; INTPEND.X1P (bit 1) is a live
  MIRROR of the pin (per the 1988 UG §8.3 X1P reflects the pin and is not clearable
  by writing INTPEND) — OR-folded into both the `intpend_o` tap and CPU reads of
  INTPEND. The mirror uses `(lint1_in === 1'b1)` so the ~99 legacy core TBs that
  leave the new port unconnected ('z) keep working unchanged (unconnected = not
  asserted; synthesis treats === as ==).
- Wrapper `rtl/yunit/yunit_memsys.sv`: new output `int1` = `yunit_dma.blit_irq`
  (which has implemented the exact MAME semantics since Phase 0: SET on blit
  completion, CLEARED by any DMA COMMAND write — midyunit_v.cpp dma_callback
  370-374 `set_input_line(0, ASSERT_LINE)` / dma_w 433 `CLEAR_LINE`). 20
  integrated TBs wire memsys.int1 -> core.lint1_in.

**Problem.** The Y-unit game's per-frame drawing is a blit QUEUE pumped by the INT1
ISR (vector 0xFFFFFFC0 -> `ffe00000`): the ISR writes one queued blit to the DMA
registers; when the blitter finishes, the HARDWARE asserts LINT1; the ISR pumps the
next blit; the final COMMAND write clears the line. The 2026-07-04 measurement
"Smash T.V. is poll-driven, no interrupts needed" was TRUE for the POST/self-test
(which polls COMMAND bit15) but WRONG for the game proper. With no LINT1 wiring the
title task submits exactly ONE blit and then yields forever waiting for the pump.

**Evidence (measured).** The boot's cooperative scheduler is fully healthy (walker
probe: list walk + JUMP-A7 dispatch verified; BOTH tasks entered — title task
`fff596f0`, service task `ffeaf490`). The title task ran its VRAM clear (183,958 CPU
VRAM writes), drew ONE item — a single orange line = the top strip of the version-
info rectangle (confirmed by the cabinet owner: the real game shows an orange
version box after ROM checks, then high scores) — then parked at resume `fff59890`
re-sleeping forever. All VRAM activity stops at ~6M cycles; the screen is pixel-
static through 400+ frames, a coin, and START. GOs/blits: none after the first.
MAME's `dma_callback` names the missing hardware: DMA-done asserts input line 0.

**VERIFIED (tb_yunit_state, 32M cycles).** With LINT1 wired the blit pump runs and
THE GAME PLAYS END-TO-END: screens advance (frame dumps now differ per phase), coin
→ coin sound + credit, START → game-state `@10865A0` 0x30→0x10→0x18 (GAME), and the
post-START frame shows REAL GAMEPLAY (player sprite, HUD/score panels matching
MAME's arena layout, weapon/prize icons) with the CPU actively in the pump ISR.
No illegal opcodes. All regression TBs PASS (the ~99 legacy core TBs run unchanged
with the pin unconnected, thanks to the === guard).

---

## P0017 — BTST K bit-index field is one's-complemented (CORRECTNESS: every BTST K tested the wrong bit)

**Status:** ✅ APPLIED + VERIFIED 2026-07-07 (UMK3 Wolf boot bring-up). `grep -rn P0017 rtl/`.

**Applied edit:** `rtl/core/tms34010_decode.sv` (BTST K decode arm) — complement
the 5-bit K field before it drives the `1 << k5` test mask:
```
decoded.k5 = ~instr[9:5];   // TI 1's-complement bit-index field (was: instr[9:5])
```

**Problem.** On the TMS34010 the **constant** bit-test `BTST K, Rd` stores the
**one's complement** of the bit number in its 5-bit K field (bits[9:5]); the tested
bit = `(~instr[9:5]) & 31`. birdybro's decoder took the field literally
(`k5 = instr[9:5]`), so the core built its `1 << k5` mask around the WRONG bit and
set `Z` from the wrong bit of `Rd` — **every `BTST K` in every game tested the
complement bit.** (The register form `BTST Rs, Rd` uses the runtime `Rs[4:0]` value
directly and is NOT complemented — it was already correct; only the K-form field is
inverted in the instruction word. Same encoding-quirk family as P0003/P0008.)

**Evidence (real ROM + MAME, authoritative).** The UMK3 warm-CMOS boot's PIC status
poll (`FFBBEC80`) is:
```
FFBBEC80: MOVE @187FFC0h,A0   ; read io_r case4 status word (pic_status<<12 | snd_stat)
FFBBECB0: BTST Ch,A0          ; opcode 0x1E60 — test bit 12 (unidasm: "BTST Ch,A0")
FFBBECC0: JRNE FFBBED10h      ; exit poll when bit12 set (RETS)
FFBBED00: DSJS A1,FFBBEC80h   ; else spin A1=0x1E8480 times
```
unidasm decodes `0x1E60` as `BTST Ch,A0` = **bit 12**; the raw field
`instr[9:5] = 0x13 (19)`, and `~19 & 31 = 12`. Pre-fix the core tested bit **19**.
Two-sided DUT tap at the JRNE (warm-CMOS boot-blit TB, PIC status stub asserting
bit12): `A0 = 0x00001000` (bit12 set — the io case4 read landed correctly) but
`ST = 0x20000830` → **ST.Z = 1** (AND of A0 with `1<<19` = 0). JRNE (branch-if-NE,
Z=0) therefore fell through → `DSJS` spun forever → the boot never left the io-poll
(`max_pc` pinned at `ffbbed00`). Post-fix the mask is `1<<12`, `A0 & 0x1000 ≠ 0`
→ Z=0 → JRNE taken → the poll releases.

**Measured advance (the fix's proof).** UMK3 warm-CMOS boot-blit TB
(`sim/tb_wolf_boot_blit.sv`, `run_questa_wolf_blit.sh`):
- Before P0017: `retired_pcs=833350 max_pc=ffbbed00 final_pc=ffbbec80` (spinning in
  the PIC poll — `NO blit`).
- After P0017: `retired_pcs=1247005 max_pc=ffbbed10 final_pc=ffba6230` — **max_pc
  advances PAST `ffbbed00` to the poll-exit RETS**, +414k retired instrs, and the
  boot runs on into a new region (`ffba6xxx`, a `MOVI 5A5A5A5Ah` / `SLA` / `ADDC` /
  `DSJS B14=0x8000` RAM-pattern/checksum loop — the next frontier, not a spin).

**Why boot appeared to "work" before:** like P0003/P0008, a wrong `BTST K` produces
a wrong `Z` flag, not an illegal opcode, so PC rarely derails outright. The
fresh-CMOS boot-smoke gate (`run_questa_wolf_boot.sh`) still PASSES **8000/8000**
with this fix — its first 8000 golden instrs reach the same io-poll but never see
`bit12=1` (fresh CMOS never releases it), so the corrected `BTST K` changes no
branch on that path. The bug only surfaces once a `BTST K` gates control flow on a
bit that actually differs (the warm-CMOS PIC poll).

**Upstream note.** Real core bug, not Wolf/UMK3-specific — offer upstream to
birdybro with a corrected `BTST K` unit vector (birdybro's per-instruction TB
almost certainly passes the un-complemented field, the same blind spot that hid
P0003's ANDI and P0008's SUBI/CMPI).

## P0023 — video-timing counters clocked at the CORE clock, not the dot clock (DERAIL CANDIDATE + VCOUNT hang): fork-inherited from Smash TV

**Status:** ✅ APPLIED (proven CORRECT) 2026-07-10 (UMK3 Wolf boot bring-up). Core-side ports + TBs checkpointed in `24ea830` (harness revival commit); the `wolf_top` `ce_pix` wiring that DRIVES them = this completion commit (24ea830 alone leaves `ce_pix` unconnected → video full-rate → bug back). **NOT YET proven to CURE the cab derail — see caveat.**

**Applied edit (two related sub-fixes, one coherent patch):**
1. `rtl/video/tms34010_video.sv` — new `input ce` (dot-clock enable); all counters (HCOUNT/VCOUNT advance, DPYINT strobe) gated on `ce`. DPYINT now fires ONCE PER FRAME at the DPYINT scan line.
2. `rtl/io/tms34010_io_regs.sv` — new `input ce_pix` → `u_video.ce`; LIVE hcount/vcount routed to CPU reads (rdata mux for IO_IDX_HCOUNT/VCOUNT), replacing the dead stored io_reg.
3. `rtl/core/tms34010_core.sv` — new `input ce_pix` + `.ce_pix` on the io_regs instance.
4. `rtl/wolf/wolf_top.sv` (THIS completion commit) — `.ce_pix(ce_pix)` into `u_core`.

**Problem.** birdybro's `tms34010_video` was instantiated on the 96 MHz CORE clock with no enable, though it is DESIGNED for VCLK (the ~8 MHz dot clock). Two consequences, both fork-inherited from Smash TV (correct there, WRONG for UMK3/NBA):
- DPYINT fired at 96e6/(506*289)=656 Hz instead of 8e6/(506*289)=54.7 Hz — EXACTLY 12x too fast (96/8).
- CPU reads of VCOUNT/HCOUNT returned the dead stored io_reg (=0), not the live counter. NBA/UMK3 `display_blank` (BB.ASM) spins on VCOUNT with IRQs disabled → dead VCOUNT = guaranteed hang.

**Gospel.** PIXEL_CLOCK = 8_MHz_XTAL; `screen.set_raw(8MHz, htotal=506, vtotal=289)` → 54.7 Hz (mame-gospel/midway/midwunit.cpp:625,647). HCOUNT=IO idx 0x1C, VCOUNT=0x1D (tms34010_pkg.sv). ce_pix = clk_sys/12 = 96/12 = 8.000 MHz (Arcade-SmashTV.sv:189-191) = MAME PIXEL_CLOCK exactly.

**Verification.** `tb_video_ce_rate` (NEW): counters HOLD off-ce, exactly 1 DPYINT/frame, clk-spacing = K*(HTOTAL+1)*(VTOTAL+1); mutation (ungated) → FAIL. `tb_vcount_read` (NEW): `display_blank` VCOUNT-spin TERMINATES + VCOUNT sweeps; mutation (stored io_reg) → FAIL (hangs). Regression: dma 160/160, video 51/51, boot-smoke 8000/8000 all green.

**CAVEAT (honest, per the adversarial verifier).** Proven-correct for two REAL bugs, but NOT proven to CURE the cab derail. The verifier measured IE=0 (global int disable) + VTOTAL=0 across the ENTIRE simulatable boot window → the DI never fires in sim (pre OR post fix); the "DI derails during init" story needs the game's later `eint`, past the golden's reach; an earlier sim hunt reached attract WITHOUT derailing. The cab is the only oracle. Shipped because the fixes are correct regardless of the derail outcome.

**Cross-fork (Smash TV).** Same fork-inherited bug (yunit_top instantiates tms34010_core with ce_pix unconnected). Port: apply the same video/io_regs/core edits + thread ce_pix through yunit_top. STV frame-sync only needs a periodic DI so it should keep working; VCOUNT/HCOUNT become live. Verify per the relay protocol before landing on STV.

---

## P0025 — MOVE @SAddr,*Rd+ missing (NBA Hangtime D60E illegal opcode)

**Status:** APPLIED + UNIT-VERIFIED 2026-07-18; cabinet validation pending.

**Problem.** The core did not decode the TMS34010 absolute-to-indirect
postincrement field move. The Hangtime cabinet therefore stopped at a valid ROM
instruction while traversing/deleting an object, producing the security-screen
diagnostic capture:

```
first illegal PC = FF806CF0
opcode           = 0000D60E
next PC          = FF806D00
```

The next PC is exactly one 16-bit word (+0x10 bit address) after the opcode,
which proves the three displayed values belong to one rejected fetch.

**Three-way instruction proof.** This is not a guessed opcode or bad SDRAM word:

1. The verified Hangtime L1.3 program image contains `D60E` at word index 1743,
   exactly `(FF806CF0-FF800000)/0x10`.
2. MAME disassembles the official ROM sequence as:
   `FF806CF0: D60E 2060 0100  MOVE @1002060h,*A14+,1`.
3. Original Midway source `nba-hangtime/BACKUP/CODE113L/NDSP1.ASM`, routine
   `obj_delc`, has the matching line `move @OFREE,*a14+,L` immediately after
   unlinking the object from the active list and before updating `OFREE`.

The TI 1988 User's Guide page 12-155 independently specifies the word pattern
`110101 F 0000 R Rd`, two following address words (low then high), execution
`field at SAddress -> *Rd; Rd + field size -> Rd`, and N/C/Z/V Unaffected.
`D60E 2060 0100` matches it bit-for-bit with F=1, A-file, Rd=A14.

**Applied edits.** New `INSTR_MOVE_ABS_M2M_POST` class; strict decoder match
including fixed bits[8:5]=0000 (top6 is also used by EXGF); normal imm32 source
fetch; existing two-step field-memory sequencer reads `imm32` into
`move_data_q`, writes at `rf_rs2_data`, then writes back `Rd + mv_fs_ext`.

**Verification.** `tb_move_abs_m2m_post` executes literal Hangtime words
`D60E 2060 0100` with FS1=32 and checks: read @01002060, write at the original
A14, both size 32, exact data copy, A14+32, unchanged ST, no illegal flag, and
retirement into GETST. PASS with zero simulator warnings. `tb_exgf` PASS proves
the shared top6 did not steal EXGF. Full RTL compile lint clean.

The macro-correct Hangtime image (`NBA_HANGTIME=1`, `USE_DDR3_GFX=1`,
`USE_DDR3_VRAM=1`, `DIAG_ILLEGAL=1`) was fitted with Quartus seed 5. Fitter,
TimeQuest, and assembler completed with zero errors. All four timing corners
pass; worst setup slack is +0.142 ns. The locked build-input manifest checks
clean and the packaged RBF SHA256 is
`1A172B40F024A66117DFD9CFDC50369B4463A06067379FA6865A0BE42994734D`.

**Verdict.** This is a real, observable TMS34010 RTL deficit. It explains this
specific Hangtime illegal stop exactly. It does not by itself prove that all
later Hangtime or UMK3 sprite defects are fixed; keeping the illegal-opcode
cabinet diagnostic enabled will expose the next unsupported instruction, if any.

---

## P0026 — MOVB offset-to-offset missing (NBA Hangtime BC08 illegal opcode)

**Status:** APPLIED + UNIT/TRACE-VERIFIED 2026-07-18; cabinet build pending.

**Problem.** After P0025 let Hangtime enter the game, the cabinet diagnostic
latched `PC=FF920CB0`, opcode `BC08`, next PC `FF920CC0`. This is another valid
TMS34010 instruction that the RTL deliberately left unimplemented.

**Three-way instruction proof.** The official ROM words are
`BC08 0067 00F7`; MAME disassembles them as
`MOVB *A0(67h),*A8(F7h)`; original Midway `PLYR3.ASM` says
`movb *a0(ICTRL+7),*a8(OCTRL+7)` with ICTRL=0x60 and OCTRL=0xF0.

**Applied edits.** A strict top7 `0xBC00` decode selects the existing
offset-to-offset two-step memory copy and asserts `force_byte`. The core fetches
both signed offset words, reads eight bits at `A0+0x67`, writes them at
`A8+0xF7`, and leaves pointers/status unchanged.

**Verification.** `tb_movb_off_m2m` executes the literal Hangtime sequence and
checks both exact addresses, transaction order and size, byte value, unchanged
A0/A8/ST, retirement, and no illegal flag. The legacy `tb_movb` remains green;
RTL lint is clean. A 127,105,289-instruction MAME trace covering 8,844 unique
ROM PCs reports no remaining reachable instruction the updated decoder rejects.

**Verdict.** BC08 is a real CPU compatibility fix needed by Hangtime player
control code. It is not the root cause of the earlier purple transition salad:
the purple DMA queue runs before this PC is first reached. The independent
framebuffer publication fence addresses that reproduced video failure.

---

## P0027 — VRAM shift-register-transfer (SRT) semantics missing: DIRQ page erase writes 1 pixel instead of a 512-word row

**Status:** ✅ APPLIED 2026-07-19 (RTL/simulation; marked `P0027`/`SRT` in-source;
Phase 2 memsys wiring pending). Verify with `tb_srt_page_erase` + the external
cross-diff vs `sim/build/srt_golden/` (see Verification).

**Problem.** NBA Hangtime / UMK3 (Wolf-unit) erase the hidden framebuffer page
every display IRQ with VRAM shift-register-transfer cycles (game source
`MAIN.ASM:632-735`): DPYCTL=0x6810 sets SRT (bit 11), `pixt *a2,a2`
(a2=0x1FE000) latches VRAM rows 510/511 into the shift register, then `FILL L`
(PSIZE=16, DPTCH=0x2000, DYDX=[127,1], DADDR=0/0x100000) issues 127 pixel
writes that each become a 512-CPU-word register-to-memory row transfer. The
core had ZERO SRT handling: the FILL wrote 127 literal 16-bit pixels, so the
hidden page never erased (sprite trails / garbage on the erased page).

**Evidence (gospel, MAME 0.280).** `34010gfx.hxx:1809-1814` (FILL's own DPYCTL
bit-11 check -> `shiftreg_w`), `:223-230` (`shiftreg_w` DISCARDS the data
operand, calls `from_shiftreg` at the write's address), `tms34010.cpp:937-967`
(`set_pixel_function` reroutes PIXT/DRAV/LINE pixel ops when SRT=1),
`34010ops.hxx:242-251` (`PIXT_IR` -> `RPIXEL`), `midtunit_v.cpp:330-339`
(`to/from_shiftreg` = memcpy of 2*512 u16 entries at the RAW address, entry
index bitaddr>>3 = 512 CPU words at word index bitaddr>>4, no row alignment).
TI 1988 UG: SRT semantics p114, PSIZE=16 note p252, bulk-init recipe
pp217-218. Measured pre-fix: `tb_srt_page_erase` dumps byte-identical to the
`--no-srt` mutation golden (0 tokens) and 305,840 tokens off the real golden,
localized to the erase rows [0-253, 256-509].

**Fix (sideband, not core-sequenced loops).** The core exposes SRT as sideband
memory operations: new `mem_srt` output on `tms34010_core`, asserted WITH
`mem_req` when DPYCTL.SRT=1 converts a graphics PIXEL access:
- `mem_srt && !mem_we` = "latch row": memory system copies 512 consecutive
  16-bit words at word index (mem_addr >> 4) into an internal row buffer;
  rdata returns the FIRST latched word (MAME `read_pixel_shiftreg` returns
  `m_shiftreg[0]`).
- `mem_srt && mem_we` = "row transfer": memory system copies the row buffer to
  512 words at word index (mem_addr >> 4); write DATA DISCARDED.
Both ack like normal ops (the core blocks on ack -> FILL self-paces). Raw
addresses, >>4, no extra row alignment. DPYCTL taps out of `u_io_regs` via a
new `dpyctl_o` port; `DPYCTL_SRT_BIT=11` in the pkg. Converted sites: PIXT
loads (`force_pixel` MOVE_FIELD_LOAD reads), PIXT stores + PIXT M2M
(force_pixel write / both M2M steps), FILL writes, DRAV writes. RMW dest
READS of FILL/DRAV/PIXT-store stay UNCONVERTED (gospel FILL under SRT issues
only the shiftreg write; converting the read would clobber the latched row) —
timing-only extra read, documented in assumptions.md A0032. PIXBLT and LINE
pixel accesses are NOT converted (A0032: the only game SRT site is
MAIN.ASM:638 PIXT+FILL). Ordinary MOVE/field accesses and instruction fetches
never convert. `sim_memory_model` gained an OPTIONAL `mem_srt` input
implementing latch/row-write (512-word buffer), fully guarded by
`(mem_srt === 1'b1)` so the 100+ legacy TBs that omit the port are
bit-identical to before.

**Verification.** `tb_srt_page_erase` (real core, preseeded 512-row VRAM, two
DIRQ frames + DMA overlay pokes) dumps are now BYTE-IDENTICAL to the blind
independent golden `sim/build/srt_golden/` (0 differing tokens on
vram_final.hex / scan_p0.hex / scan_p1.hex) and DIFFER from every mutation
golden (`no-srt` 305,840, `sr512` 153,102, `wrong-page` 15,990, `zero-fill`
306,206 tokens) — the gate exercises the change both ways. Full 122-TB suite
re-run under ModelSim ASE 17.0: identical pass/fail set to the pre-change
baseline (121 PASS; `tb_addc_subb` FAIL pre-existing in both runs).

**Phase 2 note.** `wolf_top.sv` does not yet consume `mem_srt` (left
unconnected there); the real memsys (wolf_mem / stv_vram_ddr_top) must
implement the same latch/row-transfer contract against SDRAM/DDR3 rows.
