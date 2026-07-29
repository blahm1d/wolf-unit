`timescale 1ns/1ps
`default_nettype none

module tb_wolf_audio_guard;
  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic hold_zero = 1'b1;
  logic signed [15:0] audio_l_in = 16'sd0;
  logic signed [15:0] audio_r_in = 16'sd0;
  logic signed [15:0] audio_l_out;
  logic signed [15:0] audio_r_out;

  wolf_audio_guard #(
    .CLK_HZ(8), .SAMPLE_HZ(2), .RAMP_BITS(2)
  ) dut (
    .clk, .hold_zero, .audio_l_in, .audio_r_in,
    .audio_l_out, .audio_r_out
  );

  task automatic tick(input integer count);
    repeat (count) @(posedge clk);
    #1;
  endtask

  initial begin
    // Configuration/reset boundary: outputs must already be signed zero.
    #1;
    if (audio_l_out !== 16'sd0 || audio_r_out !== 16'sd0)
      $fatal(1, "audio pins did not initialize at signed zero");

    audio_l_in = 16'sd4000;
    audio_r_in = -16'sd4000;
    tick(3);
    if (audio_l_out !== 16'sd0 || audio_r_out !== 16'sd0)
      $fatal(1, "hold_zero leaked source audio");

    // A long silent boot must not consume the onset ramp.
    hold_zero = 1'b0;
    audio_l_in = 16'sd0;
    audio_r_in = 16'sd0;
    tick(24);
    if (dut.gain !== 0 || audio_l_out !== 0 || audio_r_out !== 0)
      $fatal(1, "silent boot expired final-boundary ramp");

    audio_l_in = 16'sd4000;
    audio_r_in = -16'sd4000;
    tick(4);
    if (audio_l_out !== 16'sd0 || audio_r_out !== 16'sd0 || dut.gain !== 1)
      $fatal(1, "first audible slot was not held at zero");
    tick(4);
    if (audio_l_out !== 16'sd1000 || audio_r_out !== -16'sd1000)
      $fatal(1, "second ramp slot mismatch: %0d/%0d",
             audio_l_out, audio_r_out);
    tick(12);
    if (audio_l_out !== 16'sd4000 || audio_r_out !== -16'sd4000)
      $fatal(1, "guard did not reach exact full-gain bypass");

    // Any later core/download hold must synchronously return the real pins to
    // zero and re-arm the first-audible-sample ramp.
    hold_zero = 1'b1;
    tick(1);
    if (audio_l_out !== 16'sd0 || audio_r_out !== 16'sd0 || dut.gain !== 0)
      $fatal(1, "later hold did not mute/re-arm output");

    $display("PASS tb_wolf_audio_guard");
    $finish;
  end
endmodule

`default_nettype wire
