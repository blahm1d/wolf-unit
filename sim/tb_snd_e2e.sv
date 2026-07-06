// tb_snd_e2e.sv — END-TO-END sound-ROM ioctl load test. Runs the CVSD board under
// SYNTHESIS (the sound ROMs are the dual-clock BRAMs, initially ZERO — no hex init),
// LOADS all three 64KB ROMs through the snd_dl ioctl download bus (exactly as the emu
// does from the MRA), THEN boots the 6809 and sends the measured coin command. Gate:
// the 6809 must produce non-silent audio — which it can only do if it fetched real
// opcodes from the ioctl-loaded BRAMs. Proves the whole MRA->emu->board->6809->audio
// chain, not just the isolated BRAM write (tb_snd_rom_load).
`timescale 1ns/1ps
`default_nettype none
module tb_snd_e2e;
  logic clk=0, rst=1;
  always #41.666 clk=~clk;    // 12 MHz board clock

  logic [7:0]  snd_select = 8'h00;
  logic        snd_trig   = 1'b1;
  logic [7:0]  pia_audio;  logic [15:0] speech_out;
  logic signed [15:0] ym_l, ym_r;  logic [31:0] dbg;

  // ioctl download bus (driven by this tb; snd_dl_clk = board clock here)
  logic [17:0] snd_dl_addr = 18'd0;
  logic [7:0]  snd_dl_data = 8'd0;
  logic        snd_dl_we   = 1'b0;

  williams_cvsd_board u_board (
    .clock_12(clk), .reset(rst), .reset_pon(rst),
    .sound_select(snd_select), .sound_trig(snd_trig),
    .pia_audio(pia_audio), .speech_out(speech_out),
    .ym2151_left(ym_l), .ym2151_right(ym_r), .dbg_out(dbg),
    .snd_dl_clk(clk), .snd_dl_addr(snd_dl_addr), .snd_dl_data(snd_dl_data), .snd_dl_we(snd_dl_we));

  // load the three sound ROMs from hex byte files (the bytes the MRA delivers)
  logic [7:0] r0 [0:65535];
  logic [7:0] r1 [0:65535];
  logic [7:0] r2 [0:65535];
  initial begin
    for (int i=0;i<65536;i++) begin r0[i]=8'h00; r1[i]=8'h00; r2[i]=8'h00; end
    $readmemh("build/snd_u4.hex",  r0);
    $readmemh("build/snd_u19.hex", r1);
    $readmemh("build/snd_u20.hex", r2);
  end

  task automatic dl_chip(input [1:0] chip, ref logic [7:0] rom [0:65535]);
    for (int a=0; a<65536; a++) begin
      @(negedge clk);
      snd_dl_addr <= {chip, a[15:0]}; snd_dl_data <= rom[a]; snd_dl_we <= 1'b1;
      @(posedge clk);
    end
    @(negedge clk); snd_dl_we <= 1'b0;
  endtask

  task automatic latch_cmd(input [7:0] cmd);
    snd_select = cmd; snd_trig = 1'b0;
    repeat (2400) @(posedge clk);
    snd_trig = 1'b1; repeat (2400) @(posedge clk);
    $display("[cmd 0x%02x sent @%0t]", cmd, $time);
  endtask

  // peak audio energy AFTER the command (the non-silence gate)
  int  peak_ym=0, peak_sp=0; logic armed=0;
  function automatic int iabs(input int v); iabs = v<0 ? -v : v; endfunction
  always @(posedge clk) if (!rst && armed) begin
    if (iabs(ym_l) > peak_ym) peak_ym <= iabs(ym_l);
    if (iabs(ym_r) > peak_ym) peak_ym <= iabs(ym_r);
    if (iabs($signed({1'b0,speech_out})-32768) > peak_sp) peak_sp <= iabs($signed({1'b0,speech_out})-32768);
  end

  initial begin
    // hold reset, load the ROMs via ioctl (board held in reset, as on HW)
    repeat (20) @(posedge clk);
    $display("[loading 3x64KB sound ROMs via snd_dl ioctl ...]");
    dl_chip(2'd0, r0); dl_chip(2'd1, r1); dl_chip(2'd2, r2);
    $display("[ioctl load done @%0t; releasing reset]", $time);
    repeat (40) @(posedge clk); rst = 1'b0;
    repeat (60*12000) @(posedge clk);          // 60 ms boot idle
    armed = 1'b1;
    latch_cmd(8'h50);                          // coin command
    repeat (700*12000) @(posedge clk);         // 700 ms of playback
    $display("== tb_snd_e2e: peak_ym=%0d peak_speech=%0d", peak_ym, peak_sp);
    if (peak_ym > 200 || peak_sp > 200)
      $display("== SND E2E PASS (ioctl-loaded ROMs -> 6809 -> non-silent audio)");
    else
      $display("== SND E2E FAIL (silent -> 6809 didn't run the loaded ROMs)");
    $finish;
  end
  initial begin #(64'd40000000000); $display("HARD TIMEOUT"); $finish; end
endmodule
`default_nettype wire
