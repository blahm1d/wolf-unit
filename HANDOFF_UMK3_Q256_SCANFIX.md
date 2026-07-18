# UMK3 Q256 Scan-Fix Handoff

## Mission

Continue the Wolf Unit sprite investigation from the fitted `Q256_SCANFIX`
candidate. Do not restart from an old CE, DCS-only, queue-only, or pre-character
RBF. The immediate cabinet question is whether preventing a cold scan-row fill
while framebuffer writes remain posted removes the persistent sprite/background
holes and smearing.

Worktree and branch:

- `D:\deck\fpga\umk3\_codex_sprite_diag`
- `codex/umk3-sprite-diagnosis`
- Recoverable parent checkpoint: `281b697 checkpoint: fit UMK3 DCS with Q256 sprite queue`

Current matched artifacts, after final assembly:

- `releases/Arcade-UMK3_Q256_SCANFIX.rbf`
- `releases/Arcade-UMK3_Q256_SCANFIX.mra`
- RBF SHA256: `338F6AB725720F1FC7FB7BE1CE9179A4DBDE8F153C8165B26B958CDA1FC8296E`
- MRA SHA256: `09CD517FE4A6A7D0A80B7FE69A699CCFDC9E13724B8D9C6724F82A88FB933EA5`

Never test this RBF with an older MRA. The MRA must contain UMK3 program ROM,
graphics ROM, and DCS ROM index 2 and must name
`Arcade-UMK3_Q256_SCANFIX` in its `<rbf>` element.

## Cabinet Symptoms

- Fighter biography portraits lose rectangular components, often along the side
  entering the screen. Kitana's portrait is a clear example.
- Kitana, Jax, Jade, and Reptile can lose the left portion of their animated idle
  sprites on character select.
- Moving/parallax background components pop, disappear, or expose smeared fighter
  pixels. Stable floor/background planes render cleanly and do not smear fighters.
- Animated stage layers are often absent or incomplete: flames, clouds, papers,
  medallion/glow layers, and other moving background components.
- Choose Your Destiny tower components can disappear when their first row crosses
  the top edge instead of remaining partially visible.
- The exact missing portrait is not deterministic. Jade rendered completely once,
  but Kitana could be incomplete in the first biography slot. Do not assume a fixed
  attract-order sequence.
- Adding working DCS did not produce further sprite degradation.

## Facts Already Proven

The game is not simply failing to issue the portrait commands:

- Kitana's biography portrait is six distinct compressed blits. They have separate
  source ranges, sizes, placements, and bit depths.
- The captured Kitana transition contains all 28 frame blits and emits all 122,037
  expected framebuffer writes.
- The replay framebuffer hash is exactly `d6dd9e257ca4d44b`, matching the MAME-derived
  oracle.
- The replay completes in 520,828 clocks with 941,512 clocks of physical-frame
  margin and 61,625 clocks under the stricter Wolf timing model.
- A production attract/DCS run accepts all 198/198 setups, emits 150,546 writes,
  performs 927 DCS reads, reaches queue high-water 119/256, reports no overflow,
  and retains 39,754 clocks of physical-frame margin.
- Boot-to-Kitana capture recorded 192,928 GO writes. Double-zero DMA kills occur
  only in startup frames 0, 3, and 171, not near the biography.

These results demote bad ROM assembly, a permanently missing rotation/alpha flag,
simple command loss, and raw frame-time exhaustion. They do not prove the physical
DDR framebuffer seen by scanout is coherent.

## Fix Under Test

The leading reproduced failure is a posted-write/scan-cache race in
`rtl/sdram/stv_vram_ddr_top.sv`.

The HPS DDR bridge can accept a framebuffer write before the new pixel physically
lands in DDR. The old path invalidated a cached scan row when the write started. A
cold scan fill could then occur after that one invalidation but before DDR changed,
cache the old row, and display stale pixels for the rest of the row. This matches
the history- and motion-dependent holes better than a fixed clipping equation.

`Q256_SCANFIX` adds:

- `SCAN_POSTED_GUARD=2047`, about 25.6 microseconds at 80 MHz;
- four independent guards for the complete 19-bit, 1024-row Wolf VRAM contract;
- exact 256-row region selection from the transaction latched in the persistent
  DDR agent;
- endpoint coverage when a burst crosses rows 255/256, 511/512, or 767/768;
- scan-fill blocking only for the region being scanned, avoiding global starvation;
- all-region protection while a DDR transaction orphaned by core reset still drains;
- the existing 255-cycle A/C forwarding guard remains unchanged.

This is a cabinet hypothesis, not proof that 2047 clocks is a physical DDR commit
bound. Avalon acceptance and `tst_busy` completion are not necessarily a memory
commit acknowledgement.

## Verification Completed

`sim/run_ddr3.sh` passes the baseline and kills mutations that remove each part of
the fix. The behavioral failures are real stale pixels, not only internal counter
differences:

- no scan guard: scanout returns old `0x7200` instead of golden `0x7E13`;
- first-region-only boundary tracking: stale pixels return on rows 256, 512, and 768;
- no reset-orphan hold: row 17 returns old `0x7500` instead of `0x75E1` after
  2500 cycles of bridge backpressure plus an 1800-cycle posted tail;
- a global guard starves visible scanout under unrelated-region writes;
- partial C writes, A-side CPU writes, C bursts, all boundaries, and upper workspace
  regions pass with the four-region implementation.

Other passing regressions:

- `sim/run_wolf_vram_aba_partial.sh`
- `sim/run_wolf_video_ddr_pageflip.sh`
- `sim/run_wolf_video_matrix.sh`: 51/51
- Kitana biography rank-4 replay
- production attract plus DCS contention replay

Fit and all-corner TimeQuest are clean for seed 4:

- ALMs: 29,919 / 41,910 (71%)
- Registers: 27,954
- Memory bits: 3,153,521 / 5,662,720 (56%)
- RAM blocks: 411 / 553 (74%)
- DSP blocks: 49 / 112 (44%)
- Worst setup: +0.345 ns
- Worst hold: +0.115 ns
- Worst recovery: +4.379 ns
- Worst removal: +0.410 ns
- Worst minimum pulse width: +1.122 ns

Final assembly completed with zero errors and zero warnings. The input manifest
passed before and after assembly, the RBF is newer than the accepted STA report,
and the raw assembler output and release RBF are byte-identical.

HQ2x, normal DDR graphics, normal DDR VRAM, `wolf_dcs_board`,
`wolf_dcs_ddr_top`, and `PCM_STREAM=1` are present. DCS was audible in the parent
cabinet build. Earlier low/slow pitch was corrected to a 32 MHz execution cadence
and exact 31.25 kHz DAC rate; do not trade video correctness for a DCS feature cut.

## Cabinet Test

Confirm the exact RBF/MRA hashes first. Then observe at least two attract loops and
actively move left/right during fights. Record:

1. Kitana/Jade biography component completeness across randomized order.
2. Left halves of Kitana/Jax/Jade/Reptile select-screen idle animations.
3. Animated/parallax stage components and whether fighter smear remains confined
   to missing background regions.
4. Choose Your Destiny tower clipping while rows move above the top edge.
5. DCS music/effects and pitch.
6. Disk/user LED queue telemetry.

Classify the result as solved, materially improved, or visually unchanged. A single
complete Jade portrait is not sufficient proof.

## If It Works Or Partially Works

Keep the four-region structure. Do not collapse it to a global guard. If the result
is improved but intermittent, replace the fixed 2047-clock estimate with a real
commit-qualified fence or conservatively extend only the affected-region lifetime.
Prove any new bound against randomized bridge latency before another RBF.

## If It Is Visually Unchanged

Do not return to queue-depth or generic bandwidth tuning. Execute these stages in
order, with one evidence-backed hardware build after each architectural stage.

### Stage 1: Replace The Timer With A True Publication Fence

The current guard begins when the persistent agent reports the write transaction
finished, but that event may still precede physical DDR visibility. First establish
or create an event that means scan reads can observe the write. Preferred designs:

- retain dirty-region state until a bridge-level write-response/idle condition that
  is proven to include physical publication;
- if the interface provides no such response, issue an ordered readback/fence after
  the final write and clear only after that read completes;
- alternatively keep a write-through row shadow for dirty visible rows and source
  scan pixels from it until DDR readback confirms publication.

Add a mutation where acceptance and physical landing are separated by more than
2047 clocks. The timer design must fail and the commit-qualified design must pass.

### Stage 2: Audit Source Fetch Accounting Under Variable Latency

If a true publication fence does not change the cabinet, the next leading theory is
a dropped, duplicated, or prematurely consumed graphics response in the compressed
blitter. Add request, response, and decompressor-consume sequence numbers and prove:

- every accepted source request produces exactly one consumed response;
- no compressed token advances without valid source data;
- a stall cannot overwrite lookahead state;
- source burst boundaries and skip runs cannot retire a component early.

Run the six Kitana blits and the full attract trace with randomized request stalls,
response gaps, and simultaneous DCS traffic. Compare the ordered destination-write
stream and final hash to the MAME oracle, not only the number of completed commands.

### Stage 3: Audit Partial Destination Writes And Completion

Skip-compressed edge components use masked/partial writes. Prove that two writes to
the same destination word cannot merge against stale DDR data or retire out of
order. Add a destination scoreboard or write-combining entry keyed by word address.
Declare a blit complete only after:

- all source tokens are consumed;
- the destination combiner is empty;
- every queued framebuffer write has retired;
- the publication fence has completed.

Mutation tests must expose stale partial merges, same-word A/C hazards, and early
completion before a new Quartus build is justified.

### Stage 4: Pipelined Blitter Redesign

If the existing control path cannot satisfy those invariants cleanly, redesign it
without changing software-visible Wolf DMA semantics:

- ordered command FIFO retaining the game's six separate portrait calls;
- burst-oriented graphics prefetch FIFO;
- stall-proof decompressor that advances only on explicit valid/ready handshakes;
- destination write combiner/queue with strict command ordering;
- completion/IRQ only after ordered write retirement and framebuffer publication.

Do not literally combine Kitana's six calls into one game-specific blit. Coalesce
adjacent ROM reads and framebuffer writes internally while preserving clipping,
palette, transparency, bit depth, command order, DGO, and IRQ behavior.

Use MAME's `midtunit_dma_r/w` behavior, the real UMK3 command ledger, and NBA
Hangtime assembly as oracles. MAME gives draw semantics and command order; it does
not expose hidden ASIC cycle timing, so latency policy must be proven locally.

## Lower-Confidence Paths

Only revisit clipping/sign extension after the publication and handshake paths are
disproved. A fixed off-screen clipping bug should be deterministic, while these
failures vary with history and can occasionally render completely. Wolf Unit also
does not appear to have an independent hardware alpha sorter: software command order
plus skip-compressed transparency creates the visible layering. Apparent sorting
errors can therefore be stale or late framebuffer publication.

## Build And Release Discipline

- Output database: `output_files/q256_scanfix`
- Quartus revision: `Arcade-SmashTV`
- Accepted seed: 4
- Never run two Quartus fits/assemblers concurrently.
- Before assembly, check `build_syn/hw_inputs.sha256`, fit/STA freshness, and all
  five TimeQuest categories.
- Delete or reject stale RBFs before every build; require raw/release byte equality.
- Stage only the focused UMK3 files. The worktree also contains unrelated Hangtime
  artifacts from another task; do not revert or commit them.

The expanded DCS/Hangtime inheritance notes remain in
`HANDOFF_NBA_HANGTIME_DCS_UNDER_BUDGET.md`.
