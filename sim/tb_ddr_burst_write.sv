// tb_ddr_burst_write.sv — keystone gate for the DDR3 burst-WRITE path.
//
// Exercises stv_vram_ddr_agent's new burst-write (lfbuf-proven Avalon protocol:
// burstcnt=N + addr presented once, WE held, one beat/!busy cycle, slave auto-incs)
// against ddr3_avalon_model's new write-burst path (with cfg_maxburst under-delivery).
//
//   T1 single-beat (burstcnt=1): unchanged path — write, read back, verify (regression).
//   T2 burst write N=20 @ cap 32: all 20 beats land — write, burst-read back, verify.
//   T3 OVER-CAP burst N=20 @ cfg_maxburst=8: beats 0..7 commit, 8..19 DROPPED
//      (the gate signal — a forgotten 32-cap would corrupt exactly like this).
//
// Beat source is FWFT: tst_wdata = beats[wptr] combinationally; each tst_wnext pops.
`default_nettype none
`timescale 1ns/1ps

module tb_ddr_burst_write;
  localparam [28:0] BASE = 29'h6400000;

  reg clk = 0; always #5 clk = ~clk;
  reg por = 1;

  // agent request interface
  reg         tst_wr_req = 0, tst_rd_req = 0;
  reg  [25:0] tst_addr = 0;
  reg  [7:0]  tst_burstcnt = 1;
  reg  [7:0]  tst_be = 8'hFF;
  wire [63:0] tst_rdata;
  wire        tst_rd_valid, tst_busy, tst_wnext;

  // FWFT write-beat source
  reg  [63:0] beats [0:255];
  reg  [7:0]  wptr = 0;
  wire [63:0] tst_wdata = beats[wptr];
  always @(posedge clk) if (!por && tst_wnext) wptr <= wptr + 8'd1;

  // agent <-> model DDR wires
  wire [28:0] dd_addr; wire [7:0] dd_bc; wire dd_rd, dd_we;
  wire [63:0] dd_din;  wire [7:0] dd_be;
  wire        dd_busy; wire [63:0] dd_dout; wire dd_drdy;

  stv_vram_ddr_agent #(.VRAM_DDR_BASE(BASE)) u_agent (
    .clk(clk), .sdram_por(por),
    .tst_wr_req(tst_wr_req), .tst_rd_req(tst_rd_req), .tst_addr(tst_addr),
    .tst_wdata(tst_wdata), .tst_be(tst_be), .tst_burstcnt(tst_burstcnt),
    .tst_rdata(tst_rdata), .tst_rd_valid(tst_rd_valid), .tst_busy(tst_busy), .tst_wnext(tst_wnext),
    .ddram_addr(dd_addr), .ddram_burstcnt(dd_bc), .ddram_rd(dd_rd), .ddram_we(dd_we),
    .ddram_din(dd_din), .ddram_be(dd_be),
    .ddram_busy(dd_busy), .ddram_dout(dd_dout), .ddram_dout_ready(dd_drdy));

  reg [7:0] cfg_maxburst = 8'd32;
  wire [31:0] derr;
  ddr3_avalon_model #(.BASE(BASE), .SW(20)) u_mdl (
    .clk(clk), .rst(por), .addr(dd_addr), .burstcnt(dd_bc), .rd(dd_rd), .we(dd_we),
    .din(dd_din), .be(dd_be), .busy(dd_busy), .dout(dd_dout), .dout_ready(dd_drdy),
    .cfg_busy(8'd2), .cfg_rlat(8'd3), .cfg_maxburst(cfg_maxburst), .cfg_gapevery(8'd0),
    .cfg_ignore_be(1'b1), .cfg_write_lat(8'd0), .err_count(derr));   // lat=0: immediate commit for clean readback

  // ---- tasks ----
  task automatic do_burst_write(input [25:0] base, input [7:0] n);
    integer g;
    begin
      for (g = 0; g < n; g = g + 1) beats[g] = {base[15:0], 16'hBE00 + g[15:0], 24'd0, g[7:0]} ^ 64'hA5A5_5A5A_1234_0000;
      wptr = 0;
      @(posedge clk); tst_addr <= base; tst_burstcnt <= n; tst_be <= 8'hFF; tst_wr_req <= 1'b1;
      @(posedge clk); tst_wr_req <= 1'b0;
      @(posedge clk); while (tst_busy) @(posedge clk);
      repeat (4) @(posedge clk);
    end
  endtask

  reg [63:0] rd [0:255];
  integer nrd;
  task automatic do_burst_read(input [25:0] base, input [7:0] n);
    begin
      nrd = 0;
      @(posedge clk); tst_addr <= base; tst_burstcnt <= n; tst_rd_req <= 1'b1;
      @(posedge clk); tst_rd_req <= 1'b0;
      while (nrd < n) begin
        @(posedge clk);
        if (tst_rd_valid) begin rd[nrd] = tst_rdata; nrd = nrd + 1; end
      end
      repeat (4) @(posedge clk);
    end
  endtask

  function automatic [63:0] expect_beat(input [25:0] base, input [7:0] g);
    expect_beat = {base[15:0], 16'hBE00 + {8'd0,g}, 24'd0, g} ^ 64'hA5A5_5A5A_1234_0000;
  endfunction

  integer errors = 0, t;
  initial begin
    repeat (6) @(posedge clk); por <= 0; repeat (4) @(posedge clk);

    // ---- T1: single beat (burstcnt=1) regression -------------------------------------
    do_burst_write(26'h00100, 8'd1);
    do_burst_read (26'h00100, 8'd1);
    if (rd[0] !== expect_beat(26'h00100, 0)) begin
      $display("FAIL T1 single-beat: got %h exp %h", rd[0], expect_beat(26'h00100,0)); errors++;
    end else $display("ok  T1 single-beat write/read");

    // ---- T2: 20-beat burst under the 32 cap: ALL land --------------------------------
    do_burst_write(26'h00200, 8'd20);
    do_burst_read (26'h00200, 8'd20);
    for (t = 0; t < 20; t = t + 1)
      if (rd[t] !== expect_beat(26'h00200, t[7:0])) begin
        if (errors < 12) $display("FAIL T2 beat %0d: got %h exp %h", t, rd[t], expect_beat(26'h00200,t[7:0]));
        errors++;
      end
    if (errors == 0) $display("ok  T2 20-beat burst write/read (all beats land)");

    // ---- T3: OVER-CAP — cap=8, burst=20 -> beats 8..19 must be DROPPED ----------------
    // pre-seed the target region with a marker so a DROP is visible (stays marker, != written)
    for (t = 0; t < 20; t = t + 1) u_mdl.mem[26'h00300 + t[25:0]] = 64'hDEAD_DEAD_DEAD_0000 | t[63:0];
    cfg_maxburst = 8'd8;                       // cap the WRITE at 8
    do_burst_write(26'h00300, 8'd20);
    cfg_maxburst = 8'd32;                      // restore for an un-capped read-back of all 20
    do_burst_read (26'h00300, 8'd20);
    begin : t3
      integer committed, dropped;
      committed = 0; dropped = 0;
      for (t = 0; t < 20; t = t + 1) begin
        if (rd[t] === expect_beat(26'h00300, t[7:0])) committed = committed + 1;
        else if (rd[t] === (64'hDEAD_DEAD_DEAD_0000 | t[63:0])) dropped = dropped + 1;
      end
      if (committed != 8 || dropped != 12) begin
        $display("FAIL T3 over-cap: committed=%0d (exp 8) dropped=%0d (exp 12) — maxburst NOT enforced on writes", committed, dropped);
        errors++;
      end else $display("ok  T3 over-cap: 8 committed + 12 dropped (cfg_maxburst enforced on the WRITE path)");
    end

    if (derr != 0) begin $display("FAIL: ddr-protocol errs=%0d", derr); errors++; end
    if (errors == 0) $display("PASS: tb_ddr_burst_write (single + burst + over-cap gate)");
    else             $display("RESULT: %0d error(s)", errors);
    $finish;
  end

  initial begin repeat (200000) @(posedge clk); $display("RESULT: FAIL timeout (hung — burst never completed?)"); $finish; end
endmodule
`default_nettype wire
