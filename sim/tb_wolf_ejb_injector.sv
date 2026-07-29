`timescale 1ns/1ps
`default_nettype none

module tb_wolf_ejb_injector;
  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic rst = 1'b1;
  logic frame_tick = 1'b0;
  logic trigger = 1'b0;
  logic [2:0] game_profile = 3'd0;
  logic p1_block;
  logic p2_block;
  logic busy;
  integer errors = 0;

  wolf_ejb_injector dut (
    .clk(clk), .rst(rst), .frame_tick(frame_tick), .trigger(trigger),
    .game_profile(game_profile), .p1_block(p1_block),
    .p2_block(p2_block), .busy(busy)
  );

  task automatic step_clock;
    begin
      @(negedge clk);
      @(posedge clk);
      #1;
    end
  endtask

  task automatic pulse_trigger;
    begin
      @(negedge clk);
      trigger = 1'b1;
      @(posedge clk);
      #1;
      @(negedge clk);
      trigger = 1'b0;
      @(posedge clk);
      #1;
    end
  endtask

  task automatic tick_frame;
    begin
      @(negedge clk);
      frame_tick = 1'b1;
      @(posedge clk);
      #1;
      @(negedge clk);
      frame_tick = 1'b0;
      @(posedge clk);
      #1;
    end
  endtask

  function automatic logic press_is_p1(input integer press_index);
    begin
      press_is_p1 =
        ((press_index >= 0)  && (press_index <= 4))  ||
        ((press_index >= 15) && (press_index <= 17)) ||
        ((press_index >= 19) && (press_index <= 20)) ||
        ((press_index >= 23) && (press_index <= 25));
    end
  endfunction

  task automatic fail(input string message);
    begin
      $display("FAIL: %s", message);
      errors = errors + 1;
    end
  endtask

  integer frame_index;
  integer press_index;
  logic expected_down;
  logic expected_p1;
  initial begin
    repeat (3) @(posedge clk);
    rst = 1'b0;
    step_clock();

    // The shared master exposes the OSD row for every MRA, but only the two MK
    // profile bytes may consume it.
    game_profile = 3'd0;
    pulse_trigger();
    if (busy || p1_block || p2_block)
      fail("non-MK profile accepted EJB trigger");

    game_profile = 3'd2;
    pulse_trigger();
    if (!busy || !p1_block || p2_block)
      fail("MK3 did not begin with P1 Block");

    // MAME oracle: 30 presses, each exactly 2 frames down + 2 frames up.
    for (frame_index = 0; frame_index < 120; frame_index = frame_index + 1) begin
      press_index = frame_index / 4;
      expected_down = ((frame_index % 4) < 2);
      expected_p1 = press_is_p1(press_index);
      if (!busy) begin
`ifdef MUTATE_EJB_LAST3
        $display("MUTANT_CAUGHT: final P2 group ended before frame 120");
`endif
        fail($sformatf("busy ended early at frame %0d", frame_index));
      end
      if (p1_block !== (expected_down && expected_p1))
        fail($sformatf("P1 mismatch frame=%0d press=%0d got=%0b",
                       frame_index, press_index, p1_block));
      if (p2_block !== (expected_down && !expected_p1))
        fail($sformatf("P2 mismatch frame=%0d press=%0d got=%0b",
                       frame_index, press_index, p2_block));
      tick_frame();
    end
    if (busy || p1_block || p2_block)
      fail("sequence did not finish after the final two-frame release");

    // UMK3 is accepted, and changing to any other MRA profile aborts before
    // a synthetic Block can leak onto that harness.
    game_profile = 3'd3;
    pulse_trigger();
    if (!busy || !p1_block || p2_block)
      fail("UMK3 did not accept EJB trigger");
    game_profile = 3'd4;
    step_clock();
    if (busy || p1_block || p2_block)
      fail("profile change did not abort EJB injection");

    if (errors == 0) $display("PASS: tb_wolf_ejb_injector");
    else             $fatal(1, "tb_wolf_ejb_injector: %0d error(s)", errors);
    $finish;
  end
endmodule

`default_nettype wire
