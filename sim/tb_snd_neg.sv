// tb_snd_neg.sv — the board hangs in $9F52 (DAC startup ramp): loop 9F6C..9F9E
// `INC $DD; ...; NEG $DD x4; BVC $9F6C`. It should exit when $DD reaches 0x80
// (NEG of 0x80 sets V -> BVC falls through). Ours never exits. Probe: does $DD
// reach 0x80 (counter ok?) and is V ever set at the BVC (NEG V-flag ok?).
`timescale 1ns/1ps
module tb_snd_neg;
  int MAX_CYCLES = 9000000;
  logic clk=0, rst=1; always #41.666 clk=~clk;
  logic [7:0] snd_select=8'h00; logic snd_trig=1'b1;
  logic [7:0] pia_audio; logic [15:0] speech_out; logic signed [15:0] ym_l,ym_r; logic [31:0] dbg;
  williams_cvsd_board u_board (.clock_12(clk), .reset(rst), .reset_pon(rst),
    .sound_select(snd_select), .sound_trig(snd_trig), .pia_audio(pia_audio),
    .speech_out(speech_out), .ym2151_left(ym_l), .ym2151_right(ym_r), .dbg_out(dbg));
  wire [15:0] pc = u_board.main_cpu.pc;
  wire [7:0]  a  = u_board.main_cpu.a;
  wire [7:0]  cc = u_board.main_cpu.cc;
  wire [15:0] wr_addr = dbg[15:0];

  int cyc=0; always @(posedge clk) if(!rst) cyc<=cyc+1;
  logic [15:0] pcp=16'hFFFF;
  int n_bvc=0, n_v1=0; logic [7:0] max_dd=8'h00; logic seen_9f52=0, exited=0;
  // track $DD writes: DP=2 so $DD = 0x02DD. Watch the addr bus hit 0x02DD.
  always @(posedge clk) if(!rst) begin
    if (pc==16'h9F52) seen_9f52<=1;
    if (pc!==pcp) begin
      // at the BVC (9F9E): sample V (cc bit1)
      if (pc==16'h9F9E) begin
        n_bvc<=n_bvc+1;
        if (cc[1]) n_v1<=n_v1+1;
        if (n_bvc<24) $display("[BVC #%0d cyc=%0d] cc=%02x V=%0b A=%02x", n_bvc, cyc, cc, cc[1], a);
      end
      pcp<=pc;
    end
    // track the peak $DD: at 0x9F79 (LSRA) A just loaded from $DD; sample A there
    if (pc==16'h9F79 && a>max_dd) max_dd<=a;
    // exit detector: pc past the loop (>=0x9FA0) after entering $9F52 = loop exited
    if (seen_9f52 && !exited && pc>=16'h9FA0 && pc<16'hA000) begin
      exited<=1;
      $display("[EXIT $9F52 cyc=%0d] pc=%04x after %0d BVC iters, max_dd=%02x", cyc, pc, n_bvc, max_dd);
    end
    if (cyc%1000000==999999)
      $display("[HB cyc=%0d] pc=%04x seen9F52=%0b n_bvc=%0d n_v1=%0d max_dd=%02x", cyc, pc, seen_9f52, n_bvc, n_v1, max_dd);
  end
  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    repeat (120) @(posedge clk); rst<=1'b0;
    $display("[reset released]");
    while (cyc<MAX_CYCLES) @(posedge clk);
    $display("== SUMMARY: seen_9F52=%0b BVC_hits=%0d V_set_count=%0d MAX_$DD_seen=%02x",
             seen_9f52, n_bvc, n_v1, max_dd);
    if (max_dd < 8'h80) $display("   => $DD NEVER reaches 0x80 (counter/INC issue)");
    else if (n_v1==0)   $display("   => $DD reaches 0x80 but V NEVER set at BVC (NEG-RMW V-flag bug)");
    $finish;
  end
  initial begin #(64'd12000000000); $display("HARD TIMEOUT"); $finish; end
endmodule
