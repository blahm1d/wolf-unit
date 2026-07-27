`timescale 1ns/1ps
`default_nettype none

module tb_wolf_game_inputs;
  logic [15:0] j0 = 16'h0000;
  logic [15:0] j1 = 16'h0000;
  logic [15:0] j2 = 16'h0000;
  logic [15:0] j3 = 16'h0000;
  logic [31:0] status = 32'h0000_0000;

  logic [15:0] oi_in0, oi_in1, oi_in2, oi_dsw;
  logic [15:0] ww_in0, ww_in1, ww_in2, ww_dsw;
  logic [15:0] mk_in0, mk_in1, mk_in2, mk_dsw;
  logic [2:0]  game_profile = 3'd3;
  logic [15:0] rt_in0, rt_in1, rt_in2, rt_dsw;

  wolf_game_inputs #(.PROFILE(0)) openice (
    .game_profile(3'd0),
    .joystick_0(j0), .joystick_1(j1), .joystick_2(j2), .joystick_3(j3),
    .status(status), .in0(oi_in0), .in1(oi_in1), .in2(oi_in2), .dsw(oi_dsw));
  wolf_game_inputs #(.PROFILE(1)) wwfmania (
    .game_profile(3'd1),
    .joystick_0(j0), .joystick_1(j1), .joystick_2(j2), .joystick_3(j3),
    .status(status), .in0(ww_in0), .in1(ww_in1), .in2(ww_in2), .dsw(ww_dsw));
  wolf_game_inputs #(.PROFILE(2)) mk3 (
    .game_profile(3'd2),
    .joystick_0(j0), .joystick_1(j1), .joystick_2(j2), .joystick_3(j3),
    .status(status), .in0(mk_in0), .in1(mk_in1), .in2(mk_in2), .dsw(mk_dsw));
  wolf_game_inputs #(.PROFILE(3), .RUNTIME_SELECT(1'b1)) runtime_profile (
    .game_profile(game_profile),
    .joystick_0(j0), .joystick_1(j1), .joystick_2(j2), .joystick_3(j3),
    .status(status), .in0(rt_in0), .in1(rt_in1), .in2(rt_in2), .dsw(rt_dsw));

  int errors = 0;

  task automatic clear_inputs;
    begin
      j0 = 16'h0000; j1 = 16'h0000; j2 = 16'h0000; j3 = 16'h0000;
      status = 32'h0000_0000;
      game_profile = 3'd3;
      #1;
    end
  endtask

  task automatic check16(input string name, input logic [15:0] got,
                         input logic [15:0] expected);
    begin
      if (got !== expected) begin
        $display("FAIL %-30s got=%04x expected=%04x", name, got, expected);
        errors++;
      end else begin
        $display("ok   %-30s %04x", name, got);
      end
    end
  endtask

  initial begin
    clear_inputs();
    check16("openice idle IN0", oi_in0, 16'hFFFF);
    check16("openice idle IN1", oi_in1, 16'hFFFF);
    check16("openice idle IN2", oi_in2, 16'hFFFF);
    check16("openice 2P DSW", oi_dsw, 16'hEBBE);
    check16("wwf idle DSW", ww_dsw, 16'h7FFD);
    check16("mk3 idle DSW", mk_dsw, 16'hFD7D);

    j0[4] = 1'b1; #1; check16("openice P1 Turbo", oi_in0, 16'hFFBF);
    clear_inputs(); j0[5] = 1'b1; #1; check16("openice P1 Shoot", oi_in0, 16'hFFEF);
    clear_inputs(); j0[6] = 1'b1; #1; check16("openice P1 Pass", oi_in0, 16'hFFDF);
    clear_inputs(); j2[4] = 1'b1; #1; check16("openice P3 Turbo", oi_in1, 16'hFFBF);
    clear_inputs(); j3[8] = 1'b1; #1; check16("openice P4 Coin", oi_in2, 16'hFEFF);
    clear_inputs(); status[12] = 1'b1; #1; check16("openice 4P DSW", oi_dsw, 16'hFBBE);
    status[8] = 1'b1; #1; check16("openice Test on", oi_dsw, 16'h7BBE);

    clear_inputs(); j0[4] = 1'b1; #1; check16("wwf P1 Punch", ww_in0, 16'hFFEF);
    clear_inputs(); j0[5] = 1'b1; #1; check16("wwf P1 Defense", ww_in0, 16'hFFDF);
    clear_inputs(); j0[6] = 1'b1; #1; check16("wwf P1 Power Punch", ww_in0, 16'hFFBF);
    clear_inputs(); j0[7] = 1'b1; #1; check16("wwf P1 Kick", ww_in1, 16'hFFFE);
    clear_inputs(); j0[8] = 1'b1; #1; check16("wwf P1 Power Kick", ww_in1, 16'hFFFD);
    clear_inputs(); j0[9] = 1'b1; #1; check16("wwf P1 Start", ww_in2, 16'hFFFB);
    clear_inputs(); j0[10] = 1'b1; #1; check16("wwf P1 Coin", ww_in2, 16'hFFFE);
    clear_inputs(); status[8] = 1'b1; #1; check16("wwf Test on", ww_dsw, 16'h7FFC);

    clear_inputs(); j0[4] = 1'b1; #1; check16("mk3 P1 High Punch", mk_in0, 16'hFFEF);
    clear_inputs(); j0[5] = 1'b1; #1; check16("mk3 P1 Low Punch", mk_in1, 16'hFFFE);
    clear_inputs(); j0[6] = 1'b1; #1; check16("mk3 P1 Block", mk_in0, 16'hFFDF);
    clear_inputs(); j0[7] = 1'b1; #1; check16("mk3 P1 High Kick", mk_in0, 16'hFFBF);
    clear_inputs(); j0[8] = 1'b1; #1; check16("mk3 P1 Low Kick", mk_in1, 16'hFFFD);
    clear_inputs(); j0[9] = 1'b1; #1; check16("mk3 P1 Run", mk_in1, 16'hFFFB);
    clear_inputs(); j0[10] = 1'b1; #1; check16("mk3 P1 Start", mk_in2, 16'hFFFB);
    clear_inputs(); j0[11] = 1'b1; #1; check16("mk3 P1 Coin", mk_in2, 16'hFFFE);
    clear_inputs(); status[8] = 1'b1; #1; check16("mk3 Test on", mk_dsw, 16'hFD7C);

    clear_inputs(); status[10] = 1'b1; #1;
    check16("all profiles Volume Down", oi_in2, 16'hF7FF);
    check16("wwf Volume Down", ww_in2, 16'hF7FF);
    check16("mk3 Volume Down", mk_in2, 16'hF7FF);

    // The shipping master uses this runtime path, not the static compatibility
    // instances above. Exercise every profile ID and the unique harness deltas.
    clear_inputs(); game_profile = 3'd0; #1; check16("runtime Open Ice DSW", rt_dsw, 16'hEBBE);
    game_profile = 3'd1; #1; check16("runtime WWF DSW", rt_dsw, 16'h7FFD);
    game_profile = 3'd2; #1; check16("runtime MK3 DSW", rt_dsw, 16'hFD7D);
    game_profile = 3'd3; #1; check16("runtime UMK3 DSW", rt_dsw, 16'hFD7D);
    game_profile = 3'd4; #1; check16("runtime Hangtime DSW", rt_dsw, 16'h7F7D);
    game_profile = 3'd5; #1; check16("runtime Maximum DSW", rt_dsw, 16'h7F7D);
    game_profile = 3'd6; #1; check16("runtime Rampage DSW", rt_dsw, 16'hFBBE);

    clear_inputs(); game_profile = 3'd4; status[12] = 1'b1; #1;
    check16("runtime Hangtime 4P DSW", rt_dsw, 16'h7FFD);
    j3[8] = 1'b1; #1; check16("runtime Hangtime P4 Coin", rt_in2, 16'hFEFF);

    clear_inputs(); game_profile = 3'd6; j0[4] = 1'b1; #1;
    check16("runtime Rampage Jump", rt_in0, 16'hFFBF);
    clear_inputs(); game_profile = 3'd6; j0[5] = 1'b1; #1;
    check16("runtime Rampage Punch", rt_in0, 16'hFFEF);
    clear_inputs(); game_profile = 3'd6; j0[6] = 1'b1; #1;
    check16("runtime Rampage Kick", rt_in0, 16'hFFDF);
    clear_inputs(); game_profile = 3'd6; j2[4] = 1'b1; #1;
    check16("runtime Rampage P3 Jump", rt_in1, 16'hFFBF);

    if (errors == 0) $display("PASS: tb_wolf_game_inputs");
    else             $fatal(1, "tb_wolf_game_inputs: %0d error(s)", errors);
    $finish;
  end
endmodule

`default_nettype wire
