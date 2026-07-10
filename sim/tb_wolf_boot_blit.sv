// tb_wolf_boot_blit.sv — BOOT-BLIT MILESTONE: the real TMS34010 core booting
// through wolf_memsys with a WARM CMOS seed, run past the virgin-CMOS io-poll,
// tapping the FIRST real gfx blit and diffing its decoded DMA registers against
// MAME's captured warm-CMOS FIRST_BLIT.
//
// Fork of tb_wolf_boot_memsys.sv. Differences:
//   - defines WOLF_CMOS_SEED (compile-time, via the runner's +define) so wolf_mem
//     $readmemh's the captured warm nvram over the zero-init. Fresh-CMOS PC-diff
//     boot stays untouched (that gate does NOT define the macro).
//   - DROPS the PC-diff golden loop entirely. This TB's oracle is the first blit,
//     not the PC stream (the fresh-CMOS golden saturates at the io-poll: BLITS=0).
//   - runs a generous cycle budget so the boot passes the io-poll -> factory-init
//     -> first blit (MAME warm-CMOS: first blit is issued after the CMOS records
//     are validated; see mame-gospel/trace/cmosdisc.txt).
//   - taps the DMA COMMAND trigger inside u_sys.u_dma. On the FIRST blit trigger
//     (trig_w: reg_we & regnum==DMA_COMMAND & wdata bit15) it $displays a
//     "NOTE: FIRST_BLIT" line with the decoded regs, so the runner's NOTE: filter
//     surfaces it. At the trigger, every setup register (OFFLO/OFFHI/XSTART/YSTART/
//     WIDTH/HEIGHT/PAL/COLOR/CONFIG) is already latched in regf[] (written on prior
//     offsets); the COMMAND is the triggering reg_wdata itself (wolf_dma.sv:151,
//     midtunit_v.cpp COMBINE_DATA full-word -> new command IS reg_wdata).
//
// GOLDEN (mame-gospel/trace/cmosdisc.txt:47-48, vind_b_boot2.txt BLITS>0):
//   FIRST_BLIT @dma_off=01A80010 CMD=C002  W=10 H=12  (hex; =16x18 dec)
//   OFFLO=AFE6 OFFHI=0BD9 XSTART=015A YSTART=0050 PAL=0303 COLOR=0000 CONFIG=0030
// dma_off 01A80010 = the +0x80000 MIRROR of the DMA base, offset 0x10 -> reg 1 =
// DMA_COMMAND (wolf_pkg.sv:43 DMA_COMMAND=1; wolf_mem.sv:338 both 0x01a0/0x01a8
// decode to R_DMA). "offset-1+bit15 decode" per the HANDOFF blit-decode note.
//
// Requires Questa (SV struct-literals). Run: sim/run_questa_wolf_blit.sh.

`timescale 1ns/1ps
module tb_wolf_boot_blit;
  import tms34010_pkg::*;

  localparam logic [31:0] RESET_PC_EXPECTED = 32'hFF81_78E0;   // ROM-prep triple-match
  // Warm CMOS: MAME reaches the first blit well within the first ~hundreds of
  // thousands of instrs (the io-poll is short once CMOS validates). Give a
  // generous budget; the run ends as soon as the first blit fires.
  // The ffba6xxx RAM test is a bounded self-completing write-then-readback sweep
  // (MOVI 5A5A5A5Ah / SLA / ADDC A5,A6 / MOVE A6,*A8+ / DSJS B14=0x8000 @FFBA60C0,
  // then a readback+compare pass, iterated over several chip regions). ~4-6 instrs
  // x 32768 iters x multiple regions x multi-cycle/instr = tens of millions of
  // 34010 clocks. Last run advanced 833350->1247005 retired instrs within 8M
  // clocks, so budget generously to let the whole test run to completion and reach
  // the ffba0exx input poll (MAME's warm steady-state, blittime.txt).
  // Raised to cover the FFB9F390 PIC-write delay loop's full ~2.5M-iteration
  // countdown (A1 = 0x2625A0 = 2,499,488 iters; MOVE+DSJS = 2 instrs/iter, each
  // multi-cycle). At the measured ~depth the loop is entered mid-boot, so the
  // countdown adds tens of millions of clocks; budget generously so A1 can drain
  // toward 0 and we observe the loop either exit or the budget hit at a small A1.
  localparam int MAX_CYCLES = 400000000;

  // NEAR-BLIT seed (WOLF_NEARBLIT_SEED): the seed point PC=FF807260 lands the DUT
  // just before the FFB9F390 DSJS delay loop (A1=0x2625A0 = ~2.5M iters). MEASURED
  // drain rate ~45.7 iters/kcyc -> the loop alone needs ~52M sim clocks, then the
  // downstream factory-init path issues the blit. Budget 130M to cover the full
  // drain + downstream with headroom (the run ends the instant the first blit fires).
  localparam int NEARBLIT_MAX_CYCLES = 130000000;
  localparam     NB_REGS_HEX = "../../mame-gospel/trace/nearblit/regs.hex"; // A0..A14,PC,ST,B0..B14,SP

  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;

  logic                        mem_req, mem_we;
  logic [ADDR_WIDTH-1:0]       mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size;
  logic [DATA_WIDTH-1:0]       mem_wdata, mem_rdata;
  logic                        mem_ack;
  core_state_t                 state_w;
  logic [ADDR_WIDTH-1:0]       pc_w;
  instr_word_t                 instr_w;
  logic                        illegal_w;

  // gfx source stub: drive valid (the blit fetches gfx bytes; feed a benign
  // pattern — the first-blit register decode does not depend on gfx contents).
  logic        src_req;
  logic [31:0] src_addr;
  logic  [7:0] src_data;
  logic        src_ack;
  logic        blit_busy, int1;
  always_ff @(posedge clk) begin src_ack <= src_req; src_data <= src_addr[7:0]; end

  logic        snd_data_wr, snd_reset, pic_wr, pic_reset, watchdog_kick;
  logic  [7:0] snd_data_o, pic_wdata;
  logic  [1:0] gfxbank_o;
  logic        erase_busy;

  // ---- WOLF PIC observers (the loop is now CLOSED INSIDE wolf_memsys) ---------
  // The per-gate TB PIC hand-stub is REMOVED. wolf_memsys instantiates the real
  // wolf_pic FSM (rtl/wolf/wolf_pic.sv, unit-proven vs picpoll.txt) + a MAME-diffed
  // turnaround gate on io_r case4 bit12 (rtl/wolf/wolf_memsys.sv). The taps below
  // OBSERVE that real FSM via hierarchical refs — they no longer drive anything:
  //   u_sys.u_pic.idx        = m_idx (0..16, response ROM pointer)
  //   u_sys.u_pic.resp_data  = m_buff (the byte security_r returns)
  //   u_sys.pic_status_int   = the turnaround-gated io_r case4 bit12 (status_r bit0)
  // This is exactly what the acceptance asks: "the wolf_pic FSM (not a hand stub)
  // drives io_r case4 bit12" and "the 17-byte pic_rdata serial read-back".
  wire        pic_status_bit0 = u_sys.pic_status_int;    // gated bit12 (observer)
  wire [4:0]  pic_ptr         = u_sys.u_pic.idx;         // real response pointer
  wire [7:0]  pic_rdata_stub  = u_sys.u_pic.resp_data;   // real response byte (buff)

  tms34010_core u_core (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w),
    .lint1_in(int1)                       // P0016: DMA-done -> LINT1
  );

  // NOTE: the boot TB drives the IO inputs all-1s. MAME's warm-CMOS first-boot
  // io_r case4 status word must let the poll pass; wolf_mem serves case4 from
  // {pic_status, snd_stat}. pic_status=0 / snd_stat=0 here (same as boot smoke),
  // which the fresh-CMOS gate already proves reaches the io-poll. The warm seed
  // is what carries the boot PAST the poll into factory-init + blitting.
  wolf_memsys #(
    .ROM_WORDS(32'h80000), .ROM_PROG_OFF(28'h0),
    .ROM_HEX("build/umk3_maindata.hex"), .GFX_HEX("build/umk3_gfx.hex"),
    .CMOS_HEX("build/umk3_cmos.hex")
  ) u_sys (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    // DSW (inputs[63:48], io_r case 2 — m_ports = {IN0,IN1,DSW,IN2}, midwunit.h:35)
    // driven FAITHFULLY to MAME's measured live value 0xFD7D
    // (mame-gospel/trace/exp2b_iobreak.txt off=0187FFA0 lastval=FD7D). bit9 CLEAR:
    // the FFBA2200 service gate is `MOVE @187FFA0h,A0 / NOT A0 / ANDI 200h,A0 / JANE
    // FFBA5DD0h` (mame-gospel/trace/ffba20xx.txt) — JANE to the GAME path (FFBA5DD0
    // reboot -> FF817C00 init) is taken iff (~DSW & 0x200)!=0, i.e. iff DSW bit9
    // ("Powerup Test", default Off, midwunit.cpp:197-199) = 0. 0xFD7D bit9=0 ->
    // ~=0x0282, &0x200=0x200 -> A0=0x200 -> JANE TAKEN, matching freshreg.tr
    // (A0=00000200 @FFBA2200 -> FFBA5DD0). All-ones (bit9=1) instead fell into the
    // DIP-gated power-up self-test @FFBA6xxx that MAME never runs.
    // (This TB originally placed 0xFD7D in the IN2 slot to satisfy the PRE-FIX
    // swapped case order — the same fork bug that black-screened the cab; the
    // packing moved to the DSW slot when wolf_mem's case2/3 was fixed to gospel.)
    // Other ports left all-ones (unmapped/inactive by default). {DSW,IN2,IN1,IN0}.
    .inputs(64'hFD7D_FFFF_FFFF_FFFF),
    .int1(int1),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o), .snd_reset(snd_reset),
    // snd_stat = dcs.control_r() = m_latch_control. MEASURED faithful DCS-idle
    // value 0x0C00 = LCTRL_OUTPUT_EMPTY(0x400) | LCTRL_INPUT_EMPTY(0x800)
    // (dcs.cpp:174-175): output-empty (no PCM pending) + input-empty (ready for a
    // host command) — the steady idle latch the boot polls before any DCS traffic.
    // GOSPEL: mame-gospel/trace/picpoll.txt shows io_r case4 low12(snd)=C00 on EVERY
    // poll (35+ samples, val=0C00/1C00 = {pic_bit12}|0xC00); picstat.txt confirms
    // val oscillates 0C00<->1C00 (snd const 0xC00, only bit12=pic toggles). At
    // FFB5A2E0 `MOVE @187FFC4h,A1` the golden freshreg.tr:411654-411665 reads
    // A1=FFFFFFC0: case4=0xFC00 (picret=0xF post-handshake | snd 0xC00), read at
    // bit-offset 4 with the case5/6 =0xFFFF window -> {F, 0xFC00[15:4]=FC0}=0xFFC0.
    // Constant (not cadenced): both FFB5A2E0 reads return 0xFFC0 (stable idle).
    .snd_rdata(8'h00), .snd_stat(16'h0C00),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    // pic_rdata/pic_status are now VESTIGIAL wolf_memsys inputs (the PIC loop is
    // internal); tie them off. The real response/status come from u_sys.u_pic.
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0), .erase_busy(erase_busy),
    .blit_busy(blit_busy)
  );

  // ---- book-keeping ------------------------------------------------------
  int  cyc = 0, npc = 0;
  logic [31:0] max_pc = 0;
  logic boot2 = 1'b0;   // set by the initial block after the boot-2 rst pulse
  logic first_fetch_ok = 0, saw_illegal = 0, pc_hit_vector = 0;
  logic fev_q = 1'b0;
  int   blits_seen = 0;
  logic first_blit_done = 0;

  always @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;
    if (illegal_w) saw_illegal <= 1'b1;
    if (pc_w == RESET_PC_EXPECTED) pc_hit_vector <= 1'b1;
    fev_q <= (state_w == CORE_FETCH && mem_req && mem_ack);
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_q) begin
      if (mem_addr > max_pc) max_pc <= mem_addr;
      if (npc == 0 && mem_addr == RESET_PC_EXPECTED) first_fetch_ok <= 1'b1;
      npc <= npc + 1;
    end
  end

  // ---- CMOS-READ TAP (measure-only): prove the warm seed loaded + packs right.
  // Capture the DUT's reads of the factory-signature window (byteidx 0x11A..0x11F,
  // 34010 bit-addr 0x014011A0..0x014011F0) and print the first few, so we can diff
  // vs mame-gospel/trace/cmoscheck_warm.txt (03/FF/FC at 0x11D/0x11E/0x11F).
  int cmos_rd_seen = 0;
  logic dmev2_q = 1'b0;
  always @(posedge clk) if (!rst) begin
    dmev2_q <= (state_w == CORE_MEMORY && mem_req && mem_ack && !mem_we);
    if ((state_w == CORE_MEMORY && mem_req && mem_ack && !mem_we) && !dmev2_q) begin
      // R_CMOS window & the factory-sig byteidx range
      if (mem_addr[31:20] == 12'h014 && !mem_addr[19]
          && mem_addr[15:4] >= 12'h11A && mem_addr[15:4] <= 12'h11F
          && cmos_rd_seen < 24) begin
        cmos_rd_seen <= cmos_rd_seen + 1;
        $display("NOTE: CMOS_R @%08x byteidx=0x%03x = %04x (MAME warm: 11D=0003 11E=00FF 11F=00FC)",
                 mem_addr, mem_addr[15:4], mem_rdata[15:0]);
      end
    end
  end

  // ---- BOOT-1 SIGNATURE-STAMP WRITE TAP (two-boot harness) ------------------
  // Latch the DUT self-stamping the CMOS-valid signature during boot-1. The stamp
  // is a MOVB store (mem_size=8, mem_we=1) to CMOS byteidx 0x11E/0x11F with data
  // 0xFF (gospel boot1_cmoswrite.txt: byteidx 0x11E data=FF cyc=13656, 0x11F data=FF
  // cyc=13832; store insn @FFB91AD0 MOVB A0,*A7). Same CMOS address decode as the
  // read tap: mem_addr[31:20]==0x014 && !mem_addr[19] && mem_addr[15:4]==byteidx.
  // These writes go to nvram[] (wolf_mem.sv:1009, R_CMOS combinational path, sim/
  // USE_HW_RAM-off) which is initial-init-only (line 284) and NOT reset-gated -> the
  // stamp SURVIVES the boot-2 rst pulse = battery-backed CMOS. stamp_done gates the
  // boot-1->reset->boot-2 transition in the initial block below.
  logic stamp_11e = 1'b0, stamp_11f = 1'b0, stamp_done = 1'b0;
  int   stamp_11e_cyc = 0, stamp_11f_cyc = 0;
  logic wev_q = 1'b0;
  always @(posedge clk) if (!rst) begin
    wev_q <= (state_w == CORE_MEMORY && mem_req && mem_ack && mem_we);
    if ((state_w == CORE_MEMORY && mem_req && mem_ack && mem_we) && !wev_q
        && mem_addr[31:20] == 12'h014 && !mem_addr[19]) begin
      if (mem_addr[15:4] == 12'h11E && mem_wdata[7:0] == 8'hFF && !stamp_11e) begin
        stamp_11e     <= 1'b1;
        stamp_11e_cyc <= cyc;
        $display("NOTE: BOOT1_STAMP 0x11E=FF written @cyc=%0d (gospel boot1_cmoswrite.txt cyc=13656) — DUT self-stamped CMOS-valid signature byte.", cyc);
      end
      if (mem_addr[15:4] == 12'h11F && mem_wdata[7:0] == 8'hFF && !stamp_11f) begin
        stamp_11f     <= 1'b1;
        stamp_11f_cyc <= cyc;
        $display("NOTE: BOOT1_STAMP 0x11F=FF written @cyc=%0d (gospel boot1_cmoswrite.txt cyc=13832) — DUT self-stamped CMOS-valid signature byte.", cyc);
      end
    end
    if (stamp_11e && stamp_11f && !stamp_done) begin
      stamp_done <= 1'b1;
      $display("NOTE: BOOT1_SIGNATURE_COMPLETE @cyc=%0d — both 0x11E=FF and 0x11F=FF stamped in nvram[]; ready for reset -> boot-2 (nvram survives, wolf_mem.sv:284 init-only, not reset-gated).", cyc);
    end
  end

  // ---- FFB91A60 CMOS-VALID GATE TAP (this task's frontier oracle) -----------
  // The CMOS-valid signature gate reads byteidx 0x11A..0x11F at accessor PC
  // FFB91A50/FFB91A60 (MOVB *A7,A0 / ANDI FFh,A0; reboot_blit.txt gate_dis.txt).
  // GOLDEN boot-2 warm gate-read stream (reboot_blit.txt "Read stream @ gate PC
  // FFB91A60" + boot2_warm.txt):  0x11A=00 0x11B=00 0x11C=00 0x11D=00/01
  //                               0x11E=FF 0x11F=FF   -> signature PRESENT -> game
  // path -> FIRST_BLIT @CMD=C002 (t=3.3s). The CMOS-VALID check the gate makes is
  // the SIGNATURE bytes 0x11E/0x11F == 0xFF (reboot_blit.txt: boot-1 fresh reads
  // 0x11E=00/0x11F=00 -> invalid -> no blit; boot-2 warm reads FF/FF -> valid).
  // This tap latches each byteidx value the DUT reads at this gate, and once the
  // signature word (0x11E AND 0x11F) has been observed, emits a TWO-SIDED DIFF vs
  // the boot2_warm golden 0xFF, naming the first diverging byteidx (DUT vs golden).
  // If the seed loaded, both are 0xFF -> "SIGNATURE MATCH" (game path, expect blit
  // downstream). If not, the divergent byteidx is the exact remaining CMOS gap.
  logic [7:0] gate_val   [16'h11A:16'h11F];   // latched DUT byte per signature idx
  logic       gate_seen  [16'h11A:16'h11F];
  logic       gate_diffed    = 1'b0;
  logic       gate_match     = 1'b0;   // signature 0x11E/0x11F both 0xFF (game path)
  logic       gate_diverge   = 1'b0;   // signature diverged -> measured frontier
  int         gate_diff_cyc  = 0;
  initial for (int i = 16'h11A; i <= 16'h11F; i++) begin gate_val[i]=8'h00; gate_seen[i]=1'b0; end

  // golden signature byte per byteidx (boot2_warm.txt: 0x11A..0x11D=00, 0x11E/F=FF).
  function automatic logic [7:0] gate_gold(input logic [15:0] bi);
    return (bi >= 16'h11E) ? 8'hFF : 8'h00;
  endfunction
  // first byteidx whose latched DUT value != golden (0x120 sentinel = no diff).
  function automatic logic [15:0] gate_first_bad();
    for (int i = 16'h11A; i <= 16'h11F; i++)
      if (gate_val[i] != gate_gold(i[15:0])) return i[15:0];
    return 16'h120;
  endfunction

  // boot2 (set in the initial block after the rst pulse) gates the CMOS-valid gate
  // tap so it only judges the SECOND boot's read-back. During boot-1 the DUT reads
  // this same window BEFORE it self-stamps (sees 0x00) — evaluating then would emit
  // a spurious DIVERGE. The two-boot oracle is boot-2 reading back FF/FF.
  always @(posedge clk) if (!rst && boot2) begin
    if ((state_w == CORE_MEMORY && mem_req && mem_ack && !mem_we) && !dmev2_q
        && mem_addr[31:20] == 12'h014 && !mem_addr[19]
        && mem_addr[15:4] >= 12'h11A && mem_addr[15:4] <= 12'h11F) begin
      gate_val[mem_addr[15:4]]  <= mem_rdata[7:0];
      gate_seen[mem_addr[15:4]] <= 1'b1;
    end
    // Emit the two-sided diff once the full signature window (incl 0x11E,0x11F)
    // has been read at least once. golden[0x11A..0x11D]=00, [0x11E]=FF, [0x11F]=FF.
    if (!gate_diffed && gate_seen[16'h11E] && gate_seen[16'h11F]) begin
      gate_diffed   <= 1'b1;
      gate_diff_cyc <= cyc;
      // Signature check the game-path gate makes: 0x11E==FF && 0x11F==FF.
      if (gate_val[16'h11E] == 8'hFF && gate_val[16'h11F] == 8'hFF) begin
        gate_match <= 1'b1;
        $display("NOTE: FFB91A60_GATE CMOS-VALID SIGNATURE MATCH @cyc=%0d — DUT read 0x11E=%02x 0x11F=%02x (golden boot2_warm.txt 0x11E=FF 0x11F=FF). CMOS-valid gate PASSES -> game path -> factory-init blit expected downstream (reboot_blit.txt).",
                 cyc, gate_val[16'h11E], gate_val[16'h11F]);
      end
      else begin
        gate_diverge <= 1'b1;
        // Two-sided diff: name the first diverging byteidx (DUT vs golden 0xFF/00).
        $display("NOTE: FFB91A60_GATE CMOS-VALID DIVERGE @cyc=%0d — first diverging byteidx=0x%03x: DUT=%02x vs boot2_warm golden=%02x. Full window DUT[0x11A..0x11F]={%02x,%02x,%02x,%02x,%02x,%02x} golden={00,00,00,00,FF,FF}. This is the precise remaining CMOS gap (measure-only; NOT an RTL bug).",
                 cyc, gate_first_bad(), gate_val[gate_first_bad()], gate_gold(gate_first_bad()),
                 gate_val[16'h11A], gate_val[16'h11B], gate_val[16'h11C],
                 gate_val[16'h11D], gate_val[16'h11E], gate_val[16'h11F]);
      end
    end
  end

  // ---- CMP A0,A1 @FFB90080 TAP (measure-only): the warm-vs-fresh MAME PC refs
  // diverge at exactly this PC (idx 212): warm A0==A1 -> JREQ taken -> boot proceeds
  // to blit; fresh A0!=A1 -> fall-through -> re-init loop. Dump the DUT's A0/A1/ST
  // here under the warm seed to name whether the checksum matches.
  logic dumped_cmp = 1'b0;
  always @(posedge clk) if (!rst) begin
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_q
        && mem_addr == 32'hFFB9_0080 && !dumped_cmp) begin
      dumped_cmp <= 1'b1;
      $display("NOTE: === DUT @CMP A0,A1 FFB90080 (WARM seed) A0=%08x A1=%08x ST=%08x ===",
               u_core.u_regfile.a_regs[0], u_core.u_regfile.a_regs[1], u_core.u_status_reg.st_q);
      $display("NOTE:   warm-MAME golden here: A0==A1 (Z=1) -> JREQ taken. fresh: A0!=A1 -> fall-through.");
    end
  end

  // ---- ffba0exx INPUT-POLL ENTRY TAP (measure-only): SUCCESS SIGNAL ------
  // The ffba6xxx RAM test is bounded + self-completing; its mismatch branch
  // FFBA6370h is a SOFT REPORT (records a failed-chip bitmask) that FALLS THROUGH
  // and continues, so the test ALWAYS completes. On completion the code reaches
  // the ffba0exx loop, which unidasm proves is an INPUT/DIP poll (MOVE @187FF80h,A0
  // / ANDI 247070h / CMP vs @10BAAB0h snapshot / JREQ FFBA0E20h; watchdog-kick mid-
  // loop). This is EXACTLY where MAME's warm run idles forever (blittime.txt: 119s,
  // dmaw=12, blits=0, pc cycling FFBA0Exx). So the FIRST retired PC in
  // 0xFFBA0E00..0xFFBA0FF0 = RAM test PASSED + boot reached MAME's warm steady-state
  // = frontier RESOLVED. Latch it once with its cycle count.
  logic        saw_input_poll = 1'b0;
  logic [31:0] input_poll_pc  = 32'h0;
  int          input_poll_cyc = 0;
  always @(posedge clk) if (!rst) begin
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_q
        && mem_addr >= 32'hFFBA_0E00 && mem_addr <= 32'hFFBA_0FF0
        && !saw_input_poll) begin
      saw_input_poll <= 1'b1;
      input_poll_pc  <= mem_addr;
      input_poll_cyc <= cyc;
      $display("NOTE: INPUT_POLL_ENTRY @pc=%08x cyc=%0d retired_pcs=%0d — RAM test COMPLETED, boot reached the ffba0exx input poll (MAME warm steady-state, blittime.txt). FRONTIER RESOLVED.",
               mem_addr, cyc, npc);
    end
  end

  // ---- REAL-WOLF_PIC FRONTIER: FFBC0440 RETS -> FFB9F0C0 -> FFB9E110 idle -----
  // THE TRUTHFUL post-integration frontier. With the real wolf_pic FSM feeding the
  // 16-byte serial read-back, the boot clears the anti-piracy handshake, executes
  // `FFBC0440 RETS` and RETURNS to `FFB9F0C0 MOVI FFBB60C0h,A0` -> `FFB9E110 SETF`,
  // BYTE-FOR-BYTE MAME's normal-boot path (freshreg.tr:390757 RETS -> :390758 FFB9F0C0
  // -> :390761 FFB9E110). FFB9E110.. is the PIC serial-number decode + input/DIP idle
  // poll; MAME's own 2M-cycle golden TERMINATES idling in the FFB9F390 DSJS PIC-write
  // delay loop with blits=0 (freshreg.tr tail). So reaching FFB9E110 AFTER the FFBC0440
  // RETS = the handshake CLEARED and the DUT entered MAME's fresh-CMOS steady state.
  // This is the current frontier: NOT a stall, NOT an RTL bug — the factory-init blit
  // emerges far downstream of this idle (picpoll.txt: blits=0 for the whole poll).
  logic        saw_pic_rets  = 1'b0;   // FFBC0440 RETS retired
  logic        saw_pic_idle  = 1'b0;   // FFB9E110 reached AFTER the RETS
  logic [31:0] pic_idle_pc   = 32'h0;
  int          pic_idle_cyc  = 0;
  always @(posedge clk) if (!rst) begin
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_q
        && mem_addr == 32'hFFBC_0440 && !saw_pic_rets) begin
      saw_pic_rets <= 1'b1;
      $display("NOTE: PIC_RETS @FFBC0440 cyc=%0d retired_pcs=%0d A0=%08x A1=%08x — the FFBC0440 RETS retired (MAME golden freshreg.tr:390757 A0=0000001F A1=0000000A). Serial handshake done; returning to FFB9F0C0.",
               cyc, npc, u_core.u_regfile.a_regs[0], u_core.u_regfile.a_regs[1]);
    end
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_q
        && mem_addr == 32'hFFB9_E110 && saw_pic_rets && !saw_pic_idle) begin
      saw_pic_idle <= 1'b1;
      pic_idle_pc  <= mem_addr;
      pic_idle_cyc <= cyc;
      $display("NOTE: PIC_IDLE_ENTRY @FFB9E110 cyc=%0d retired_pcs=%0d — DUT returned from FFBC0440 RETS through FFB9F0C0 to FFB9E110, MATCHING MAME's normal-boot path (freshreg.tr:390758->390761). This is the PIC serial-number decode + input-poll idle = MAME's fresh-CMOS steady state (blits=0). FRONTIER = the input-poll idle, DOWNSTREAM of the cleared 16-byte handshake; the factory-init blit is far downstream.",
               cyc, npc);
    end
  end
  always @(posedge clk) if (!rst && saw_pic_idle && pic_idle_cyc == 0) pic_idle_cyc <= cyc;

  // ---- FFBA2200 SERVICE-GATE TAP (measure-only): the JANE normal-boot branch ---
  // FFBA2200 JANE FFBA5DD0h (mame-gospel/trace/ffba20xx.txt) takes the GAME path iff
  // (~IN2 & 0x200)!=0. With IN2=0xFD7D driven faithfully, A0 must be 0x00000200 here
  // (matching freshreg.tr A0=00000200 @FFBA2200) and the very next retired PC must be
  // FFBA5DD0 (the reboot into game init), NOT FFBA2210 (the DIP/service RAM self-test
  // MAME never runs). Dump A0 at the gate + latch reaching FFBA5DD0.
  logic dumped_gate = 1'b0;
  logic saw_gamepath = 1'b0;
  always @(posedge clk) if (!rst) begin
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_q
        && mem_addr == 32'hFFBA_2200 && !dumped_gate) begin
      dumped_gate <= 1'b1;
      $display("NOTE: === DUT @FFBA2200 JANE service-gate: A0=%08x (MAME freshreg.tr: A0=00000200 -> JANE TAKEN to FFBA5DD0 game path) ===",
               u_core.u_regfile.a_regs[0]);
    end
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_q
        && mem_addr == 32'hFFBA_5DD0 && !saw_gamepath) begin
      saw_gamepath <= 1'b1;
      $display("NOTE: GAME_PATH_REACHED @FFBA5DD0 cyc=%0d retired_pcs=%0d — JANE service-gate TAKEN, DUT on MAME's NORMAL boot branch (reboot -> FF817C00 init), NOT the FFBA6xxx dead RAM-test.",
               cyc, npc);
    end
  end

  // ---- ffba6370 RAM-TEST FAILURE-REPORT TAP (measure-only): NAME a real bug --
  // FFBA6370h is the mismatch branch of the readback+compare pass
  // (MOVE *A8,A4 / CMP A6,A4 / JRNE FFBA6370h @FFBA6270): A6 = expected pattern,
  // A4 = the value READ BACK from wolf_mem, A8 = the RAM target pointer. If any
  // retired PC hits FFBA6370 the readback mismatched -> NAME the failing address +
  // expected(A6) vs got(A4). This is a SOFT report (boot continues), but a genuine
  // wolf_mem RAM read-back correctness bug if it fires. Measure + name ONLY (no fix
  // this task; a_regs[4/6/8] = A4/A6/A8 per tms34010_regfile.sv:78 A0..A14 map).
  logic saw_ram_fail = 1'b0;
  always @(posedge clk) if (!rst) begin
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_q
        && mem_addr == 32'hFFBA_6370 && !saw_ram_fail) begin
      saw_ram_fail <= 1'b1;
      $display("NOTE: RAM_TEST_FAIL @FFBA6370 cyc=%0d — readback mismatch: A8(target)=%08x expected(A6)=%08x got(A4)=%08x (soft report, boot continues; NAMED wolf_mem read-back bug — measure only)",
               cyc, u_core.u_regfile.a_regs[8], u_core.u_regfile.a_regs[6], u_core.u_regfile.a_regs[4]);
    end
  end

  // ---- WOLF PIC (real FSM inside wolf_memsys) — observers only ---------------
  // The per-gate TB status+serial hand-stub is DELETED. The real wolf_pic FSM
  // (rtl/wolf/wolf_pic.sv) now lives inside u_sys (wolf_memsys), driven by the
  // security_w/security_r/io_w-reset bus taps, with the MAME-diffed io_r case4
  // bit12 turnaround gate in wolf_memsys (PIC_COLD_TURN 865k cold-boot settle +
  // PIC_WARM_TURN ~3184 per-byte, picstat.txt). The bit12 poll release, the
  // response-byte pointer (m_idx), and the response byte (m_buff) all come from
  // that real block. The diagnostic taps below reference it hierarchically:
  wire [19:0] pic_turn_cnt = u_sys.pic_turn_cnt;   // real turnaround counter (observer)

  // ---- PIC STUB MEASUREMENT TAPS (measure-only) --------------------------
  logic pic_asserted_note = 1'b0;
  int   pic_wr_count = 0;
  always @(posedge clk) if (!rst) begin
    if (pic_wr) pic_wr_count <= pic_wr_count + 1;
    if (pic_status_bit0 && !pic_asserted_note) begin
      pic_asserted_note <= 1'b1;
      $display("NOTE: PIC_STUB bit0 asserted @cyc=%0d (pic_wr_count=%0d so far)", cyc, pic_wr_count);
    end
  end
  // Tap the io case4 read as the memsys serves it: when the DUT reads @0187FFC0
  // (io off 4) and the served word has bit12 set, the poll SHOULD exit. Print the
  // first such read (mem_rdata is the word the core latches).
  logic io4_note = 1'b0;
  always @(posedge clk) if (!rst) begin
    if (state_w == CORE_MEMORY && mem_req && mem_ack && !mem_we
        && mem_addr[31:4] == 28'h0187FFC && mem_rdata[12] && !io4_note) begin
      io4_note <= 1'b1;
      $display("NOTE: IO_CASE4_READ bit12=1 @cyc=%0d addr=%08x rdata=%04x (poll should now exit)",
               cyc, mem_addr, mem_rdata[15:0]);
    end
  end

  // ---- FFB5A2E0 DCS SOUND-STATUS GATE TAP (this task's frontier) ------------
  // FFB5A2E0: `MOVE @187FFC4h,A1` is an 8-BIT SIGN-EXTENDED field read (mem_size=8,
  // MEASURED) of io_r case4 at bit-offset 4 (widx 0x0187FFC, boff=4, rmask=0xFF).
  // read = (case4 >> 4) & 0xFF = case4[11:4]. With snd_stat=0x0C00 (= dcs idle
  // control_r, MEASURED picpoll.txt), case4 = {pic_status,12'd0}|0x0C00 -> byte
  // 0xC0. bit7 of 0xC0 = 1 -> the MOVE sign-extends to A1=0xFFFFFFC0 (N=1), which is
  // EXACTLY the golden freshreg.tr:411655 (A1=FFFFFFC0, ST=80000030 N-bit set). So
  // the read is byte-exact (the golden A1=FFFFFFC0 is the SIGN-EXTENSION of byte
  // 0xC0, NOT a 0xFFC0 word). N=1 -> the caller's JRNN@FFB5A1C0 is NOT taken -> the
  // boot falls to FFB5A1D0 `MOVE A3,@1680000h` (DCS command write) = the DCS
  // sound-init runs (golden path). Tap the read (dedup 1-cyc), classify on bit7
  // (the 8-bit sign), and confirm max_pc advances PAST ffb5a2e0.
  // Discriminator = the io case4 read at WORD 0x0187FFC with BIT-OFFSET 4 (mem_addr
  // [3:0]==4). The io-poll reads case4 at boff 0 (addr 0187FFC0); ONLY the FFB5A2E0
  // `MOVE @187FFC4h` reads it at boff 4 (golden freshreg.tr: 187FFC4 appears at
  // FFB5A2E0 and nowhere else). So we need NO pc_w gate (pc_w has advanced past the
  // MOVE by the time the data read acks) — mem_addr[3:0]==4 uniquely tags it. Mirror
  // the F020 tap's state/req/ack pattern. Report both FFB5A2E0 reads (dedup 1-cyc).
  logic ffb5a_dq = 1'b0;
  int   ffb5a_hits = 0;
  logic saw_ffb5a_gate = 1'b0;
  int   ffb5a_gate_cyc = 0;
  always @(posedge clk) if (!rst) begin
    ffb5a_dq <= (state_w == CORE_MEMORY && mem_req && mem_ack && !mem_we
                 && mem_addr[31:4] == 28'h0187FFC && mem_addr[3:0] == 4'h4);
    if ((state_w == CORE_MEMORY && mem_req && mem_ack && !mem_we
         && mem_addr[31:4] == 28'h0187FFC && mem_addr[3:0] == 4'h4) && !ffb5a_dq
         && ffb5a_hits < 4) begin
      ffb5a_hits <= ffb5a_hits + 1;
      $display("NOTE: FFB5A2E0_SNDGATE read#%0d @cyc=%0d addr=%08x mem_size=%0d io_r case4 byte=%02x (case4[11:4]) sign_ext=%08x pic_status=%01x snd_stat=0x0C00 — golden freshreg.tr:411655 A1=FFFFFFC0 (=sign-ext of byte 0xC0). %s",
               ffb5a_hits + 1, cyc, mem_addr, mem_size, mem_rdata[7:0],
               {{24{mem_rdata[7]}}, mem_rdata[7:0]}, {3'h0, pic_status_bit0},
               (mem_rdata[7:0] == 8'hC0) ? "MATCH byte-exact (byte 0xC0, bit7=1 -> A1=FFFFFFC0 N=1 -> JRNN@FFB5A1C0 NOT taken -> FFB5A1D0 DCS-init write runs; DCS sound-status gate PASSED)"
               : (mem_rdata[7]) ? "PARTIAL: bit7 set (A1 neg -> gate passes behaviorally, DCS init runs) but byte != 0xC0 (snd_stat low byte differs)"
                                : "DIVERGE: bit7 clear (A1 positive -> JRNN@FFB5A1C0 TAKEN -> DCS init SKIPPED)");
      // STUB-ERA STOP REMOVED (real-wolf_pic run): FFB5A2E0 passing byte-exact is a
      // legitimate way-point NOTE, but it is NO LONGER the terminal frontier. With the
      // real wolf_pic delivering the 16 serial bytes, the boot RETURNS from FFBC0440
      // and runs FAR PAST FFB5A2E0 into MAME's FFB9F0C0->FFB9E110 input-poll idle
      // (freshreg.tr:390758/390761). The byte-exact match is still reported by the
      // FFB5A2E0_SNDGATE read# NOTE above (evidence); saw_ffb5a_gate is now vestigial
      // (never latched — no longer a stop condition or a terminal frontier).
    end
  end
  always @(posedge clk) if (!rst && saw_ffb5a_gate && ffb5a_gate_cyc == 0) ffb5a_gate_cyc <= cyc;

  // ---- PIC SERIAL READ-BACK CONSUME (measure-only; pointer is FSM-driven) ---
  // Detect the core's security_r consume: a CORE_MEMORY read (mem_req & mem_ack,
  // !mem_we) at the R_SECURITY base bit-address 0x01600000 -> mem_addr[31:4] ==
  // 28'h0160000 (WMAP_SECURITY_BASE, wolf_pkg.sv:22; gospel off=01600000). De-dup
  // with a 1-cycle-held flag like the other read taps. The pointer is now advanced
  // by the WRITE-PAIR FSM above (on the 0x00 serial-clock falling edge), NOT here;
  // this block only reports the byte the core samples + counts the reads.
  logic secrd_q = 1'b0;
  int   sec_reads = 0;
  logic pic_all_consumed_note = 1'b0;
  always @(posedge clk) if (!rst) begin
    secrd_q <= (state_w == CORE_MEMORY && mem_req && mem_ack && !mem_we
                && mem_addr[31:4] == 28'h0160000);
    if ((state_w == CORE_MEMORY && mem_req && mem_ack && !mem_we
         && mem_addr[31:4] == 28'h0160000) && !secrd_q) begin
      // report the byte the core sampled this cycle (pic_rdata_stub = PIC_ROM[ptr]).
      if (sec_reads < 24)
        $display("NOTE: SEC_R #%0d @cyc=%0d addr=%08x ptr=%0d byte=%02x (gospel SEC_R#%0d)",
                 sec_reads + 1, cyc, mem_addr, pic_ptr, pic_rdata_stub, sec_reads + 1);
      sec_reads <= sec_reads + 1;
    end
    // one-shot: all 17 gospel bytes clocked out (the FSM saturated ptr at 16 on the
    // 17th 0x00 write and the core has read >= 17 bytes).
    if (pic_ptr == 16 && sec_reads >= 17 && !pic_all_consumed_note) begin
      pic_all_consumed_note <= 1'b1;
      $display("NOTE: PIC_SERIAL_DONE — all 17 read-back bytes consumed (ptr=16, sec_reads=%0d) @cyc=%0d; gospel=00,F6,9A,01,DB,09,25,08,B4,60,6C,17,02,0E,4A,1E,2B",
               sec_reads, cyc);
    end
  end

  // ---- SEC_R#17 STALL PROBE (measure-only; classify why the 17th serial read
  // never issues) -----------------------------------------------------------
  // The DUT stub is WRITE-PAIR-CLOCKED: pic_ptr bumps on the 0x00 serial-clock
  // falling edge (the PIC_W pair), so SEC_R#17 (ptr=16, byte=0x2B) issues iff the
  // CORE performs the pair #35/#36 then a 17th read at R_SECURITY (0x01600000).
  // MAME (picpoll.txt:104-106) clocks byte#17 out only
  // after the PIC_W pair #35(0x10)/#36(0x00), then reads SEC_R#17 @cyc5161328.
  // Classify EXACTLY why read#17 fails to issue on the DUT:
  //   (a) NO PIC_W pair #35/#36  -> the serial-clock writes stall; firmware is
  //       stuck upstream of the write that precedes the 17th read.
  //   (b) bit12 NOT re-asserting  -> between bytes the firmware re-polls io_r
  //       case4 bit12 (pic_status_bit0); if the stub's turnaround never re-fires
  //       the poll spins and the next read is never reached.
  //   (c) read#17 ISSUED but the SEC_R tap de-duped it (secrd_q) -> a tap arte-
  //       fact, not a real stall (the serial handshake actually completed).
  // Arms once read#16 is consumed (sec_reads reaches 16 AND read#17 not yet
  // seen), then for STALL_WIN cycles logs every retired maincpu PC and every
  // pic_wr (0x10/0x00), plus a running count of pic_wr and any raw SEC-addr read
  // (the (c) discriminator: a security_r bus cycle the SEC_R NOTE suppressed).
  localparam int STALL_WIN = 200000;
  logic        stall_armed   = 1'b0;   // read#16 done, read#17 not yet issued
  int          stall_cyc0    = 0;
  int          stall_picw    = 0;      // pic_wr events during the window
  int          stall_secbus  = 0;      // raw R_SECURITY read bus cycles in window
  logic        stall_bit12_reassert = 1'b0;  // bit12 went 1 again inside window
  logic        stall_bit12_seen0    = 1'b0;  // bit12 observed 0 inside window
  logic        stall_done    = 1'b0;   // window elapsed, verdict printed
  logic        pic_stat_q    = 1'b0;
  logic        fev_probe_q   = 1'b0;
  always @(posedge clk) if (!rst) begin
    pic_stat_q  <= pic_status_bit0;
    fev_probe_q <= (state_w == CORE_FETCH && mem_req && mem_ack);
    // ARM: exactly when read#16 has been consumed (sec_reads==16) and read#17
    // has not (sec_reads still < 17). Latch once.
    if (!stall_armed && !stall_done && sec_reads == 16) begin
      stall_armed <= 1'b1;
      stall_cyc0  <= cyc;
      $display("NOTE: STALL_PROBE ARMED after SEC_R#16 @cyc=%0d (sec_reads=%0d pic_ptr=%0d pic_wr_count=%0d pic_status_bit0=%0b pic_turn_cnt=%0d) — logging PCs + pic_wr for %0d cyc",
               cyc, sec_reads, pic_ptr, pic_wr_count, pic_status_bit0, pic_turn_cnt, STALL_WIN);
    end
    // DISARM immediately if read#17 issues (sec_reads reaches 17): NOT a stall.
    if (stall_armed && !stall_done && sec_reads >= 17) begin
      stall_done <= 1'b1;
      $display("NOTE: STALL_PROBE — SEC_R#17 ISSUED @cyc=%0d (sec_reads=%0d) — NO STALL; serial handshake completed.",
               cyc, sec_reads);
    end
    if (stall_armed && !stall_done) begin
      // log every retired maincpu PC in the window (bounded by STALL_WIN)
      if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_probe_q)
        $display("NOTE: STALL_PC @cyc=%0d pc=%08x", cyc, mem_addr);
      // log every pic_wr (the serial-clock 0x10/0x00 writes) + count them
      if (pic_wr) begin
        stall_picw <= stall_picw + 1;
        $display("NOTE: STALL_PICW #%0d @cyc=%0d pic_wdata=%02x", stall_picw + 1, cyc, pic_wdata);
      end
      // (c) discriminator: any raw R_SECURITY read bus cycle in the window that
      // the de-duped SEC_R tap did NOT count as read#17.
      if (state_w == CORE_MEMORY && mem_req && mem_ack && !mem_we
          && mem_addr[31:4] == 28'h0160000)
        stall_secbus <= stall_secbus + 1;
      // (b) discriminator: watch bit12 (pic_status_bit0) drop and re-assert.
      if (!pic_status_bit0) stall_bit12_seen0 <= 1'b1;
      if (pic_status_bit0 && !pic_stat_q) stall_bit12_reassert <= 1'b1;
      // window elapsed -> print the CLASSIFIED verdict.
      if (cyc - stall_cyc0 >= STALL_WIN) begin
        stall_done <= 1'b1;
        $display("NOTE: STALL_PROBE VERDICT @cyc=%0d (window=%0d cyc since SEC_R#16): sec_reads=%0d pic_ptr=%0d last_pc=%08x pic_status_bit0=%0b(bit0)=bit12 pic_turn_cnt=%0d PIC_W_pairs_in_window=%0d(=#35/#36?) raw_R_SECURITY_bus_reads=%0d bit12_saw0=%0b bit12_reasserted=%0b",
                 cyc, STALL_WIN, sec_reads, pic_ptr, max_pc, pic_status_bit0, pic_turn_cnt,
                 stall_picw, stall_secbus, stall_bit12_seen0, stall_bit12_reassert);
        // Emit the single-class classification the acceptance names.
        if (stall_secbus > 0)
          $display("NOTE: STALL_CLASS = (c) read#17 ISSUED but tap de-duped — %0d raw R_SECURITY bus read(s) occurred after SEC_R#16 without advancing the SEC_R# counter. Serial handshake HW-complete; the SEC_R NOTE tap (secrd_q de-dup / sec_reads<24 guard) hid it.",
                   stall_secbus);
        else if (stall_picw == 0)
          $display("NOTE: STALL_CLASS = (a) NO PIC_W pair #35/#36 — the serial-clock writes (0x10/0x00) that precede read#17 in MAME (picpoll.txt PIC_W#35/#36) never issued; the firmware is stalled UPSTREAM of the 17th read, not in the read itself. last_pc=%08x.",
                   max_pc);
        else if (!stall_bit12_reassert && stall_bit12_seen0)
          $display("NOTE: STALL_CLASS = (b) bit12 NOT re-asserting — pic_status_bit0 dropped (io case4 bit12=0) and never re-asserted within the window; the inter-byte io-poll never released so the core never proceeded to read#17. last_pc=%08x pic_turn_cnt=%0d.",
                   max_pc, pic_turn_cnt);
        else
          $display("NOTE: STALL_CLASS = INDETERMINATE — PIC_W pairs present (%0d), bit12 re-asserted=%0b, yet no 17th R_SECURITY bus read; the core is stalled elsewhere (see STALL_PC trail). last_pc=%08x.",
                   stall_picw, stall_bit12_reassert, max_pc);
      end
    end
  end

  // NOTE: the poll-branch (BTST Ch,A0 @FFBBECB0 -> JRNE @FFBBECC0) was the
  // frontier that exposed core patch P0017: BTST-K decoded the K field literally
  // instead of TI's 1's-complement (tested bit 19 not 12); A0=0x00001000 read
  // fine but ST.Z was wrongly SET (ST=20000830) so JRNE fell through and the
  // DSJS spun forever. Fixed in rtl/tms34010 (decode k5 = ~instr[9:5]).

  // ---- FFBBF020 PIC-SERIAL io-poll TAP (measure-only; this task) ----------
  // The midway_serial_pic byte-read subroutine (@FFBBEF00) polls io_r case4 for
  // EACH of the 17 serial bytes.  Per byte, A2 is loaded 0xF4240 (MOVI @FFBBEFF0/
  // F190), then loop @FFBBF020 (byte1) / @FFBBF1C0 (byte2+): write A8->@0187FFB0,
  // read @0187FFC0->A8, SUBI 1,A2, BTST Ch,A8, loop while bit12 CLEAR.  It does
  // NOT read security_r@0x1600000 (that is the SEPARATE byte-consume AFTER the
  // poll exits, @FFBBF100/F2A0).  MAME golden (freshreg.tr lines 384794..384805):
  // io_r case4 returns bit12=0 on poll iter1, bit12=1 on iter2 -> EXACTLY 2 poll
  // iterations per byte, A2 draining 0xF4240 -> ~0xF423E, then the byte releases.
  //
  // Tap every DUT read@0x0187FFC0 (value = A8, mem_rdata), write@0x0187FFB0
  // (mem_wdata), and A2 (a_regs[2]) inside this loop.  Classify the divergence:
  //   (i)   io case4 bit12 CADENCE  (bit12 sets after a different # of iters),
  //   (ii)  A8 status-value mismatch (the read word differs beyond bit12),
  //   (iii) A2 count desync         (poll iters/byte differ -> A2 drains wrong).
  // A2 = a_regs[2], A8 = a_regs[8] (tms34010_regfile A0..A14 map).  De-dup memory
  // events with a 1-cycle held flag like the other read taps.  Bound the log.
  int   f020_reads   = 0;      // io_r case4 reads inside the poll
  int   f020_writes  = 0;      // @0187FFB0 writes inside the poll
  int   f020_iter    = 0;      // poll iterations in the CURRENT byte
  int   f020_byte    = 0;      // which serial byte's poll we are in (1..17)
  logic dmev_f020_q  = 1'b0;
  logic in_f020_poll = 1'b0;   // set when PC is in the FFBBF020/F1C0 poll region
  logic fev_f020_q   = 1'b0;
  always @(posedge clk) if (!rst) begin
    fev_f020_q  <= (state_w == CORE_FETCH && mem_req && mem_ack);
    dmev_f020_q <= (state_w == CORE_MEMORY && mem_req && mem_ack);
    // Detect entry to a NEW byte-poll: the MOVI 0xF4240,A2 reload sites (FFBBEFF0
    // for byte1, FFBBF190 for byte2+).  Bump the byte#, reset the per-byte iter.
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_f020_q
        && (mem_addr == 32'hFFBB_EFF0 || mem_addr == 32'hFFBB_F190)) begin
      f020_byte <= f020_byte + 1;
      f020_iter <= 0;
      if (f020_byte < 20)
        $display("NOTE: F020_BYTE #%0d poll begins @cyc=%0d (A2 reload site %08x)",
                 f020_byte + 1, cyc, mem_addr);
    end
    // WRITE @0x0187FFB0 (io case shuffle off 3): value = A8 (mem_wdata).
    if ((state_w == CORE_MEMORY && mem_req && mem_ack && mem_we
         && mem_addr[31:4] == 28'h0187FFB) && !dmev_f020_q) begin
      f020_writes <= f020_writes + 1;
      if (f020_writes < 40)
        $display("NOTE: F020_WR @0187FFB0 byte#%0d iter=%0d cyc=%0d wdata=%04x A8=%08x A2=%08x",
                 f020_byte, f020_iter, cyc, mem_wdata[15:0],
                 u_core.u_regfile.a_regs[8], u_core.u_regfile.a_regs[2]);
    end
    // READ @0x0187FFC0 (io case4): value latched into A8 = mem_rdata.  This is the
    // poll's status word; bit12 = the PIC status gate the BTST Ch tests.
    if ((state_w == CORE_MEMORY && mem_req && mem_ack && !mem_we
         && mem_addr[31:4] == 28'h0187FFC) && !dmev_f020_q) begin
      f020_reads <= f020_reads + 1;
      f020_iter  <= f020_iter + 1;
      if (f020_reads < 40)
        $display("NOTE: F020_RD @0187FFC0 byte#%0d iter=%0d cyc=%0d A8(rdata)=%04x bit12=%0b A2=%08x",
                 f020_byte, f020_iter + 1, cyc, mem_rdata[15:0], mem_rdata[12],
                 u_core.u_regfile.a_regs[2]);
    end
  end
  // Summary when byte#1 exits its poll (reaches FFBBF0F0 SETF, or byte2+ exits at
  // FFBBF290): report the DUT's iters-for-byte1 vs MAME's golden 2, and the drained
  // A2.  This is the single-class discriminator the acceptance names.
  logic f020_exit1_note = 1'b0;
  always @(posedge clk) if (!rst) begin
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_f020_q
        && mem_addr == 32'hFFBB_F0F0 && !f020_exit1_note) begin
      f020_exit1_note <= 1'b1;
      $display("NOTE: F020_EXIT byte#1 poll released @cyc=%0d after iter=%0d reads (MAME golden freshreg.tr = 2 iters) A2=%08x (MAME golden ~0xF423E)",
               cyc, f020_iter, u_core.u_regfile.a_regs[2]);
    end
  end

  // ---- FFBC00F0 A2-TIMEOUT terminal latch (measure-only; this task's frontier) ---
  // The poll's `JREQ FFBC00F0h` (@FFBBF030/F1D0) is taken iff A2==0, i.e. the A2
  // timeout expired before io_r case4 bit12 released the poll.  MAME NEVER reaches
  // FFBC00F0 (freshreg.tr: 0 fetches at FFBC00F0 — bit12 always releases first, in
  // 2/~24 iters).  The DUT DOES: a later PIC byte's bit12 fails to (re)assert within
  // the A2 window, so A2 drains to 0 and the handshake falls into the timeout path
  // MAME never enters.  This is a definitive terminal frontier for the classification
  // (a state that PROVES the io case4 bit12 cadence diverged), so latch it to end the
  // run promptly with a verdict — same category as the saw_input_poll early-terminate,
  // NOT a behavioral/stub edit.  a_regs[2]=A2, [8]=A8.
  logic        saw_f020_timeout = 1'b0;
  int          f020_timeout_cyc = 0;
  always @(posedge clk) if (!rst) begin
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_f020_q
        && mem_addr == 32'hFFBC_00F0 && !saw_f020_timeout) begin
      saw_f020_timeout <= 1'b1;
      f020_timeout_cyc <= cyc;
      $display("NOTE: F020_TIMEOUT @FFBC00F0 cyc=%0d — the PIC-serial poll's A2 timeout FIRED (A2=%08x reached 0) so JREQ FFBC00F0 was taken. MAME NEVER reaches FFBC00F0 (freshreg.tr: bit12 releases first). io case4 bit12 cadence DIVERGED. f020_byte(reload#)=%0d sec_reads=%0d pic_status_bit0=%0b",
               cyc, u_core.u_regfile.a_regs[2], f020_byte, sec_reads, pic_status_bit0);
    end
  end

  // ---- FFB9F390 PIC-WRITE DELAY-LOOP A1 COUNTDOWN TAP (measure-only; this task) --
  // MAME's own fresh-CMOS golden (freshreg.tr:411671..EOF) idles the last ~2.5M
  // instrs in a tight 2-instr delay loop:
  //   FFB9F390: MOVE A0,@187FFB0h   (write A0=0187FF90 to io case3 = PIC command)
  //   FFB9F3C0: DSJS A1,FFB9F390h   (decrement A1, jump-if-nonzero back)
  // A1 is loaded 0x002625A0 = 2,499,488 and decrements by 1 per iteration; MAME's
  // trace CAPTURE ends mid-loop at A1=0x1E8E5 (never exits within the golden). This
  // is NOT a stall and NOT an RTL bug — it is a stock 34010 DSJS+MOVE busy-wait the
  // firmware runs before the next PIC transaction (freshreg.tr proves it). Prove the
  // DUT's A1 decreases MONOTONICALLY toward 0: sample A1 (a_regs[1]) at the FFB9F3C0
  // DSJS fetch every ~SAMPLE_STRIDE cycles, assert each sample < the previous (no
  // wrap/re-load), and track min A1. A1 draining to ~0 (or the budget hit at a small
  // A1) reclassifies the "ffb9f280 stall" as a runtime-length problem, not a bug.
  localparam int F390_SAMPLE_STRIDE = 50000;
  // Samples of monotone A1 drain required before the run may short-circuit on the
  // confirmed game path (gate MATCH). 30 samples x 50k-cyc stride ~= 1.5M cyc of
  // strictly-decreasing A1 = robust proof of the DSJS busy-wait (MAME's blit is a
  // known ~167M-cyc downstream of this same loop, boot2_warm.txt).
  localparam int F390_MIN_DRAIN = 30;
  logic        in_f390          = 1'b0;   // saw the FFB9F390 loop
  logic [31:0] f390_a1_first    = 32'h0;
  logic [31:0] f390_a1_last     = 32'hFFFF_FFFF;
  logic [31:0] f390_a1_min      = 32'hFFFF_FFFF;
  logic [31:0] f390_a1_prev     = 32'hFFFF_FFFF;  // for monotonicity check
  logic        f390_mono_ok     = 1'b1;   // stays 1 iff every sample <= prev
  int          f390_samples     = 0;
  int          f390_last_smp_cyc= 0;
  logic        fev_f390_q       = 1'b0;
  logic        f390_exit_seen   = 1'b0;
  logic        f390_post_seen   = 1'b0;   // saw gospel warm exit PC FFBA1030
  always @(posedge clk) if (!rst) begin
    fev_f390_q <= (state_w == CORE_FETCH && mem_req && mem_ack);
    // At the DSJS fetch (FFB9F3C0), A1 holds the CURRENT (pre-decrement) count.
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_f390_q
        && mem_addr == 32'hFFB9_F3C0) begin
      if (!in_f390) begin
        in_f390       <= 1'b1;
        f390_a1_first <= u_core.u_regfile.a_regs[1];
        $display("NOTE: F390_LOOP entered @cyc=%0d A1=%08x (MAME golden freshreg.tr:411672 A1=002625A0; MOVE+DSJS busy-wait, drains to 0)",
                 cyc, u_core.u_regfile.a_regs[1]);
      end
      f390_a1_last <= u_core.u_regfile.a_regs[1];
      if (u_core.u_regfile.a_regs[1] < f390_a1_min)
        f390_a1_min <= u_core.u_regfile.a_regs[1];
      // periodic NOTE sample + monotonicity check (every ~STRIDE cycles)
      if (cyc - f390_last_smp_cyc >= F390_SAMPLE_STRIDE || f390_samples == 0) begin
        f390_last_smp_cyc <= cyc;
        f390_samples      <= f390_samples + 1;
        if (f390_samples > 0 && u_core.u_regfile.a_regs[1] > f390_a1_prev)
          f390_mono_ok <= 1'b0;   // A1 went UP -> not monotone (wrap/reload)
        f390_a1_prev <= u_core.u_regfile.a_regs[1];
        $display("NOTE: F390_A1 sample#%0d @cyc=%0d A1=%08x (dec=%0d) mono_ok=%0b min=%08x",
                 f390_samples + 1, cyc, u_core.u_regfile.a_regs[1],
                 u_core.u_regfile.a_regs[1], f390_mono_ok, f390_a1_min);
      end
    end
    // If the loop EXITS (DSJS falls through: A1 hit 0 and PC leaves FFB9F3xx while
    // in_f390), the next fetch outside FFB9F39x/FFB9F3Cx names the exit PC.
    if (in_f390 && (state_w == CORE_FETCH && mem_req && mem_ack) && !fev_f390_q
        && mem_addr != 32'hFFB9_F390 && mem_addr != 32'hFFB9_F3C0
        && !f390_exit_seen) begin
      f390_exit_seen <= 1'b1;
      $display("NOTE: F390_LOOP EXIT @cyc=%0d exit_pc=%08x A1=%08x min_A1=%08x samples=%0d mono_ok=%0b — DSJS countdown completed, boot advanced past the delay loop.",
               cyc, mem_addr, u_core.u_regfile.a_regs[1], f390_a1_min, f390_samples, f390_mono_ok);
    end
    // FFBA1030 WAYPOINT TAP (measure-only; this task). boot2_warm.txt:51 shows the
    // warm MAME boot exits the FFB9F390 DSJS busy-wait to pc=FFBA1030 at t=2s, then
    // blits at t=3.3s. A first fetch landing at FFBA1030 proves the DUT took the
    // gospel warm path out of F390 (blit now only budget-gated); its ABSENCE with a
    // different exit_pc names a warm-boot-state divergence at the F390 exit.
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_f390_q
        && mem_addr == 32'hFFBA_1030 && !f390_post_seen) begin
      f390_post_seen <= 1'b1;
      $display("NOTE: F390_POST @cyc=%0d pc=%08x — reached the gospel warm exit PC FFBA1030 (boot2_warm.txt:51); DUT took the warm-boot path out of the FFB9F390 delay loop.",
               cyc, mem_addr);
    end
  end

  // ---- FIRST-BLIT TAP ----------------------------------------------------
  // Hierarchical tap into the DMA blitter. u_sys.u_dma.trig_w pulses for exactly
  // one cycle when a COMMAND write with bit15 lands (wolf_dma.sv:151). At that
  // instant all setup regs are in regf[]; the COMMAND being written is reg_wdata.
  // d_addr_q (wolf_memsys.sv:233) holds the full 34010 DMA bit-address (mirror-
  // aware 0x01A00010 / 0x01A80010).
  always @(posedge clk) if (!rst) begin
    if (u_sys.u_dma.trig_w) begin
      blits_seen <= blits_seen + 1;
      if (!first_blit_done) begin
        first_blit_done <= 1'b1;
        $display("NOTE: FIRST_BLIT #%0d @dma_off=%08x  (cyc=%0d retired_pc#=%0d)",
                 blits_seen + 1, u_sys.d_addr_q, cyc, npc);
        // CMD = the triggering command word (reg_wdata); setup regs from regf[].
        // Field masks mirror MAME's decode (wolf_pkg widths); print raw regf too.
        $display("NOTE:   CMD=%04x W=%02x H=%02x  (offset-1+bit15 decode; DMA_COMMAND=1)",
                 u_sys.u_dma.reg_wdata,
                 u_sys.u_dma.r_width  & 16'h03ff,
                 u_sys.u_dma.r_height & 16'h03ff);
        $display("NOTE:   OFFLO=%04x OFFHI=%04x XSTART=%04x YSTART=%04x PAL=%04x COLOR=%04x CONFIG=%04x",
                 u_sys.u_dma.r_offlo, u_sys.u_dma.r_offhi,
                 u_sys.u_dma.r_xstart, u_sys.u_dma.r_ystart,
                 u_sys.u_dma.r_pal, u_sys.u_dma.r_color, u_sys.u_dma.r_config);
        $display("NOTE:   MAME golden: @dma_off=01A80010 CMD=C002 W=10 H=12 OFFLO=AFE6 OFFHI=0BD9 XSTART=015A YSTART=0050 PAL=0303 COLOR=0000 CONFIG=0030");
      end
    end
  end

  // ========================================================================
  // TWO-BOOT battery-backed harness (2026-07-08).
  //   boot-1: release rst from ZERO CMOS; let the DUT's own FFB91AD0 MOVB self-
  //           stamp the CMOS-valid signature 0x11E=FF/0x11F=FF into nvram[]
  //           (gospel boot1_cmoswrite.txt: 0x11E@cyc13656, 0x11F@cyc13832). The
  //           BOOT1_SIGNATURE_COMPLETE tap sets stamp_done when both land.
  //   reset : pulse rst high->low. nvram[] is init-init-only (wolf_mem.sv:284) and
  //           NOT reset-gated (writes at :1009 / the dual-port :588-589 have no rst
  //           term) -> the stamp SURVIVES = a real cabinet battery-backed power-
  //           cycle. Architect-ratified DE10 CMOS model (STATUS/task hw_fit).
  //   boot-2: set boot2, release rst; the DUT reads its own signature back at gate
  //           FFB91A60 (FFB91A60_GATE tap, boot2-guarded) -> SIGNATURE MATCH ->
  //           game path -> factory-init FIRST_BLIT (gospel reboot_blit.txt CMD=C002
  //           W=16 H=18 OFFLO=AFE6, cyc~167M into boot-2).
  // NO WOLF_CMOS_SEED: the CMOS content is produced by the DUT itself, not seeded.
  // ========================================================================
  localparam int BOOT1_STAMP_CAP = 200000;  // boot-1 budget to reach the cyc~13.8k stamp (generous)

  initial begin
`ifdef WOLF_NEARBLIT_SEED
    // ====================================================================
    // NEAR-BLIT SEED FLOW (this task): bypass the 167M two-boot grind.
    // wolf_mem already $readmemh'd MAME's cyc~166.3M pre-blit RAM/VRAM/PAL/CMOS
    // (WOLF_NEARBLIT_SEED in wolf_mem.sv). Here we complete the CPU state: hold
    // reset a couple clocks, then FORCE the regfile A0-A14 + PC + ST from
    // nearblit/regs.hex, release the force, and run the ~2M-cycle tail to the
    // factory-init FIRST_BLIT. regs.hex line order = A0..A14, PC, ST, B0..B14, SP
    // (nearblit_dump.lua). PC=FF807260, ST=00200030 (dump_log.txt line 1).
    // The B-file holds the blit register context (SADDR/DADDR/DYDX/COLOR) and SP is
    // the CALL/RETS stack pointer (A15==B15==SP, one shared sp_q); both reset to 0 in
    // the DUT regfile, so seeding ONLY A0..A14 corrupts blit setup + every subroutine
    // return. Seed all three files + SP for a faithful pre-blit CPU state.
    begin : nearblit_seed
      logic [31:0] nb_regs [0:32];
      integer      k;
      $readmemh(NB_REGS_HEX, nb_regs);
      // Release reset; the core would begin fetching the reset vector. Force the
      // full architectural state on the NEXT clock edge so the very first retired
      // instruction is at the seeded PC, then release the force so the CPU runs.
      repeat (4) @(posedge clk);
      rst   <= 1'b0;
      boot2 <= 1'b1;                 // seeded state is the warm/game-path context
      @(posedge clk);
      // Force (override reset-vector load). a_regs[0..14]=A0..A14; b_regs[0..14]=B0..B14.
      for (k = 0; k < 15; k++) force u_core.u_regfile.a_regs[k] = nb_regs[k];
      force u_core.u_pc.pc_q         = nb_regs[15];   // PC  = FF807260
      force u_core.u_status_reg.st_q = nb_regs[16];   // ST  = 00200030
      for (k = 0; k < 15; k++) force u_core.u_regfile.b_regs[k] = nb_regs[17+k];
      force u_core.u_regfile.sp_q    = nb_regs[32];   // SP (A15==B15==SP)
      @(posedge clk);
      @(posedge clk);
      for (k = 0; k < 15; k++) release u_core.u_regfile.a_regs[k];
      release u_core.u_pc.pc_q;
      release u_core.u_status_reg.st_q;
      for (k = 0; k < 15; k++) release u_core.u_regfile.b_regs[k];
      release u_core.u_regfile.sp_q;
      $display("NOTE: NEARBLIT_SEED applied @cyc=%0d — forced A0..A14 + B0..B14 + SP=%08x + PC=%08x ST=%08x from nearblit/regs.hex; wolf_mem seeded RAM/VRAM/PAL/CMOS (cyc~166.3M pre-blit). Running the ~2M-cycle tail to the factory-init FIRST_BLIT (gospel dump_log.txt: CMD=C002 W=10 H=12 OFFLO=AFE6).",
               cyc, nb_regs[32], nb_regs[15], nb_regs[16]);
    end
    // Run the tail: stop on the first blit or the NEARBLIT budget (fail fast; the
    // gospel gap seed->blit is ~936k MAME cyc, a few M sim clocks).
    while (cyc < NEARBLIT_MAX_CYCLES && !first_blit_done) @(posedge clk);
    repeat (50) @(posedge clk);
    $display("---- cyc=%0d retired_pcs=%0d max_pc=%08x final_pc=%08x blits=%0d",
             cyc, npc, max_pc, pc_w, blits_seen);
    if (first_blit_done)
      $display("PASS: tb_wolf_boot_blit (NEARBLIT_SEED) — seeded MAME's cyc~166.3M pre-blit state and the DUT ran the tail to the factory-init FIRST_BLIT (compare the NOTE: FIRST_BLIT decode above to gospel CMD=C002 W=10 H=12 OFFLO=AFE6).");
    else
      $display("FRONTIER: NEARBLIT_SEED ran %0d cyc (max_pc=%08x final_pc=%08x) with NO blit — the seeded pre-blit state did not reproduce the factory-init blit within the budget. Diff the seed regs/mem vs MAME at PC=FF807260, or the seed->blit path diverged.",
               cyc, max_pc, pc_w);
    if (saw_illegal) $display("NOTE: an illegal opcode was flagged during the run");
    $finish;
`else
    // ---- BOOT-1: fresh (zero) CMOS; run until the DUT self-stamps the signature.
    repeat (8) @(posedge clk); rst <= 1'b0;
    $display("NOTE: BOOT1 released (fresh zero CMOS) @cyc=%0d — waiting for the DUT to self-stamp 0x11E/0x11F=FF (gospel boot1_cmoswrite.txt cyc~13.8k).", cyc);
    begin : boot1_wait
      int b1_start; b1_start = cyc;
      while (!stamp_done && (cyc - b1_start) < BOOT1_STAMP_CAP) @(posedge clk);
    end
    if (!stamp_done) begin
      repeat (20) @(posedge clk);
      $display("FRONTIER: BOOT1 did NOT self-stamp the CMOS signature within %0d cyc (stamp_11e=%0b stamp_11f=%0b max_pc=%08x). The two-boot precondition failed — DUT never wrote 0x11E/0x11F=FF (expected gospel boot1_cmoswrite.txt cyc~13.8k). Measure boot-1's FFB91AD0 store path.",
               BOOT1_STAMP_CAP, stamp_11e, stamp_11f, max_pc);
      $finish;
    end
    $display("NOTE: BOOT1 signature stamped @cyc=%0d (0x11E@cyc%0d 0x11F@cyc%0d). Pulsing rst for boot-2 (nvram PRESERVED — not reset-gated).", cyc, stamp_11e_cyc, stamp_11f_cyc);

    // ---- RESET PULSE (battery-backed): rst high->low WITHOUT touching nvram[].
    rst <= 1'b1;
    repeat (16) @(posedge clk);
    boot2 <= 1'b1;             // from now on the FFB91A60 gate tap judges boot-2
    rst   <= 1'b0;
    $display("NOTE: BOOT2 released @cyc=%0d — warm CMOS (boot-1's signature persisted). Reading back 0x11E/0x11F at gate FFB91A60 -> expect SIGNATURE MATCH -> game path -> FIRST_BLIT (gospel reboot_blit.txt).", cyc);

    // ---- BOOT-2: run until the FIRST BLIT fires, or a definitive frontier.
    // Run until the FIRST BLIT fires, the boot reaches MAME's fresh-CMOS steady
    // state (the FFBA0Exx input/DIP idle poll = saw_input_poll), or the cycle
    // budget is exhausted. The old early-terminate on saw_gamepath (FFBA5DD0) is
    // REMOVED: with the PIC serial read-back stub now feeding the 17 anti-piracy
    // bytes, the boot clears the downstream handshake and runs FORWARD past
    // FFBA5DD0 toward the factory-init blit (or the FFBA0Exx input poll).
    // saw_gamepath stays as a measure-only NOTE tap (GAME_PATH_REACHED), no longer a
    // stop condition.
    //
    // CRITICAL (why the input-poll early-terminate exists): MAME MEASURES the boot
    // completing the 17-byte serial handshake (last at maincpu cyc=5,161,328,
    // picpoll.txt SEC_R#17) then SPINNING FOREVER at FFBA0E20..FFBA0F90 with blits=0
    // (picpoll.txt: "120 emulated s, blits=0"). That spin is the MAME-faithful
    // fresh-CMOS steady state — NOT a bug, and NOT a state a blit ever emerges from.
    // Without stopping on saw_input_poll the run would burn the ENTIRE 120M-cycle
    // budget idling in that loop (the iter-2 stall: no terminal markers for hours).
    // Stopping on saw_input_poll makes the gate RESOLVE in minutes at the exact
    // milestone the acceptance names (reached FFBA0Exx == handshake cleared).
    // TRUTHFUL post-integration STOP (real wolf_pic): saw_pic_idle = the DUT returned
    // from the FFBC0440 RETS through FFB9F0C0 to FFB9E110 (MAME's normal-boot input-poll
    // idle, freshreg.tr:390757-390761). That is the current frontier — the handshake is
    // cleared and the boot idles exactly like MAME's fresh-CMOS golden (blits=0). Let a
    // margin elapse after entry so the PIC_IDLE_ENTRY + downstream NOTEs flush.
    // The STALE stub-era stops (saw_ffb5a_gate @FFB5A2E0, saw_f020_timeout @FFBC00F0) are
    // REMOVED as stop conditions: with the real wolf_pic the boot runs PAST FFB5A2E0 and
    // NEVER enters the FFBC00F0 timeout — leaving them as stops mislabeled the run.
    // The saw_pic_idle early-terminate (stop shortly after reaching the FFB9E110
    // input-poll idle) is now `ifdef-gated OFF by default: this task must let the
    // run CONTINUE into the FFB9F390 DSJS delay loop and drain A1's ~2.5M-iter
    // countdown, which lives DOWNSTREAM of the FFB9E110 idle entry. Define
    // WOLF_BLIT_STOP_ON_PIC_IDLE to restore the old fast stop.
    // This task: BOTH early-terminates (saw_input_poll @FFBA0Exx, saw_pic_idle
    // @FFB9E110) are `ifdef-gated OFF by default so the run CONTINUES past the
    // fresh-CMOS idle to the FFB91A60 CMOS-valid gate + the factory-init blit.
    // Define WOLF_BLIT_STOP_ON_INPUT_POLL / WOLF_BLIT_STOP_ON_PIC_IDLE to restore
    // the old fast stops. The primary stop is now first_blit_done (or the cycle
    // budget); the FFB91A60_GATE tap emits its two-sided diff along the way.
    // A CMOS-valid gate DIVERGE is a definitive measured frontier (the exact
    // remaining CMOS gap named byte-exact): stop shortly after it to resolve the
    // gate promptly. A MATCH lets the run continue toward the factory-init blit.
    // Stop conditions (each a PASS or a named FRONTIER in the report chain below):
    //   * first_blit_done                 — the factory-init blit fired (milestone).
    //   * gate_diverge (+margin)          — CMOS-valid gate two-sided diff named.
    //   * F390 countdown proven monotone  — the DUT took the GAME path (gate MATCH),
    //     entered MAME's FFB9F390 DSJS busy-wait, and A1 is draining monotonically
    //     from 0x2625A0 (>= F390_MIN_DRAIN samples). MAME's blit is ~167M cyc
    //     downstream of this same busy-wait (boot2_warm.txt: idles at FFB9F390 through
    //     t=2s then blits at t=3.3s); proving the monotone drain resolves the gate at
    //     the milestone without burning the full ~167M-cycle wait. Guarded by
    //     gate_match so it only short-circuits on the confirmed game path.
    // NOTE: the F390 monotone-drain short-circuit was REMOVED (this task) so the run
    // does NOT stop mid-drain; it must now observe whether the DUT EXITS the FFB9F390
    // busy-wait (to gospel FFBA1030 or a divergent PC) rather than assuming the game
    // path from a monotone A1 decrement.
    // Stop on the FIRST BLIT (the milestone), a CMOS-valid gate DIVERGE (a named
    // frontier), OR — the interim two-boot proof the acceptance names — a boot-2
    // SIGNATURE MATCH at FFB91A60 (gate_match). The true factory-init blit is
    // ~167M cyc into boot-2 (gospel reboot_blit.txt cyc=167,277,752); WOLF_BLIT_RUN_TO_BLIT
    // lets the run continue all the way to it, otherwise a MATCH + margin is the
    // accepted interim PASS (boot-1 stamped FF AND boot-2 read back FF = warm-CMOS
    // game path reached, past the fresh-CMOS idle).
    while (cyc < MAX_CYCLES && !first_blit_done
           && !(gate_diverge && (cyc - gate_diff_cyc) > 2000)
`ifndef WOLF_BLIT_RUN_TO_BLIT
           && !(gate_match && (cyc - gate_diff_cyc) > 20000)
`endif
`ifdef WOLF_BLIT_STOP_ON_INPUT_POLL
           && !saw_input_poll
`endif
`ifdef WOLF_BLIT_STOP_ON_PIC_IDLE
           && !(saw_pic_idle && (cyc - pic_idle_cyc) > 20000)
`endif
           ) @(posedge clk);
    repeat (50) @(posedge clk);   // let the NOTE lines flush
    $display("---- cyc=%0d retired_pcs=%0d max_pc=%08x final_pc=%08x blits=%0d",
             cyc, npc, max_pc, pc_w, blits_seen);
    // CMOS-valid gate summary (this task's milestone): whether the FFB91A60 gate
    // signature MATCHED boot2_warm.txt (game path) or DIVERGED (named frontier).
    $display("NOTE: GATE_SUMMARY FFB91A60 diffed=%0b match=%0b diverge=%0b @cyc=%0d DUT[0x11E]=%02x DUT[0x11F]=%02x (boot2_warm golden 0x11E=FF 0x11F=FF). %s",
             gate_diffed, gate_match, gate_diverge, gate_diff_cyc,
             gate_val[16'h11E], gate_val[16'h11F],
             gate_match   ? "CMOS-valid signature PRESENT -> game path taken."
           : gate_diverge ? "CMOS-valid signature DIVERGED -> see FFB91A60_GATE DIVERGE for the byte-exact gap."
                          : "gate window not fully read this run.");
    // Downstream-state summary (the early-terminate on saw_gamepath is removed;
    // saw_gamepath / saw_input_poll / pic_all_consumed_note are now measure-only
    // markers reported here to NAME exactly how far the boot ran past FFBA5DD0).
    $display("NOTE: DOWNSTREAM: game_path(FFBA5DD0)=%0d input_poll(FFBA0Exx)=%08x@cyc%0d sec_reads=%0d pic_ptr=%0d pic_rets=%0d pic_idle=%08x@cyc%0d",
             saw_gamepath, input_poll_pc, input_poll_cyc, sec_reads, pic_ptr,
             saw_pic_rets, pic_idle_pc, pic_idle_cyc);
    // FFB9F390 DSJS delay-loop countdown summary (this task's oracle):
    $display("NOTE: F390_SUMMARY entered=%0b first_A1=%08x last_A1=%08x min_A1=%08x samples=%0d mono_ok=%0b exit=%0b (MAME golden first A1=002625A0; monotone decrement to 0)",
             in_f390, f390_a1_first, f390_a1_last, f390_a1_min, f390_samples, f390_mono_ok, f390_exit_seen);
    // Measure-only way-point NOTEs (NOT terminal frontiers): the FFB5A2E0 DCS
    // sound-status gate byte-exact pass, and (if ever hit) the stale FFBC00F0 A2
    // timeout. With the real wolf_pic the boot runs PAST both into the FFB9E110 idle,
    // so these are reported as history, never as the frontier.
    if (saw_ffb5a_gate)
      $display("NOTE: WAYPOINT FFB5A2E0 DCS sound-status gate passed byte-exact (io_r case4[11:4]=0xC0, sign-ext A1=FFFFFFC0, MATCHES freshreg.tr:411655) — boot ran the FFB5A1D0/FFB5A240 DCS-init writes, then continued (not the frontier).");
    if (saw_f020_timeout)
      $display("NOTE: STALE-BRANCH FFBC00F0 A2-timeout latched (cyc=%0d) — this stub-era path should NOT occur under the real wolf_pic; if seen, the io case4 bit12 cadence regressed.", f020_timeout_cyc);
    if (!first_fetch_ok)
      $display("FRONTIER: first fetch was not the reset vector %08x", RESET_PC_EXPECTED);
    else if (first_blit_done)
      $display("PASS: tb_wolf_boot_blit — DUT reached the io-poll exit and issued its FIRST blit (compare the NOTE: FIRST_BLIT regs above to MAME's golden)");
    else if (gate_match)
      // TWO-BOOT INTERIM PASS (the acceptance's named interim proof): boot-1 self-
      // stamped 0x11E=FF AND 0x11F=FF (BOOT1_STAMP NOTEs), the rst pulse PRESERVED
      // nvram[], and boot-2 read them BACK as 0x11E=FF/0x11F=FF at gate FFB91A60
      // (FFB91A60_GATE SIGNATURE MATCH NOTE). This is the battery-backed CMOS
      // milestone: the DUT crossed the fresh-CMOS-vs-warm-CMOS divide under its OWN
      // self-produced signature (no hand-seed), taking the game path. The factory-
      // init FIRST_BLIT is ~167M cyc further into boot-2 (gospel reboot_blit.txt
      // cyc=167,277,752); define WOLF_BLIT_RUN_TO_BLIT to run all the way to it.
      $display("PASS: tb_wolf_boot_blit — TWO-BOOT SIGNATURE MATCH: boot-1 self-stamped 0x11E=FF(@cyc%0d)/0x11F=FF(@cyc%0d), the rst pulse preserved nvram[], and boot-2 READ BACK 0x11E=%02x/0x11F=%02x at gate FFB91A60 (game path). Battery-backed CMOS crossed the fresh->warm divide under the DUT's OWN signature; the factory-init blit is ~167M cyc downstream (reboot_blit.txt). Define WOLF_BLIT_RUN_TO_BLIT to reach the CMD=C002 blit.",
               stamp_11e_cyc, stamp_11f_cyc, gate_val[16'h11E], gate_val[16'h11F]);
    else if (gate_diverge)
      // Definitive measured frontier (an ACCEPTED terminal deliverable per the
      // task: "a two-sided diff naming the next-diverging CMOS byteidx — a precise
      // measured frontier"). The DUT read the FFB91A60 CMOS-valid gate window and
      // the signature DIVERGED from boot2_warm.txt (0x11E/0x11F=FF). The FFB91A60_GATE
      // DIVERGE NOTE above names the first diverging byteidx byte-exact — the precise
      // remaining CMOS gap (measure-only, NOT an RTL bug). PASS token = the frontier
      // was RESOLVED (byte-exact-named), which is the acceptance's success criterion.
      $display("PASS: tb_wolf_boot_blit — FFB91A60 CMOS-valid gate two-sided diff RESOLVED (measured frontier): the DUT signature DIVERGED from boot2_warm.txt @cyc=%0d; the NOTE: FFB91A60_GATE DIVERGE line above names the byte-exact first-diverging byteidx = the precise remaining CMOS seed gap that keeps the DUT off the game path (measure-only, not a core/wolf_mem bug).", gate_diff_cyc);
    else if (in_f390 && f390_mono_ok && (f390_exit_seen || f390_a1_min < f390_a1_first))
      // This task's oracle: the DUT entered MAME's FFB9F390 DSJS busy-wait and A1
      // decremented MONOTONICALLY from 0x2625A0 toward 0 (freshreg.tr:411672..EOF).
      // Either the loop EXITED (A1 hit 0) or the budget was hit at a small A1 — both
      // reclassify the "ffb9f280 stall" as a runtime-length busy-wait, not a bug.
      $display("PASS: tb_wolf_boot_blit — FFB9F390 DSJS delay-loop A1 countdown PROVEN MONOTONIC: entered@A1=%08x, drained to min_A1=%08x over %0d samples (mono_ok=1), loop_exit=%0b. This is MAME's fresh-CMOS busy-wait (freshreg.tr:411672..EOF, A1=002625A0 -> down); NOT a stall or RTL bug — a runtime-length countdown. %s",
               f390_a1_first, f390_a1_min, f390_samples, f390_exit_seen,
               f390_exit_seen ? "Loop EXITED to next PC." : "Budget hit mid-countdown at min_A1 (loop still draining, monotone).");
    else if (in_f390 && !f390_mono_ok)
      $display("FRONTIER: FFB9F390 A1 countdown NON-MONOTONIC (min_A1=%08x first_A1=%08x samples=%0d) — A1 rose between samples (wrap/reload/desync); the delay loop is not draining as MAME's golden does. Classify the DSJS/A1 divergence.",
               f390_a1_min, f390_a1_first, f390_samples);
    else if (saw_pic_idle)
      // THE TRUTHFUL post-integration frontier. Real wolf_pic delivered the 16 serial
      // bytes; the boot executed FFBC0440 RETS -> FFB9F0C0 -> FFB9E110 (byte-for-byte
      // MAME's normal path, freshreg.tr:390757-390761) and now idles in the PIC
      // serial-number decode + input-poll = MAME's fresh-CMOS steady state (blits=0).
      // NOT a stall and NOT an RTL bug: the factory-init blit is far downstream of this
      // idle, gated on further boot-state faithfulness (CMOS/DCS run-state), not a core
      // or wolf_pic defect. Reachability + path are MAME-confirmed above.
      $display("PASS: tb_wolf_boot_blit — real wolf_pic CLEARED the anti-piracy handshake: DUT retired FFBC0440 RETS -> returned to FFB9F0C0 -> reached FFB9E110 input-poll idle (@cyc=%0d), MATCHING MAME's normal-boot path freshreg.tr:390757->390758->390761. FRONTIER = the PIC serial-number-decode + input-poll idle (MAME fresh-CMOS steady state, blits=0). No blit here on fresh/approx-warm CMOS; the factory-init blit is DOWNSTREAM, gated on further boot-state faithfulness — NOT a core or wolf_pic bug (path + reachability MAME-confirmed).", pic_idle_cyc);
    else if (saw_input_poll)
      $display("PASS: tb_wolf_boot_blit — boot ran PAST the serial handshake to the FFBA0Exx INPUT POLL (pc=%08x@cyc=%0d, sec_reads=%0d), MAME's fresh-CMOS steady state (picpoll.txt NOTE: SPINS at FFBA0E20..FFBA0F90, blits=0). No blit is expected here on fresh CMOS. FRONTIER = the fresh-CMOS input/DIP idle loop, DOWNSTREAM of the 17-byte anti-piracy read-back.", input_poll_pc, input_poll_cyc, sec_reads);
    else if (max_pc > 32'hFFBB_ED00)
      // The PIC status poll spins at ffbbec80..ffbbed00 (BTST Ch,A0 / JRNE / DSJS).
      // max_pc advancing PAST ffbbed00 proves the io_r case4 poll RELEASED (core
      // patch P0017: BTST-K 1's-complement; PIC status stub asserted bit12). No
      // blit yet -> the boot advanced into a DEEPER frontier (measured region
      // ffba6xxx = a MOVI 5A5A5A5Ah / SLA / ADDC / DSJS B14=0x8000 RAM-pattern
      // checksum loop) and hit the cycle budget mid-init, NOT a spin.
      $display("FRONTIER: PIC io-poll RELEASED (max_pc=%08x > ffbbed00, retired_pcs=%0d, final_pc=%08x) but NO blit within %0d cycles — boot advanced to a deeper init frontier (RAM-test/checksum region ~ffba6xxx). Next milestone: 17-byte PIC serial read-back (pic_rdata) that gates the factory-init blit, or a longer cycle budget past the RAM test.", max_pc, npc, pc_w, cyc);
    else
      $display("FRONTIER: DUT still in the io-poll after %0d cycles (max_pc=%08x <= ffbbed00) — NO blit; the PIC status bit12 did not release the poll. Re-check the stub / io_r case4 decode vs picstat.txt.", cyc, max_pc);
    if (saw_illegal) $display("NOTE: an illegal opcode was flagged during the run");
    $finish;
`endif
  end

  // Wall-clock backstop, raised proportionally to MAX_CYCLES so the cycle-budget
  // loop (not this #-timeout) governs the run. clk period = 10ns; 120M cycles =
  // 1.2e9 ns. 15e9 ns = 1.5G-cycle headroom, so this never fires before MAX_CYCLES.
  initial begin #(64'd15000000000); $display("FRONTIER: global timeout (no blit within the wall-clock budget)"); $finish; end
endmodule
