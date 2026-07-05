// tb_snd_wedge.sv — with the boot-delay fast-forward (snd_u4.hex 0x8112 LDX #$0010),
// boot reaches the RAM test (0x8131) + post-init in ~1M cyc. The heartbeat (FIRQs)
// runs during the boot delay loop; the question is whether it RESUMES after the
// RAM test / post-init (boot completes) or STALLS (wedge). Detector: FIRQ stall
// after boot -> dump ring buffer + post-flow = the wedge loop.
`timescale 1ns/1ps
module tb_snd_wedge;
  int MAX_CYCLES = 4000000;
  logic clk=0, rst=1;
  always #41.666 clk=~clk;   // 12 MHz

  logic [7:0]  snd_select = 8'h00;
  logic        snd_trig   = 1'b1;
  logic [7:0]  pia_audio;
  logic [15:0] speech_out;
  logic signed [15:0] ym_l, ym_r;
  logic [31:0] dbg;

  williams_cvsd_board u_board (
    .clock_12(clk), .reset(rst), .reset_pon(rst),
    .sound_select(snd_select), .sound_trig(snd_trig),
    .pia_audio(pia_audio), .speech_out(speech_out),
    .ym2151_left(ym_l), .ym2151_right(ym_r), .dbg_out(dbg));

  wire [15:0] cpu_pc = u_board.main_cpu.pc;
  wire [15:0] cpu_s  = u_board.main_cpu.s;
  wire [7:0]  cpu_cc = u_board.main_cpu.cc;
  wire [15:0] cpu_x  = u_board.main_cpu.x;
  wire firq_n = dbg[25];

  int cyc=0;  always @(posedge clk) if(!rst) cyc<=cyc+1;

  localparam RN=200;
  int   r_cyc [0:RN-1];
  logic [15:0] r_pc [0:RN-1];
  logic [15:0] r_s  [0:RN-1];
  logic [7:0]  r_cc [0:RN-1];
  logic [15:0] r_x  [0:RN-1];
  int rp=0;
  logic [15:0] pcp=16'hFFFF;
  int n_firq=0; logic firqp=1'b1; int last_firq_cyc=0;
  logic dumped=0; int post=0;
  logic seen_ramtest=0;

  always @(posedge clk) if(!rst) begin
    if (firq_n==1'b0 && firqp==1'b1) begin n_firq<=n_firq+1; last_firq_cyc<=cyc; end
    firqp<=firq_n;
    if (cpu_pc==16'h8135) seen_ramtest<=1;   // RAM-test reached
    if (cpu_pc!==pcp) begin
      r_cyc[rp]<=cyc; r_pc[rp]<=cpu_pc; r_s[rp]<=cpu_s; r_cc[rp]<=cpu_cc; r_x[rp]<=cpu_x; rp<=(rp+1)%RN;
      pcp<=cpu_pc;
      if (dumped && post<300) begin
        post<=post+1;
        $display("   +cyc=%0d pc=%04x s=%04x cc=%02x X=%04x firq=%0b", cyc, cpu_pc, cpu_s, cpu_cc, cpu_x, firq_n);
      end
    end
    // WEDGE ENTRY = first fetch below ROM (PC<0x8000) after the RAM test = jump into RAM
    if (!dumped && seen_ramtest && cpu_pc<16'h8000 && cyc>300000) begin
      dumped<=1;
      $display("== DERAIL-TO-RAM: PC=%04x (<0x8000) cyc=%0d s=%04x cc=%02x X=%04x firqs=%0d  (prev pc in ring)",
               cpu_pc, cyc, cpu_s, cpu_cc, cpu_x, n_firq);
      $display("   ring (oldest->newest): newest entries = the post-init code that jumped to RAM:");
      $display("   ring (oldest->newest) — the wedge loop / stuck code:");
      for (int i=0;i<RN;i++) begin
        automatic int k=(rp+1+i)%RN;
        if (r_cyc[k]!=0) $display("     cyc=%0d pc=%04x s=%04x cc=%02x X=%04x", r_cyc[k], r_pc[k], r_s[k], r_cc[k], r_x[k]);
      end
      $display("   --- continued flow ---");
    end
    if (cyc%250000==249999)
      $display("[HB cyc=%0d] pc=%04x s=%04x X=%04x firqs=%0d firq=%0b ram=%0b", cyc, cpu_pc, cpu_s, cpu_x, n_firq, firq_n, seen_ramtest);
  end

  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    repeat (120) @(posedge clk); rst<=1'b0;
    $display("[reset released]");
    while (cyc<MAX_CYCLES && post<300) @(posedge clk);
    $display("== END cyc=%0d pc=%04x s=%04x X=%04x firqs=%0d firq=%0b seen_ramtest=%0b dumped=%0b",
             cyc, cpu_pc, cpu_s, cpu_x, n_firq, firq_n, seen_ramtest, dumped);
    $finish;
  end
  initial begin #(64'd12000000000); $display("HARD TIMEOUT"); $finish; end
endmodule
