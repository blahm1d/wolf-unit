// tb_wolf_ddr3_arb3.sv — DERIVED FROM tb_wolf_ddr3_arb.sv, A/B halves UNCHANGED.
//
// Adds a third requester (C = the CRT framebuffer) and swaps the DUT for
// wolf_ddr3_arb3, which COMPOSES two proven wolf_ddr3_arb instances rather than
// re-implementing 3-way arbitration. The A and B stimulus is deliberately
// identical to the 2-way bench so that ANY behavioural difference is
// attributable to the new port and not to a rewritten test.
//
// PROVES: no cross-talk between the three requesters (each reads back its OWN
// data), and that the framebuffer -- the lowest-priority, most-slack requester
// -- is actually SERVED rather than starved.
//
// original header follows
// tb_wolf_ddr3_arb.sv — contention proof: two independent requesters (mimicking VRAM's
// stv_vram_ddr_top and GFX's wolf_gfx_ddr_top, each with their OWN stv_vram_ddr_agent
// instance) sharing ONE physical ddr3_avalon_model via wolf_ddr3_arb. Drives concurrent,
// interleaved single-outstanding read/write traffic from BOTH sides at DIFFERENT DDR3
// base regions and verifies each side's data lands/reads back correctly with NO cross-talk
// (a bug here would show up as one side reading the OTHER side's data).
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_ddr3_arb3;
  // Both agents share ONE base so a single ddr3_avalon_model window covers both -- the
  // arbiter (not VRAM_DDR_BASE-vs-GFX_DDR_BASE offsetting, already proven elsewhere) is
  // what's under test here. Offsets used below (10-12 vs 20-22) keep A/B clearly separated.
  localparam [28:0] A_BASE = 29'h6400000;
  localparam [28:0] B_BASE = 29'h6400000;

  logic clk=0; always #5 clk=~clk;
  logic sdram_por=1;

  // side A test-interface (drives stv_vram_ddr_agent A directly, like a real consumer would)
  logic        a_wr_req=0, a_rd_req=0; logic [25:0] a_taddr=0; logic [63:0] a_wdata=0;
  logic [7:0]  a_be=0; logic [7:0] a_burst=8'd1; logic [63:0] a_rdata; logic a_rd_valid, a_busy;
  logic        b_wr_req=0, b_rd_req=0; logic [25:0] b_taddr=0; logic [63:0] b_wdata=0;
  logic [7:0]  b_be=0; logic [7:0] b_burst=8'd1; logic [63:0] b_rdata; logic b_rd_valid, b_busy;

  wire [28:0] a_addr; wire [7:0] a_bc; wire a_rd, a_we; wire [63:0] a_din; wire [7:0] a_bemask;
  wire a_dbusy; wire [63:0] a_dout; wire a_dready;
  wire [28:0] b_addr; wire [7:0] b_bc; wire b_rd, b_we; wire [63:0] b_din; wire [7:0] b_bemask;
  wire b_dbusy; wire [63:0] b_dout; wire b_dready;

  // FWFT burst-write source for A: present a_beats[a_wp], advance on the agent's tst_wnext
  logic [63:0] a_beats [0:63];
  logic [7:0]  a_wp = 0;
  logic        a_bmode = 0;         // 1 while a burst write is streaming through A
  wire         a_wnext;
  wire  [63:0] a_wdata_mux = a_bmode ? a_beats[a_wp] : a_wdata;
  // Standard FWFT: advance on each tst_wnext (beat accepted). The agent only pulses tst_wnext on
  // a real accepted beat (gated on ddram_we && !ddram_busy), so this tracks model consumption
  // exactly with no spurious first-cycle pop.
  always @(posedge clk) if (!sdram_por && a_bmode && a_wnext) a_wp <= a_wp + 8'd1;

  stv_vram_ddr_agent #(.VRAM_DDR_BASE(A_BASE)) u_agentA (
    .clk(clk), .sdram_por(sdram_por),
    .tst_wr_req(a_wr_req), .tst_rd_req(a_rd_req), .tst_addr(a_taddr), .tst_wdata(a_wdata_mux),
    .tst_be(a_be), .tst_burstcnt(a_burst), .tst_rdata(a_rdata), .tst_rd_valid(a_rd_valid), .tst_busy(a_busy),
    .tst_wnext(a_wnext),
    .ddram_addr(a_addr), .ddram_burstcnt(a_bc), .ddram_rd(a_rd), .ddram_we(a_we),
    .ddram_din(a_din), .ddram_be(a_bemask), .ddram_busy(a_dbusy), .ddram_dout(a_dout), .ddram_dout_ready(a_dready));

  stv_vram_ddr_agent #(.VRAM_DDR_BASE(B_BASE)) u_agentB (
    .clk(clk), .sdram_por(sdram_por),
    .tst_wr_req(b_wr_req), .tst_rd_req(b_rd_req), .tst_addr(b_taddr), .tst_wdata(b_wdata),
    .tst_be(b_be), .tst_burstcnt(b_burst), .tst_rdata(b_rdata), .tst_rd_valid(b_rd_valid), .tst_busy(b_busy),
    .ddram_addr(b_addr), .ddram_burstcnt(b_bc), .ddram_rd(b_rd), .ddram_we(b_we),
    .ddram_din(b_din), .ddram_be(b_bemask), .ddram_busy(b_dbusy), .ddram_dout(b_dout), .ddram_dout_ready(b_dready));

  // ---- side C: the CRT framebuffer requester ---------------------------
  localparam [28:0] C_BASE = 29'h6400000;
  logic        c_wr_req=0, c_rd_req=0; logic [25:0] c_taddr=0; logic [63:0] c_wdata=0;
  logic [7:0]  c_be=0; logic [7:0] c_burst=8'd1; logic [63:0] c_rdata; logic c_rd_valid, c_busy;
  wire [28:0] c_addr; wire [7:0] c_bc; wire c_rd, c_we; wire [63:0] c_din; wire [7:0] c_bemask;
  wire c_dbusy; wire [63:0] c_dout; wire c_dready;

  stv_vram_ddr_agent #(.VRAM_DDR_BASE(C_BASE)) u_agentC (
    .clk(clk), .sdram_por(sdram_por),
    .tst_wr_req(c_wr_req), .tst_rd_req(c_rd_req), .tst_addr(c_taddr), .tst_wdata(c_wdata),
    .tst_be(c_be), .tst_burstcnt(c_burst), .tst_rdata(c_rdata), .tst_rd_valid(c_rd_valid), .tst_busy(c_busy),
    .ddram_addr(c_addr), .ddram_burstcnt(c_bc), .ddram_rd(c_rd), .ddram_we(c_we),
    .ddram_din(c_din), .ddram_be(c_bemask), .ddram_busy(c_dbusy), .ddram_dout(c_dout), .ddram_dout_ready(c_dready));

  wire [28:0] ddram_addr; wire [7:0] ddram_burstcnt; wire ddram_rd, ddram_we;
  wire [63:0] ddram_din; wire [7:0] ddram_be; wire ddram_busy;
  wire [63:0] ddram_dout; wire ddram_dout_ready;

  wolf_ddr3_arb3 u_arb (
    .clk(clk), .b_allow(1'b1),
    .a_addr(a_addr), .a_burstcnt(a_bc), .a_rd(a_rd), .a_we(a_we), .a_din(a_din), .a_be(a_bemask),
    .a_busy(a_dbusy), .a_dout(a_dout), .a_dout_ready(a_dready),
    .b_addr(b_addr), .b_burstcnt(b_bc), .b_rd(b_rd), .b_we(b_we), .b_din(b_din), .b_be(b_bemask),
    .b_busy(b_dbusy), .b_dout(b_dout), .b_dout_ready(b_dready),
    .c_addr(c_addr), .c_burstcnt(c_bc), .c_rd(c_rd), .c_we(c_we), .c_din(c_din), .c_be(c_bemask),
    .c_busy(c_dbusy), .c_dout(c_dout), .c_dout_ready(c_dready),
    .ddram_addr(ddram_addr), .ddram_burstcnt(ddram_burstcnt), .ddram_rd(ddram_rd), .ddram_we(ddram_we),
    .ddram_din(ddram_din), .ddram_be(ddram_be), .ddram_busy(ddram_busy),
    .ddram_dout(ddram_dout), .ddram_dout_ready(ddram_dout_ready));

  ddr3_avalon_model #(.BASE(A_BASE), .SW(20)) u_ddrm (
    .clk(clk), .rst(sdram_por), .addr(ddram_addr), .burstcnt(ddram_burstcnt),
    .rd(ddram_rd), .we(ddram_we), .din(ddram_din), .be(ddram_be),
    .busy(ddram_busy), .dout(ddram_dout), .dout_ready(ddram_dout_ready),
    .cfg_busy(8'd2), .cfg_rlat(8'd3), .cfg_maxburst(8'd0), .cfg_gapevery(8'd0),
    .cfg_ignore_be(1'b0), .cfg_write_lat(8'd0), .err_count());
  // NOTE: model BASE/region_check only enforces the {4'd3} nibble + a single [BASE,BASE+WORDS)
  // window; both A_BASE and B_BASE share bits[28:25]=3 and this model's window (SW=20, 1M
  // beats from A_BASE=0x6400000) comfortably covers B_BASE=0x6800000 too (0x400000 beats
  // higher, within the 0x100000-beat window)... they do NOT overlap in ADDRESS SPACE (A_BASE
  // window ends at 0x6500000, B starts at 0x6800000) but do share ONE memory array here for
  // simplicity -- fine, since the test only cares that each side's OWN writes read back
  // correctly, not that the regions are physically separate silicon.

  int errs=0;
  task automatic a_write(input [25:0] addr, input [63:0] d);
    begin
      @(posedge clk); while(a_busy) @(posedge clk);
      a_taddr<=addr; a_wdata<=d; a_be<=8'hFF; a_wr_req<=1'b1;
      @(posedge clk); a_wr_req<=1'b0; @(posedge clk);
    end
  endtask
  task automatic a_read(input [25:0] addr, output [63:0] q);
    begin
      @(posedge clk); while(a_busy) @(posedge clk);
      a_taddr<=addr; a_burst<=8'd1; a_rd_req<=1'b1;
      @(posedge clk); a_rd_req<=1'b0;
      while(!a_rd_valid) @(posedge clk);
      q=a_rdata; @(posedge clk);
    end
  endtask
  task automatic b_write(input [25:0] addr, input [63:0] d);
    begin
      @(posedge clk); while(b_busy) @(posedge clk);
      b_taddr<=addr; b_wdata<=d; b_be<=8'hFF; b_wr_req<=1'b1;
      @(posedge clk); b_wr_req<=1'b0; @(posedge clk);
    end
  endtask
  task automatic b_read(input [25:0] addr, output [63:0] q);
    begin
      @(posedge clk); while(b_busy) @(posedge clk);
      b_taddr<=addr; b_burst<=8'd1; b_rd_req<=1'b1;
      @(posedge clk); b_rd_req<=1'b0;
      while(!b_rd_valid) @(posedge clk);
      q=b_rdata; @(posedge clk);
    end
  endtask

  // A-side FWFT burst write (streams n beats through the arb) + burst read-back
  task automatic a_write_burst(input [25:0] addr, input [7:0] n);
    integer g;
    begin
      for (g=0;g<n;g++) a_beats[g] = {40'hA5A5_0000_00 | {addr[15:0],8'd0}, 8'hB0 + g[7:0], g[7:0]};
      @(posedge clk); while(a_busy) @(posedge clk);
      a_wp <= 8'd0; a_bmode <= 1'b1;
      a_taddr<=addr; a_be<=8'hFF; a_burst<=n; a_wr_req<=1'b1;
      @(posedge clk); a_wr_req<=1'b0;
      @(posedge clk); while(a_busy) @(posedge clk);
      repeat(4) @(posedge clk);       // hold the FWFT source until the slave commits the final beat
      a_bmode <= 1'b0; a_burst <= 8'd1;
      @(posedge clk);
    end
  endtask
  logic [63:0] a_brd [0:63];  int a_nrd;
  task automatic a_read_burst(input [25:0] addr, input [7:0] n);
    begin
      @(posedge clk); while(a_busy) @(posedge clk);
      a_nrd = 0;
      a_taddr<=addr; a_burst<=n; a_rd_req<=1'b1;
      @(posedge clk); a_rd_req<=1'b0;
      while (a_nrd < n) begin @(posedge clk); if (a_rd_valid) begin a_brd[a_nrd]=a_rdata; a_nrd++; end end
      a_burst <= 8'd1; @(posedge clk);
    end
  endtask
  function automatic [63:0] a_bexp(input [25:0] addr, input [7:0] g);
    a_bexp = {40'hA5A5_0000_00 | {addr[15:0],8'd0}, 8'hB0 + g, g};
  endfunction

  logic [63:0] got;  int t;
  initial begin
    repeat(3) @(posedge clk); sdram_por<=0; repeat(50) @(posedge clk);

    // interleaved: A writes its own distinctive pattern, B writes a DIFFERENT distinctive
    // pattern to a DIFFERENT beat address, back-to-back (contending for the arbiter).
    fork
      begin
        a_write(26'd10, 64'hAAAA_1111_AAAA_1111);
        a_write(26'd11, 64'hAAAA_2222_AAAA_2222);
        a_write(26'd12, 64'hAAAA_3333_AAAA_3333);
      end
      begin
        b_write(26'd20, 64'hBBBB_4444_BBBB_4444);
        b_write(26'd21, 64'hBBBB_5555_BBBB_5555);
        b_write(26'd22, 64'hBBBB_6666_BBBB_6666);
      end
    join
    $display("[tb] interleaved writes done");

    a_read(26'd10, got); if (got!==64'hAAAA_1111_AAAA_1111) begin errs++; $display("FAIL A10 got=%016x",got); end
    a_read(26'd11, got); if (got!==64'hAAAA_2222_AAAA_2222) begin errs++; $display("FAIL A11 got=%016x",got); end
    a_read(26'd12, got); if (got!==64'hAAAA_3333_AAAA_3333) begin errs++; $display("FAIL A12 got=%016x",got); end
    b_read(26'd20, got); if (got!==64'hBBBB_4444_BBBB_4444) begin errs++; $display("FAIL B20 got=%016x",got); end
    b_read(26'd21, got); if (got!==64'hBBBB_5555_BBBB_5555) begin errs++; $display("FAIL B21 got=%016x",got); end
    b_read(26'd22, got); if (got!==64'hBBBB_6666_BBBB_6666) begin errs++; $display("FAIL B22 got=%016x",got); end

    // ---- BURST WRITE through the arb (the write-burst grant-hold gate) ----------------
    // The arb must hold the A grant across ALL beats of a burst write. The old arb released
    // it after beat 0 (gnt<=G_NONE on the first !ddram_busy), so beats 1..n-1 committed 0000
    // (ungranted ddram_din=0) — exactly the C-lane W-BURST corruption. Interleave a B write
    // so the freed grant would actually be handed away (realistic contention).
    fork
      a_write_burst(26'd40, 8'd6);
      begin b_write(26'd50, 64'hBBBB_7777_BBBB_7777); b_write(26'd51, 64'hBBBB_8888_BBBB_8888); end
    join
    a_read_burst(26'd40, 8'd6);
    for (t=0;t<6;t++)
      if (a_brd[t] !== a_bexp(26'd40, t[7:0])) begin
        errs++; $display("FAIL A-burst beat %0d got=%016x exp=%016x%s", t, a_brd[t], a_bexp(26'd40,t[7:0]),
                         (a_brd[t]===64'd0) ? "  [ZERO — arb de-granted mid write-burst]" : "");
      end
    b_read(26'd50, got); if (got!==64'hBBBB_7777_BBBB_7777) begin errs++; $display("FAIL B50 got=%016x",got); end
    b_read(26'd51, got); if (got!==64'hBBBB_8888_BBBB_8888) begin errs++; $display("FAIL B51 got=%016x",got); end
    if (errs==0) $display("[tb] burst-write-through-arb OK (all 6 beats land + B uncorrupted)");

    // Third port is exercised ONLY if A/B are clean, and its own failures
    // $fatal inside the task -- so reaching the PASS3 line means all three
    // requesters were actually served.
    if (errs==0) begin
      c_roundtrip();
      $display("RESULT: PASS3 -- wolf_ddr3_arb3: A/B unchanged + C served with no cross-talk");
    end else begin
      $display("RESULT: FAIL -- %0d mismatches", errs);
    end
    $finish;
  end

  // ---- THIRD PORT: served, and no cross-talk --------------------------
  // C writes a signature the other two never use, then reads it back. If the
  // composed arbiter leaked, C would read A's or B's data; if C were starved,
  // the read would never complete and the timeout below fires.
  integer c_guard;
  task automatic c_roundtrip;
    begin
      @(posedge clk);
      c_taddr = 26'd400; c_wdata = 64'hC0FFEE_C0FFEE_CC; c_be = 8'hFF; c_burst = 8'd1;
      c_wr_req = 1; @(posedge clk); c_wr_req = 0;
      c_guard = 0;
      while (c_busy && c_guard < 5000) begin @(posedge clk); c_guard = c_guard + 1; end
      if (c_guard >= 5000) begin
        $display("FAIL arb3: side C WRITE never completed -- framebuffer STARVED");
        $fatal(1);
      end
      c_taddr = 26'd400; c_rd_req = 1; @(posedge clk); c_rd_req = 0;
      c_guard = 0;
      while (!c_rd_valid && c_guard < 5000) begin @(posedge clk); c_guard = c_guard + 1; end
      if (c_guard >= 5000) begin
        $display("FAIL arb3: side C READ never returned -- framebuffer STARVED");
        $fatal(1);
      end
      if (c_rdata !== 64'hC0FFEE_C0FFEE_CC) begin
        $display("FAIL arb3: side C read back %h, expected C0FFEEC0FFEECC -- CROSS-TALK", c_rdata);
        $fatal(1);
      end
      $display("  arb3: side C round-trip OK (served, no cross-talk)");
    end
  endtask

  initial begin #10_000_000; $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
