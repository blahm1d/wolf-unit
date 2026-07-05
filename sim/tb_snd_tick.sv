// tb_snd_tick.sv — catch the moment the sound engine's heartbeat dies.
// The YM2151 timer FIRQ chain is CPU-re-armed each tick; measured: it runs at
// boot then stops somewhere before ~1.86 s of idle, leaving the engine deaf.
// This TB logs EVERY ym2151_irq_n transition (tick# + time), the FIRQ line, and
// the YM register accesses around the FINAL tick — naming the exact link that
// broke (YM stopped firing? FIRQ not delivered? service never re-armed?).
`timescale 1ns/1ps
module tb_snd_tick;
  int RUN_MS = 2200;
  logic clk=0, rst=1;
  always #41.666 clk=~clk;    // 12 MHz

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
    .ym2151_left(ym_l), .ym2151_right(ym_r),
    .dbg_out(dbg)
  );

  wire ym_irq_n = dbg[24];
  wire firq_n   = dbg[25];
  int cyc=0; always @(posedge clk) if(!rst) cyc<=cyc+1;

  // tick logging: every ym_irq_n fall = a timer fire; every rise = serviced/cleared
  logic ymp=1'b1, firqp=1'b1;
  int n_tick=0; int last_tick_cyc=0;
  // ring of recent YM register accesses (addr 2000-3FFF) around the death
  logic [15:0] ap=16'h0;
  int  ym_ring_cyc [0:15]; logic [15:0] ym_ring_a [0:15]; int yrp=0;
  always @(posedge clk) if(!rst) begin
    if (ym_irq_n !== ymp) begin
      if (ym_irq_n===1'b0) begin
        n_tick<=n_tick+1; last_tick_cyc<=cyc;
        if (n_tick<8 || n_tick%512==0) $display("[TICK %0d fall cyc=%0d]", n_tick, cyc);
      end else begin
        if (n_tick<8) $display("[TICK %0d cleared cyc=%0d]", n_tick, cyc);
      end
    end
    ymp<=ym_irq_n;
    if (firq_n!==firqp && cyc<200000) $display("[FIRQ_n=%0b cyc=%0d]", firq_n, cyc);
    firqp<=firq_n;
    // ym register access ring
    if (dbg[15:0]!==ap && dbg[15:13]==3'b001) begin
      ym_ring_cyc[yrp]<=cyc; ym_ring_a[yrp]<=dbg[15:0]; yrp<=(yrp+1)%16;
    end
    ap<=dbg[15:0];
  end

  initial begin
    if ($value$plusargs("RUN_MS=%d", RUN_MS)) ;
    repeat (120) @(posedge clk);
    rst = 1'b0;
    $display("[reset released]");
    repeat (RUN_MS*12000) @(posedge clk);
    $display("== TICK SUMMARY: total=%0d  LAST tick at cyc=%0d (= %0.1f ms)  ym_irq_n now=%0b firq_n now=%0b",
             n_tick, last_tick_cyc, last_tick_cyc/12000.0, ym_irq_n, firq_n);
    $display("   last 16 YM register accesses (cyc:addr):");
    for (int i=0;i<16;i++) begin
      automatic int k=(yrp+i)%16;
      if (ym_ring_cyc[k]!=0) $display("     %0d : %04x", ym_ring_cyc[k], ym_ring_a[k]);
    end
    $finish;
  end
  initial begin #(64'd60000000000); $display("HARD TIMEOUT"); $finish; end
endmodule
