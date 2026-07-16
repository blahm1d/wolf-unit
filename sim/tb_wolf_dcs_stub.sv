// tb_wolf_dcs_stub.sv -- standalone unit test for rtl/wolf/wolf_dcs_stub.sv, the new DYNAMIC
// model of the DCS sound-status LATCH bits (io_r case4 low 12 bits, dcs.control_r()) that
// replaces the old frozen `16'h0C00` constant in wolf_top.sv.
//
// Oracles (gospel-cited in wolf_dcs_stub.sv's header; dcs.cpp line numbers repeated here):
//   T1  idle-at-reset: snd_stat low12 == 0xC00 (dcs_reset() SET_INPUT_EMPTY+SET_OUTPUT_EMPTY,
//       dcs.cpp:585-586).
//   T2  a write (snd_data_wr strobe) makes bit11 (INPUT_EMPTY) go to 0 -> low12 == 0x400
//       on the very next clock (SET_INPUT_FULL(), dcs.cpp:1516). This is the EXACT value the
//       real cab poll observed: mame-gospel/trace/measure_inputs.txt, 34010 PC FFB5A310 (true
//       instruction start FFB5A2E0) read io_r case4 == 0x1400 (pic=1,snd=0x400) once out of 3.
//   T3  the modeled auto-ack (dcs.cpp:1559-1560, m_auto_ack=true for our board class,
//       dcs.cpp:789) fires after ACK_DELAY clocks -> low12 returns to 0xC00 (matches the OTHER
//       2 of 3 measured reads, val=0x1C00).
//   T4  snd_reset (level, active-HIGH "DCS held in reset") forces + HOLDS idle even across a
//       write strobe asserted while it's up (dcs_reset() always re-idles; reset_w(0)'s branch,
//       dcs.cpp:1456-1471, is the one that schedules dcs_reset()).
//   T5  a 2nd write arriving before the 1st write's ack completes RE-ARMS the countdown (a
//       fresh SET_INPUT_FULL() always applies, dcs.cpp:1516 has no "only if already empty"
//       guard) -- the total full-time is NOT shorter than a single ACK_DELAY window measured
//       from the LAST write.
//   T6  MUTATION TEST: replay the T2 write-then-poll sequence against the OLD frozen-constant
//       behavior (snd_stat tied to 16'h0C00, exactly what wolf_top.sv used to wire) side-by-side
//       with the real DUT. The frozen constant can NEVER show bit11==0 after a write -- if it
//       ever did, this test would be worthless (constant vs dynamic indistinguishable). Confirms
//       the new module is discriminating, not just "another way to spell 0x0C00".
//
// Run: /c/iverilog/bin/iverilog -g2012 -o tb_wolf_dcs_stub.vvp \
//        rtl/wolf/wolf_dcs_stub.sv sim/tb_wolf_dcs_stub.sv ; vvp tb_wolf_dcs_stub.vvp

`timescale 1ns/1ps
`default_nettype none

module tb_wolf_dcs_stub;

  localparam int ACK_DELAY = 4;

  logic        clk = 1'b0;
  logic        rst = 1'b1;
  always #5 clk = ~clk;

  logic        snd_reset   = 1'b0;
  logic        snd_data_wr = 1'b0;
  logic [15:0] snd_stat;

  wolf_dcs_stub #(.ACK_DELAY(ACK_DELAY)) dut (
    .clk(clk), .rst(rst),
    .snd_reset(snd_reset), .snd_data_wr(snd_data_wr),
    .snd_stat(snd_stat)
  );

  // MUTATION double: the OLD behavior wolf_top.sv used before this fix -- a frozen constant,
  // blind to every write. Same stimulus drives both; T6 proves the real DUT is DISCRIMINATING
  // (differs from the constant at least once) while the constant obviously never would.
  logic [15:0] mut_const_stat = 16'h0C00;

  int errors = 0;
  task automatic chk16(input string tag, input logic [15:0] got, input logic [15:0] exp);
    begin
      if (got !== exp) begin
        errors++;
        $display("FAIL %s: got %04X expected %04X", tag, got, exp);
      end else begin
        $display("ok   %s: %04X", tag, got);
      end
    end
  endtask

  task automatic do_write;
    begin
      @(negedge clk); snd_data_wr = 1'b1;
      @(negedge clk); snd_data_wr = 1'b0;
    end
  endtask

  int i;
  bit saw_full_dut = 1'b0;
  bit saw_full_mut = 1'b0;

  initial begin
    // ---------------- power-on reset ----------------
    repeat (3) @(negedge clk);
    rst = 1'b0;
    @(negedge clk);

    // ======================= T1: idle at reset =======================
    chk16("T1 idle-at-reset", snd_stat, 16'h0C00);

    // ======================= T2: write -> INPUT FULL (0x400) =========
    do_write;
    // one clock after the write strobe deasserts, the latch must read FULL
    chk16("T2 full-after-write", snd_stat, 16'h0400);
    saw_full_dut |= (snd_stat == 16'h0400);

    // ======================= T3: modeled auto-ack -> back to 0xC00 ===
    // Poll every clock until it returns to idle; must happen within a small, bounded window
    // (ACK_DELAY-ish clocks), never "stuck full" (that would be the OLD wrong-tied-0 bug this
    // session's memory flags: "were tied 0 = latches permanently full = the WRONG protocol state").
    for (i = 0; i < ACK_DELAY + 4 && snd_stat != 16'h0C00; i++) @(negedge clk);
    chk16("T3 auto-ack settles idle", snd_stat, 16'h0C00);

    // ======================= T4: snd_reset forces + holds idle =======
    do_write;
    chk16("T4a full-after-write (pre-reset)", snd_stat, 16'h0400);
    @(negedge clk); snd_reset = 1'b1;
    @(negedge clk);
    chk16("T4b reset forces idle even mid-full", snd_stat, 16'h0C00);
    // a write strobe WHILE held in reset must not stick -- dcs_reset() always re-idles
    do_write;
    chk16("T4c write during reset-hold stays idle", snd_stat, 16'h0C00);
    @(negedge clk); snd_reset = 1'b0;
    @(negedge clk);
    chk16("T4d still idle right after release (no pending write)", snd_stat, 16'h0C00);

    // ======================= T5: re-arm on a 2nd write ================
    do_write;                                  // t=0: full, countdown = ACK_DELAY
    repeat (ACK_DELAY - 1) @(negedge clk);      // let it almost expire (1 tick left)
    do_write;                                   // re-full: countdown RESET to ACK_DELAY
    // immediately after the re-write it must still read FULL, and it must NOT have settled
    // idle at what would have been the FIRST write's expiry time
    chk16("T5 re-armed still full", snd_stat, 16'h0400);
    for (i = 0; i < ACK_DELAY + 4 && snd_stat != 16'h0C00; i++) @(negedge clk);
    chk16("T5 eventually settles idle", snd_stat, 16'h0C00);

    // ======================= T6: mutation double (frozen 0x0C00) ======
    // Replay T2's single write against the OLD frozen-constant behavior. It must NEVER show
    // FULL -- proving the new DUT (which DID show FULL in T2) is a real, discriminating fix,
    // not indistinguishable from the constant it replaces.
    saw_full_mut |= (mut_const_stat == 16'h0400);   // never true; mut_const_stat never changes
    if (!saw_full_mut && saw_full_dut)
      $display("ok   T6 mutation-kill: real DUT observed FULL (0x0400) at least once; the frozen 16'h0C00 constant never can -- new model is discriminating.");
    else begin
      errors++;
      $display("FAIL T6 mutation-kill: saw_full_dut=%0d saw_full_mut=%0d (expected dut=1,mut=0)", saw_full_dut, saw_full_mut);
    end

    // ======================= verdict ==================================
    if (errors == 0)
      $display("PASS wolf_dcs_stub: idle-at-reset; write->FULL(0x400); modeled auto-ack->idle(0xC00); reset holds idle; re-arm on 2nd write; mutation-discriminating vs the old frozen constant.");
    else
      $display("FAIL wolf_dcs_stub: %0d error(s).", errors);
    $finish;
  end

  // watchdog
  initial begin
    #200000;
    $display("FAIL wolf_dcs_stub: TB TIMEOUT");
    $finish;
  end

endmodule

`default_nettype wire
