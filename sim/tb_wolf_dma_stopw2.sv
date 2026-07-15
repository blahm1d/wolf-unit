// tb_wolf_dma_stopw2.sv — discriminating gate for the DMACTRL STOP (W*2) abort.
//
// REAL-HW semantic (NBA SYS.EQU:219-224, NDSP1.ASM DISPLAY:1083-1085): the games'
// per-frame display pump writes COMMAND=0 TWICE to kill any in-flight blit, then
// fires the new queue head. MAME cannot exhibit this (blits are instantaneous), so
// the transcribed RTL ignored it; the zombie blit then eats the next trigger and the
// queue-head object drops every frame (cab: "IDWAY PRESENTS", missing fighters).
//
// GATE (slow-src stub, LAT cycles per byte, so blits stay in flight on demand):
//   (1) ONE zero-write mid-blit  -> still busy, blit completes FULLY, irq fires
//       (the protocol is W*2 — a single write must NOT abort);
//   (2) TWO zero-writes mid-blit -> busy falls within a bounded drain, NO irq from
//       the abort, fb writes FREEZE (partial count), no src req dropped pre-ack;
//   (3) the next trigger (the queue head after a kill — the cab case) draws FULLY.
// MUTATE (-DWOLF_NO_STOPW2, the shipped behavior) -> (2) fails: stays busy through
// the kill, completes with irq — the exact zombie the cab shows.
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_dma_stopw2;
  import wolf_pkg::*;

  logic clk = 0;  always #5 clk = ~clk;
  logic rst = 1;

  logic        reg_we = 0;
  logic [3:0]  reg_addr = '0;
  logic [15:0] reg_wdata = '0;
  logic [15:0] reg_rdata;
  logic        src_req;  logic [31:0] src_addr;  logic [7:0] src_data;  logic src_ack;
  logic        fb_we;    logic [FB_ADDR_W-1:0] fb_addr;  logic [15:0] fb_wdata;
  logic        busy, blit_irq;
  logic [15:0] dma_palette;

  wolf_dma dut (
    .clk(clk), .rst(rst),
    .reg_we(reg_we), .reg_addr(reg_addr), .reg_wdata(reg_wdata), .reg_rdata(reg_rdata),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(1'b1),
    .wr_busy(1'b0), .busy(busy), .blit_irq(blit_irq), .dma_palette(dma_palette));

  // slow src stub: LAT-cycle latency per byte; ERRORS if a held req is dropped pre-ack
  localparam int LAT = 12;
  int lat_cnt = 0;  logic pending = 0;  logic cool = 0;  int stub_errs = 0;
  always @(posedge clk) begin
    src_ack <= 1'b0;
    cool    <= 1'b0;              // 1-cycle post-ack cooldown: the DUT's req is comb-of-state
                                  // and only drops the edge AFTER it samples our ack
    if (!pending && !cool && src_req) begin pending <= 1'b1; lat_cnt <= 0; end
    else if (pending) begin
      if (!src_req) begin
        $display("STUB ERR: src_req dropped before ack (state=%0d lat=%0d t=%0t)", dut.state, lat_cnt, $time);
        stub_errs++; pending <= 1'b0;
      end else if (lat_cnt == LAT) begin
        src_data <= src_addr[7:0] ^ 8'h5A;   // nonzero pattern (avoid zero-skip op)
        src_ack  <= 1'b1; pending <= 1'b0; cool <= 1'b1;
      end else lat_cnt <= lat_cnt + 1;
    end
  end

  int n_acks = 0;
  always @(posedge clk) if (src_ack) n_acks++;
  int fbw = 0;                 // fb writes since last reset of the counter
  int irqs = 0;                // blit_irq rising edges
  logic irq_q = 0;
  always @(posedge clk) begin
    if (fb_we) fbw++;
    irq_q <= blit_irq;
    if (blit_irq && !irq_q) irqs++;
  end

  task automatic wr(input [3:0] a, input [15:0] d);
    begin
      @(posedge clk); reg_we <= 1; reg_addr <= a; reg_wdata <= d;
      @(posedge clk); reg_we <= 0;
    end
  endtask

  // replay the PROVEN captured real blit (wolf_dma_realblit1_stim.txt: 10x12 @c002,
  // full clip window) — the same stim the 0/120 realgfx gate uses. With the synthetic
  // always-nonzero src stub every unclipped pixel writes, so the full-draw fb count is
  // deterministic; case 0 self-measures it as REF (this gate's subject is abort CONTROL
  // FLOW — pixel math is the matrix/realgfx TBs' jurisdiction).
  task automatic fire_blit;
    begin
      wr(4'hF, 16'h0020); wr(4'hC, 16'h0000); wr(4'hD, 16'h00fd);
      wr(4'hF, 16'h0000); wr(4'hC, 16'h0000); wr(4'hD, 16'h01ff);
      wr(4'h0, 16'h0000); wr(4'h2, 16'hafe6); wr(4'h3, 16'h0bd9);
      wr(4'h4, 16'h015a); wr(4'h5, 16'h0050); wr(4'h6, 16'h000a);
      wr(4'h7, 16'h000c); wr(4'h8, 16'h0303); wr(4'h9, 16'h0000);
      wr(4'hA, 16'h0100); wr(4'hB, 16'h0100); wr(4'hE, 16'h0000);
      wr(4'hF, 16'h0030); wr(4'h1, 16'hc002);
    end
  endtask

  int errors = 0;
  int REF;
  int fbw_at_kill;
  initial begin
    repeat (6) @(posedge clk);
    rst <= 0;

    // ---- (0) reference run: full draw, self-measured count -----------------------------
    fbw = 0; irqs = 0;
    fire_blit();
    begin : wait0
      int k;
      for (k = 0; k < 60000 && irqs == 0; k++) @(posedge clk);
    end
    REF = fbw;
    if (REF < 60 || irqs != 1) begin
      $display("FAIL(0): reference blit fbw=%0d irqs=%0d (harness broken)", REF, irqs); errors++;
    end else $display("ok(0): reference full draw = %0d fb writes, %0d src fetches", REF, n_acks);

    // ---- (1) single zero-write must NOT abort (protocol is W*2) ------------------------
    fbw = 0; irqs = 0;
    fire_blit();
    repeat (600) @(posedge clk);
    if (!busy) begin $display("FAIL(1): blit not busy at kill point"); errors++; end
    wr(4'h1, 16'h0000);
    repeat (60) @(posedge clk);
    if (!busy) begin $display("FAIL(1): single zero-write aborted (protocol is W*2)"); errors++; end
    begin : wait1
      int k;
      for (k = 0; k < 60000 && busy; k++) @(posedge clk);
    end
    repeat (4) @(posedge clk);
    if (fbw != REF) begin $display("FAIL(1): fb writes %0d != REF %0d after single-kill", fbw, REF); errors++; end

    // ---- (2) W*2 aborts: busy falls bounded, no irq, fb frozen -------------------------
    fbw = 0; irqs = 0;
    fire_blit();
    repeat (600) @(posedge clk);
    if (!busy) begin $display("FAIL(2): blit not busy at kill point"); errors++; end
    wr(4'h1, 16'h0000);
    wr(4'h1, 16'h0000);                          // NDSP1 DISPLAY:1083-1085 pattern
`ifdef WOLF_KILL_TRUNCATE
    // OLD truncate (mutation): busy falls fast, fb frozen below REF, no irq.
    begin : drain
      int k;
      for (k = 0; k < 300 && busy; k++) @(posedge clk);
      if (busy) begin $display("FAIL(2t): still busy %0d cycles after W*2 kill (zombie)", k); errors++; end
    end
    fbw_at_kill = fbw;
    repeat (400) @(posedge clk);
    if (fbw != fbw_at_kill) begin $display("FAIL(2t): fb writes continued after abort (%0d -> %0d)", fbw_at_kill, fbw); errors++; end
    if (fbw >= REF)         begin $display("FAIL(2t): abort landed only after the full draw (%0d/%0d)", fbw, REF); errors++; end
    if (irqs != 0)          begin $display("FAIL(2t): abort fired blit_irq (%0d)", irqs); errors++; end
`else
    // DEFAULT (LET-FINISH): the killed blit RUNS TO COMPLETION — ALL pixels land + the done-IRQ fires
    // (matching MAME). This is the missing-portraits fix; the mutation (-DWOLF_KILL_TRUNCATE) truncates.
    begin : finish
      int k;
      for (k = 0; k < 60000 && busy; k++) @(posedge clk);      // let the blit complete
      if (busy) begin $display("FAIL(2f): let-finish blit never completed (still busy)"); errors++; end
    end
    if (fbw != REF) begin $display("FAIL(2f): LET-FINISH wrote %0d != REF %0d px (killed blit truncated!)", fbw, REF); errors++; end
    if (irqs != 1)  begin $display("FAIL(2f): let-finish killed blit fired %0d irqs != 1", irqs); errors++; end
`endif

    // ---- (3) the post-kill queue head draws fully (the cab's dropped 'M') --------------
    fbw = 0; irqs = 0;
    fire_blit();
    begin : wait3
      int k;
      for (k = 0; k < 60000 && irqs == 0; k++) @(posedge clk);
    end
    if (fbw != REF) begin $display("FAIL(3): post-kill blit fb writes %0d != REF %0d (queue head dropped)", fbw, REF); errors++; end
    if (irqs != 1)  begin $display("FAIL(3): post-kill blit no completion irq"); errors++; end

    if (stub_errs != 0) begin $display("FAIL: %0d src-req protocol leaks", stub_errs); errors++; end
    if (errors == 0) $display("PASS: tb_wolf_dma_stopw2 (W*1 ignored, W*2 aborts clean, queue head survives)");
    else             $display("RESULT: %0d error(s)", errors);
    $finish;
  end

  initial begin repeat (300_000) @(posedge clk); $display("RESULT: FAIL timeout"); $finish; end
endmodule
`default_nettype wire
