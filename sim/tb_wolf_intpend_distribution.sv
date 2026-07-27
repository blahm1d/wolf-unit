// -----------------------------------------------------------------------------
// tb_wolf_intpend_distribution.sv
//
// SHARED-P0016 (INTPEND write-zero-to-clear) RISK INSTRUMENT -- not a pass/fail
// gate. A pass/fail suite cannot see UNDER-SERVICING: the interrupt line settles
// somewhere legal and every existing assertion is still satisfied. This TB
// therefore reports DISTRIBUTIONS, and the operator compares two runs of the
// SAME title that differ only in rtl/tms34010/rtl/io/tms34010_io_regs.sv.
//
// Stimulus is identical between the two runs (same ROM, same inputs, same
// cycle budget, no early stop, no golden). The ONE variable is the RTL.
//
// Reported per run:
//   INT1_ASSERT   rising edges of wolf_memsys.int1              (offered)
//   INT1_SERVICE  fetches of the INT1 vector 0xFFFFFFC0         (taken)
//   INT1_HIGH     cycles the line spent asserted                (pressure)
//   BLITS         falling edges of blit_busy                    (work completed)
//   BLIT_BUSY     cycles the blitter spent busy
//   trigger-to-completion spread: min / mean / max / p50 / p90 over each
//   blit_busy high interval, plus a decade histogram.
//
// UNDER-SERVICING signature to look for: INT1_SERVICE falls while INT1_ASSERT
// holds or rises, or BLITS falls, or the completion spread's upper tail grows.
// OVER-SERVICING (the defect being fixed) signature: INT1_HIGH pinned at ~100%
// with INT1_SERVICE unbounded.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_intpend_distribution;
  import tms34010_pkg::*;

`ifndef RUN_CYCLES
  `define RUN_CYCLES 3_000_000
`endif
  localparam int MAX_CYCLES = `RUN_CYCLES;

`ifdef OPEN_ICE_PROF
  localparam string GAME = "openice";
  localparam string ROM_HEX = "build/game_profiles/openice_maindata.hex";
  localparam string GFX_HEX = "build/openice_gfx.hex";
  localparam logic [63:0] INPUTS = 64'hEBBE_FFFF_FFFF_FFFF;
  localparam logic [2:0]  GAME_PROFILE = 3'd0;
`elsif WWF_MANIA_PROF
  localparam string GAME = "wwfmania";
  localparam string ROM_HEX = "build/game_profiles/wwfmania_maindata.hex";
  localparam string GFX_HEX = "nbahangt_empty_gfx.hex";
  localparam logic [63:0] INPUTS = 64'h7FFD_FFFF_FFFF_FFFF;
  localparam logic [2:0]  GAME_PROFILE = 3'd1;
`elsif MK3_PROF
  localparam string GAME = "mk3";
  localparam string ROM_HEX = "build/game_profiles/mk3_maindata.hex";
  localparam string GFX_HEX = "nbahangt_empty_gfx.hex";
  localparam logic [63:0] INPUTS = 64'hFD7D_FFFF_FFFF_FFFF;
  localparam logic [2:0]  GAME_PROFILE = 3'd2;
`elsif UMK3_PROF
  localparam string GAME = "umk3";
  localparam string ROM_HEX = "build/umk3_maindata.hex";
  localparam string GFX_HEX = "build/umk3_gfx.hex";
  localparam logic [63:0] INPUTS = 64'hFD7D_FFFF_FFFF_FFFF;
  localparam logic [2:0]  GAME_PROFILE = 3'd3;
`elsif HANGTIME_PROF
  localparam string GAME = "nbahangt";
  localparam string ROM_HEX = "build/nbahangt_l13_maindata.hex";
  localparam string GFX_HEX = "build/nbahangt_gfx.hex";
  localparam logic [63:0] INPUTS = 64'h7FFD_FFFF_FFFF_FFFF;
  localparam logic [2:0]  GAME_PROFILE = 3'd4;
`elsif NBAMAX_PROF
  localparam string GAME = "nbamax";
  localparam string ROM_HEX = "build/game_profiles/nbamax_maindata.hex";
  localparam string GFX_HEX = "nbahangt_empty_gfx.hex";
  localparam logic [63:0] INPUTS = 64'h7FFD_FFFF_FFFF_FFFF;
  localparam logic [2:0]  GAME_PROFILE = 3'd5;
`elsif RWT_PROF
  localparam string GAME = "rmpgwt";
  localparam string ROM_HEX = "build/rmpgwt_maindata.hex";
  localparam string GFX_HEX = "nbahangt_empty_gfx.hex";
  localparam logic [63:0] INPUTS = 64'hFBBE_FFFF_FFFF_FFFF;
  localparam logic [2:0]  GAME_PROFILE = 3'd6;
`else
  initial $fatal(1, "select a *_PROF title define");
`endif

  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;

  logic                        mem_req, mem_we;
  logic [ADDR_WIDTH-1:0]       mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size;
  logic [DATA_WIDTH-1:0]       mem_wdata, mem_rdata;
  logic                        mem_ack;

  logic        src_req, src_ack, src_active, src_stream;
  logic [31:0] src_addr;
  logic  [7:0] src_data;
  logic        int1, blit_busy, erase_busy, watchdog_kick;
  logic        snd_data_wr, snd_data_rd, snd_reset;
  logic  [7:0] snd_data_o, snd_rdata;
  logic [15:0] snd_stat;
  logic        pic_wr, pic_reset;
  logic  [7:0] pic_wdata;
  logic  [1:0] gfxbank_o;
  core_state_t state_w;
  logic [31:0] pc_w;
  logic [15:0] instr_w;
  logic        illegal_w;

  tms34010_core u_cpu (
    .clk(clk), .ce_cpu(1'b1), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w),
    .illegal_opcode_o(illegal_w), .lint1_in(int1)
  );

  wolf_memsys #(
    .ROM_WORDS(32'h80000), .ROM_PROG_OFF(28'h0),
    .ROM_HEX(ROM_HEX), .GFX_HEX(GFX_HEX)
  ) u_sys (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .inputs(INPUTS), .game_profile(GAME_PROFILE), .int1(int1),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o),
    .snd_data_rd(snd_data_rd), .snd_reset(snd_reset),
    .snd_rdata(snd_rdata), .snd_stat(snd_stat),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0),
    .erase_busy(erase_busy), .blit_busy(blit_busy)
  );

  wolf_dcs_stub u_dcs_stub (
    .clk(clk), .rst(rst), .snd_reset(snd_reset),
    .snd_data_wr(snd_data_wr), .snd_data_i(snd_data_o),
    .snd_data_rd(snd_data_rd), .snd_rdata(snd_rdata), .snd_stat(snd_stat)
  );

  // ---------------------------------------------------------------------------
  // Instrumentation
  // ---------------------------------------------------------------------------
  localparam logic [31:0] INT1_VECTOR = 32'hFFFF_FFC0;
  localparam int NBUCK = 8;                 // decade-ish buckets for busy length

  int cyc = 0;
  int retired = 0;
  // EXERCISE VALIDATION. A zero in the distribution is only evidence if the
  // changed line was actually reached. These three counters prove it:
  //   RETIRED     the CPU is executing at all
  //   INTPEND_WR  the modified branch (idx == IO_IDX_INTPEND) was taken
  //   X1P_HIGH    cycles INTPEND[1] (X1P) was set -- the bit the fix stops
  //               software from latching stuck-1
  int intpend_wr = 0, x1p_high = 0, x1p_set_after_wr = 0;
  int int1_assert = 0, int1_service = 0, int1_high = 0;
  int blits = 0, blit_busy_cycles = 0;
  int wd_kicks = 0, illegal_cnt = 0;
  int cur_busy = 0;
  int bmin = 32'h7FFF_FFFF, bmax = 0;
  int buck [0:NBUCK-1];
  // reservoir of completion lengths for percentiles (bounded, deterministic)
  localparam int NSAMP = 4096;
  int samp [0:NSAMP-1];
  int nsamp = 0;

  logic int1_q = 1'b0, busy_q = 1'b0, ack_q = 1'b0, wd_q = 1'b0;

  function automatic int bucket_of(input int n);
    if      (n <      16) bucket_of = 0;
    else if (n <      64) bucket_of = 1;
    else if (n <     256) bucket_of = 2;
    else if (n <    1024) bucket_of = 3;
    else if (n <    4096) bucket_of = 4;
    else if (n <   16384) bucket_of = 5;
    else if (n <   65536) bucket_of = 6;
    else                  bucket_of = 7;
  endfunction

  integer bi;
  initial for (bi = 0; bi < NBUCK; bi = bi + 1) buck[bi] = 0;

  always @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;

    // ---- exercise validation (hierarchical, read-only) ----
    if (mem_req && mem_ack && !ack_q && (state_w == CORE_FETCH))
      retired <= retired + 1;
    if (u_cpu.u_io_regs.req && u_cpu.u_io_regs.we && u_cpu.u_io_regs.is_io
        && (u_cpu.u_io_regs.idx == IO_IDX_INTPEND)) begin
      intpend_wr <= intpend_wr + 1;
      if (u_cpu.u_io_regs.io_reg[IO_IDX_INTPEND][1]) x1p_set_after_wr <= x1p_set_after_wr + 1;
    end
    if (u_cpu.u_io_regs.io_reg[IO_IDX_INTPEND][1]) x1p_high <= x1p_high + 1;

    // ---- INT1 line ----
    int1_q <= int1;
    if (int1 && !int1_q) int1_assert  <= int1_assert + 1;
    if (int1)            int1_high    <= int1_high + 1;

    // INT1 vector fetch == the interrupt was actually TAKEN.
    ack_q <= (mem_req && mem_ack);
    if (mem_req && mem_ack && !ack_q && !mem_we && (mem_addr == INT1_VECTOR))
      int1_service <= int1_service + 1;

    // ---- blitter ----
    busy_q <= blit_busy;
    if (blit_busy) begin
      blit_busy_cycles <= blit_busy_cycles + 1;
      cur_busy         <= cur_busy + 1;
    end
    if (!blit_busy && busy_q) begin           // completion edge
      blits <= blits + 1;
      if (cur_busy < bmin) bmin <= cur_busy;
      if (cur_busy > bmax) bmax <= cur_busy;
      // ASE 17.0 crashes on a function call used as a non-blocking LHS index
      // (vgenexpr.c:16716), so the bucket select is spelled out.
      if      (cur_busy <     16) buck[0] <= buck[0] + 1;
      else if (cur_busy <     64) buck[1] <= buck[1] + 1;
      else if (cur_busy <    256) buck[2] <= buck[2] + 1;
      else if (cur_busy <   1024) buck[3] <= buck[3] + 1;
      else if (cur_busy <   4096) buck[4] <= buck[4] + 1;
      else if (cur_busy <  16384) buck[5] <= buck[5] + 1;
      else if (cur_busy <  65536) buck[6] <= buck[6] + 1;
      else                        buck[7] <= buck[7] + 1;
      if (nsamp < NSAMP) begin
        samp[nsamp] <= cur_busy;
        nsamp <= nsamp + 1;
      end
      cur_busy <= 0;
    end

    wd_q <= watchdog_kick;
    if (watchdog_kick && !wd_q) wd_kicks <= wd_kicks + 1;
    if (illegal_w) illegal_cnt <= illegal_cnt + 1;
  end

  // ---------------------------------------------------------------------------
  task automatic report_stats;
    int i, j, t, p50, p90;
    real mean;
    begin
      // insertion sort (nsamp <= 4096)
      for (i = 1; i < nsamp; i = i + 1) begin
        t = samp[i]; j = i - 1;
        while (j >= 0 && samp[j] > t) begin samp[j+1] = samp[j]; j = j - 1; end
        samp[j+1] = t;
      end
      mean = 0.0;
      for (i = 0; i < nsamp; i = i + 1) mean = mean + samp[i];
      if (nsamp > 0) mean = mean / nsamp;
      p50 = (nsamp > 0) ? samp[(nsamp * 50) / 100] : 0;
      p90 = (nsamp > 0) ? samp[(nsamp * 90) / 100] : 0;

      $display("DIST game=%s variant=%s cycles=%0d", GAME, `VARIANT_NAME, cyc);
      $display("DIST   RETIRED       %0d", retired);
      $display("DIST   INTPEND_WR    %0d   (changed branch taken)", intpend_wr);
      $display("DIST   X1P_STUCK_WR  %0d   (INTPEND writes leaving X1P set)", x1p_set_after_wr);
      $display("DIST   X1P_HIGH      %0d   (cycles X1P latched)", x1p_high);
      $display("DIST   INT1_ASSERT   %0d", int1_assert);
      $display("DIST   INT1_SERVICE  %0d", int1_service);
      $display("DIST   INT1_HIGH     %0d  (%0d ppm of run)",
               int1_high, (cyc > 0) ? (int1_high / (cyc / 1000000 > 0 ? cyc/1000000 : 1)) : 0);
      $display("DIST   BLITS         %0d", blits);
      $display("DIST   BLIT_BUSY     %0d", blit_busy_cycles);
      $display("DIST   WD_KICKS      %0d", wd_kicks);
      $display("DIST   ILLEGAL       %0d", illegal_cnt);
      if (nsamp > 0)
        $display("DIST   SPREAD min=%0d p50=%0d p90=%0d max=%0d mean=%0.1f n=%0d",
                 bmin, p50, p90, bmax, mean, nsamp);
      else
        $display("DIST   SPREAD (no completed blits)");
      $display("DIST   HIST <16=%0d <64=%0d <256=%0d <1k=%0d <4k=%0d <16k=%0d <64k=%0d >=64k=%0d",
               buck[0], buck[1], buck[2], buck[3], buck[4], buck[5], buck[6], buck[7]);
      $display("DIST_END");
    end
  endtask

  initial begin
    repeat (8) @(posedge clk);
    rst <= 1'b0;
    while (cyc < MAX_CYCLES) @(posedge clk);
    report_stats;
    $finish;
  end
endmodule
`default_nettype wire
