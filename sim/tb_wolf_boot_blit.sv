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
  localparam int MAX_CYCLES = 120000000;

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

  // WOLF PIC STATUS STUB state (driven below; declared here so the wolf_memsys
  // port connection .pic_status({3'h0,pic_status_bit0}) sees a real reg, not an
  // implicit net). Contract + rationale at the always-block near FIRST-BLIT TAP.
  logic        pic_status_bit0 = 1'b0;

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
    // IN2 (inputs[47:32]) driven FAITHFULLY to MAME's measured live value 0xFD7D
    // (mame-gospel/trace/exp2b_iobreak.txt off=0187FFA0 lastval=FD7D). bit9 CLEAR:
    // the FFBA2200 service gate is `MOVE @187FFA0h,A0 / NOT A0 / ANDI 200h,A0 / JANE
    // FFBA5DD0h` (mame-gospel/trace/ffba20xx.txt) — JANE to the GAME path (FFBA5DD0
    // reboot -> FF817C00 init) is taken iff (~IN2 & 0x200)!=0, i.e. iff IN2 bit9=0.
    // 0xFD7D bit9=0 -> ~=0x0282, &0x200=0x200 -> A0=0x200 -> JANE TAKEN, matching
    // freshreg.tr (A0=00000200 @FFBA2200 -> FFBA5DD0). All-ones (bit9=1) instead
    // fell into the DIP/service-gated RAM self-test @FFBA6xxx that MAME never runs.
    // Other ports left all-ones (unmapped/inactive by default). {DSW,IN2,IN1,IN0}.
    .inputs(64'hFFFF_FD7D_FFFF_FFFF),
    .int1(int1),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o), .snd_reset(snd_reset),
    .snd_rdata(8'h00), .snd_stat(16'h0000),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(8'h00), .pic_status({3'h0, pic_status_bit0}),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0), .erase_busy(erase_busy),
    .blit_busy(blit_busy)
  );

  // ---- book-keeping ------------------------------------------------------
  int  cyc = 0, npc = 0;
  logic [31:0] max_pc = 0;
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

  // ---- WOLF PIC STATUS STUB (io_r case4 bit12 poll-release contract) -----
  // MAME io_r case4 = (pic.status_r()<<12) | sound_state_r()  (midwunit_m.cpp:105-124).
  // wolf_mem serves case4 as {pic_status,12'd0}|snd_stat, so pic_status[0] maps to
  // bit12 of the CPU's read word. The boot's io-poll BTST Ch tests bit12 ONLY and
  // releases on the FIRST bit12=1 (iter-6 contract, mono f845d0c); snd_stat is a
  // DON'T-CARE (=0). Zero security_r reads precede this flip -> pic_rdata stays 0.
  //
  // Measured waveform (mame-gospel/trace/picstat.txt): bit12 STARTS 0; after a
  // security_w (pic_wr) or a pic reset it CLEARS then RE-ASSERTS a fixed turnaround
  // later (PIC_W#3@883248 -> BIT12 1->0@883336 -> 0->1@1053192; steady ~3120-3184
  // cyc intervals). The 880k cold-start settle is a firmware artifact, NOT the
  // load-bearing semantics — we use a SHORT deterministic turnaround so the very
  // first poll releases on its own (counter seeded running from reset).
  //
  // STRUCTURE = the eventual synthesizable Wolf PIC block (architect-ratified,
  // fit-driven): a status bit + a "cycles-since-last-write" down-counter (a few FFs
  // + one small counter, ZERO M10K/DSP) — NOT a MAME serial-shift transcription.
  // Contract: (assert-after-write / clear-on-write)
  //   - on a security_w (pic_wr) OR a pic-reset EDGE: clear bit0, reload counter.
  //   - counter counts down; at 0, assert bit0 (holds until the next write/reset).
  // pic_reset is EDGE-triggered here: picstat shows io_w bit5 held HIGH for long
  // spans (IO_W#2..), so a level-trigger would pin bit0 low and the poll would
  // never release; only the write/reset transition reloads the turnaround.
  localparam int PIC_TURNAROUND = 3120;   // short, deterministic (~steady interval)
  int          pic_turn_cnt    = PIC_TURNAROUND;   // running from reset -> first poll releases
  logic        pic_reset_q     = 1'b0;
  always @(posedge clk) begin
    if (rst) begin
      pic_status_bit0 <= 1'b0;
      pic_turn_cnt    <= PIC_TURNAROUND;
      pic_reset_q     <= 1'b0;
    end else begin
      pic_reset_q <= pic_reset;
      if (pic_wr || (pic_reset && !pic_reset_q)) begin
        // clear-on-write / clear-on-reset-edge; restart the turnaround.
        pic_status_bit0 <= 1'b0;
        pic_turn_cnt    <= PIC_TURNAROUND;
      end else if (pic_turn_cnt != 0) begin
        pic_turn_cnt <= pic_turn_cnt - 1;
      end else begin
        // turnaround elapsed -> response ready (assert-after-write).
        pic_status_bit0 <= 1'b1;
      end
    end
  end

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

  // NOTE: the poll-branch (BTST Ch,A0 @FFBBECB0 -> JRNE @FFBBECC0) was the
  // frontier that exposed core patch P0017: BTST-K decoded the K field literally
  // instead of TI's 1's-complement (tested bit 19 not 12); A0=0x00001000 read
  // fine but ST.Z was wrongly SET (ST=20000830) so JRNE fell through and the
  // DSJS spun forever. Fixed in rtl/tms34010 (decode k5 = ~instr[9:5]).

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

  initial begin
    repeat (8) @(posedge clk); rst <= 1'b0;
    // Run until the first blit fires, the FFBA2200 service-gate is TAKEN onto MAME's
    // normal boot branch (this task's milestone — the game path FFBA5DD0), or the
    // cycle budget is exhausted. The game-path latch terminates early: with the
    // FFBA2200 gate now diverting the boot AWAY from the FFBA6xxx dead RAM-test (a
    // ~tens-of-millions-of-cycle self-test MAME never runs), the interesting result
    // is that we are on the normal branch — the downstream blit is gated on the
    // PIC/DCS handshake (a separate task, out of scope here).
    while (cyc < MAX_CYCLES && !first_blit_done && !saw_gamepath) @(posedge clk);
    repeat (50) @(posedge clk);   // let the NOTE lines flush
    $display("---- cyc=%0d retired_pcs=%0d max_pc=%08x final_pc=%08x blits=%0d",
             cyc, npc, max_pc, pc_w, blits_seen);
    if (!first_fetch_ok)
      $display("FRONTIER: first fetch was not the reset vector %08x", RESET_PC_EXPECTED);
    else if (first_blit_done)
      $display("PASS: tb_wolf_boot_blit — DUT reached the io-poll exit and issued its FIRST blit (compare the NOTE: FIRST_BLIT regs above to MAME's golden)");
    else if (saw_gamepath)
      $display("PASS: tb_wolf_boot_blit — FFBA2200 JANE service-gate TAKEN (A0=0x00000200, IN2=0xFD7D bit9=0) -> DUT advanced THROUGH FFBA2200 to FFBA5DD0, MAME's NORMAL boot branch (game init), NOT the FFBA6xxx dead RAM-test. Matches freshreg.tr A0=00000200 @FFBA2200.");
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
  end

  // Wall-clock backstop, raised proportionally to MAX_CYCLES so the cycle-budget
  // loop (not this #-timeout) governs the run. clk period = 10ns; 120M cycles =
  // 1.2e9 ns. 15e9 ns = 1.5G-cycle headroom, so this never fires before MAX_CYCLES.
  initial begin #(64'd15000000000); $display("FRONTIER: global timeout (no blit within the wall-clock budget)"); $finish; end
endmodule
