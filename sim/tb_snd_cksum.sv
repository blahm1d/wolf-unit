// tb_snd_cksum.sv — ROM data is provably correct (offline checksums pass) but the
// SIM's ROM-checksum self-test FAILS (takes the $9F52 error path, A=5). So the sim
// mis-reads ROM during the rapid `SUBA ,X+` sweep ($8000..$FFFF) OR mis-sums it.
// First checked bank = 2 (page=2 -> u20-lo). Log the first bytes the CPU actually
// reads at $8000.. vs the expected u20[0..], and the computed checksum A at CMPA.
`timescale 1ns/1ps
module tb_snd_cksum;
  int MAX_CYCLES = 4000000;
  logic clk=0, rst=1; always #41.666 clk=~clk;
  logic [7:0] snd_select=8'h00; logic snd_trig=1'b1;
  logic [7:0] pia_audio; logic [15:0] speech_out; logic signed [15:0] ym_l,ym_r; logic [31:0] dbg;
  williams_cvsd_board u_board (.clock_12(clk), .reset(rst), .reset_pon(rst),
    .sound_select(snd_select), .sound_trig(snd_trig), .pia_audio(pia_audio),
    .speech_out(speech_out), .ym2151_left(ym_l), .ym2151_right(ym_r), .dbg_out(dbg));
  wire [15:0] pc   = u_board.main_cpu.pc;
  wire [7:0]  a    = u_board.main_cpu.a;
  wire [15:0] addr = dbg[15:0];
  wire [7:0]  din  = dbg[23:16];       // data bus INTO cpu

  // expected u20 lower-32KB bytes (bank 2 = first checksum), loaded from the same hex
  logic [7:0] u20 [0:65535];
  initial $readmemh("build/snd_u20.hex", u20);

  int cyc=0; always @(posedge clk) if(!rst) cyc<=cyc+1;
  logic seen_ck=0; int nlog=0, n_cmpa=0; logic [15:0] a_p=16'hFFFF, p2=16'hFFFF;
  int mismatches=0, n_pass=0, n_fail=0;
  always @(posedge clk) if(!rst) begin
    // detect the copied checksum sum loop (runs in RAM ~0x0063); the ROM reads it
    // issues are the addr-bus visits to 0x8000.. . Log first 24 + count mismatches.
    if (pc==16'h0063 || pc==16'h0064 || pc==16'h0065) seen_ck<=1;
    if (seen_ck && addr>=16'h8000 && addr!==a_p) begin
      // compare the byte the CPU sees vs the real ROM byte (u20 lo: rom_off = addr-0x8000)
      automatic logic [7:0] exp = u20[addr-16'h8000];
      if (din!==exp) begin
        mismatches<=mismatches+1;
        if (mismatches<20) $display("[MISMATCH cyc=%0d addr=%04x] cpu_saw=%02x rom_expect=%02x", cyc, addr, din, exp);
      end
      if (nlog<24) begin
        $display("[RD cyc=%0d addr=%04x din=%02x exp=%02x %s]", cyc, addr, din, exp, (din===exp)?"ok":"<<MISMATCH");
        nlog<=nlog+1;
      end
    end
    if (addr>=16'h8000) a_p<=addr;
    // checksum RESULT paths (copied routine in RAM): 0x006F=PASS (LDA #$00), 0x0072=FAIL (LDA #$80)
    if (pc==16'h006F && p2!=16'h006F) begin n_pass<=n_pass+1; $display("[CKSUM PASS #%0d cyc=%0d A=%02x]", n_pass, cyc, a); end
    if (pc==16'h0072 && p2!=16'h0072) begin n_fail<=n_fail+1; $display("[CKSUM FAIL #%0d cyc=%0d A=%02x]", n_fail, cyc, a); end
    p2<=pc;
  end
  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    repeat (120) @(posedge clk); rst<=1'b0; $display("[reset released]");
    while (cyc<MAX_CYCLES) @(posedge clk);
    $display("== SUMMARY: CKSUM passes=%0d fails=%0d (want 6 pass 0 fail)  read-window-mismatches=%0d", n_pass, n_fail, mismatches);
    $finish;
  end
  initial begin #(64'd12000000000); $display("HARD TIMEOUT"); $finish; end
endmodule
