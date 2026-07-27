// tb_wolf_gfx_offset_xdiff.sv — LENS B: does the gfx line-cache + sequential prefetch
// runway EVER return WRONG BYTES when the source address stream is non-contiguous?
//
// The do_rink shape (HHD.ASM :350-377, midtunit_v.cpp:492-493 + :570-580):
//   width=860, endskip=460  ->  read 400 sequential bytes, then JUMP +460, next row.
// vs the drawing commands' shape: endskip=0 -> read `width` bytes, advance `width` (contiguous).
//
// ORACLE: an INDEPENDENT flat reference array (what every existing bench models) is
// compared byte-for-byte against what wolf_gfx_ddr_top returns for the SAME address
// sequence. USE_STREAM_HINT(1'b1) + src_active + src_stream driven exactly as
// wolf_top.sv:719 / wolf_dma.sv:846-847 do in production.
// Also counts accepted DDR3 read transactions per case (read amplification).
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_gfx_offset_xdiff;
  localparam [28:0] GFX_DDR_BASE = 29'h6800000;
  localparam integer SW = 15;              // 32768 beats = 256 KB window

  logic clk = 0;
  always #5 clk = ~clk;
  logic rst = 1, sdram_por = 1;

  logic        src_req = 0;
  logic [31:0] src_addr = 0;
  logic        src_active = 0;
  logic        src_stream = 0;
  wire  [7:0]  src_data;
  wire         src_ack;

  logic        cg_req = 0;
  logic [25:0] cg_addr = 0;
  wire  [7:0]  cg_data;
  wire         cg_ack;

  wire [28:0] ddram_addr;
  wire [7:0]  ddram_burstcnt;
  wire        ddram_rd, ddram_we;
  wire [63:0] ddram_din;
  wire [7:0]  ddram_be;
  wire        ddram_busy;
  wire [63:0] ddram_dout;
  wire        ddram_dout_ready;
  wire [31:0] model_errors;

  wolf_gfx_ddr_top #(.GFX_DDR_BASE(GFX_DDR_BASE), .USE_STREAM_HINT(1'b1)) dut (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .src_req(src_req), .src_addr(src_addr),
    .src_active(src_active), .src_stream(src_stream),
    .src_data(src_data), .src_ack(src_ack), .dcs_safe(),
    .cg_req(cg_req), .cg_addr(cg_addr), .cg_data(cg_data), .cg_ack(cg_ack),
    .dl_wr(1'b0), .dl_addr(25'd0), .dl_data(8'd0), .dl_ack(), .dl_idle(),
    .dbg_wbeats(), .dbg_srd(), .dbg_cgrd(),
    .ddram_addr(ddram_addr), .ddram_burstcnt(ddram_burstcnt),
    .ddram_rd(ddram_rd), .ddram_we(ddram_we), .ddram_din(ddram_din), .ddram_be(ddram_be),
    .ddram_busy(ddram_busy), .ddram_dout(ddram_dout), .ddram_dout_ready(ddram_dout_ready));

  ddr3_avalon_model #(.BASE(GFX_DDR_BASE), .SW(SW), .INIT_MEM(0)) mem (
    .clk(clk), .rst(sdram_por), .addr(ddram_addr), .burstcnt(ddram_burstcnt),
    .rd(ddram_rd), .we(ddram_we), .din(ddram_din), .be(ddram_be),
    .busy(ddram_busy), .dout(ddram_dout), .dout_ready(ddram_dout_ready),
    .cfg_busy(8'd2), .cfg_rlat(8'd12), .cfg_maxburst(8'd1), .cfg_gapevery(8'd0),
    .cfg_ignore_be(1'b0), .cfg_write_lat(8'd0), .err_count(model_errors));

  // ---- INDEPENDENT reference: the flat array every existing bench uses ----
  // Deterministic byte function, authored separately from the cache RTL.
  function automatic [7:0] ref_byte(input [31:0] a);
    reg [31:0] h;
    begin
      h = a * 32'h9E3779B1;
      h = h ^ (h >> 15);
      h = h + (a << 3) + 32'h5A5A0001;
      h = h ^ (h >> 7);
      ref_byte = h[7:0] | 8'h01;   // never 0: a dropped/uninitialised beat cannot alias a hit
    end
  endfunction

  integer ddr_reads;            // accepted DDR3 read transactions
  integer mism, reads, touts;
  integer cg_mism, cg_reads;

  // count accepted read transactions (rd asserted while not busy)
  always @(posedge clk)
    if (!sdram_por && ddram_rd && !ddram_busy) ddr_reads <= ddr_reads + 1;

  // ---- driver ----------------------------------------------------------
  // STREAM mode: src_req stays HIGH across the whole run and the address steps
  // on the ack edge (the back-to-back shape wolf_dma actually produces).
  task automatic src_read_stream(input [31:0] a);
    integer g;
    reg [7:0] exp;
    begin
      src_addr = a;
      src_req  = 1'b1;
      g = 0;
      @(posedge clk); #1;                 // ack is a 1-cycle pulse: it is low here
      while (!src_ack && g <= 4000) begin
        @(posedge clk); #1;
        g = g + 1;
      end
      if (g > 4000) begin
        touts = touts + 1;
        $display("FAIL: src timeout addr=%08x", a);
      end else begin
        exp = ref_byte(a);
        reads = reads + 1;
        if (src_data !== exp) begin
          mism = mism + 1;
          if (mism <= 12)
            $display("FAIL: src MISMATCH addr=%08x got=%02x exp=%02x", a, src_data, exp);
        end
      end
    end
  endtask

  task automatic cg_read(input [25:0] a);
    integer g;
    reg [7:0] exp;
    begin
      cg_addr = a; cg_req = 1'b1;
      g = 0;
      @(posedge clk); #1;
      while (!cg_ack && g <= 4000) begin
        @(posedge clk); #1;
        g = g + 1;
      end
      if (g > 4000) begin
        touts = touts + 1;
        $display("FAIL: cg timeout addr=%08x", a);
      end else begin
        exp = ref_byte({6'd0, a});
        cg_reads = cg_reads + 1;
        if (cg_data !== exp) begin
          cg_mism = cg_mism + 1;
          if (cg_mism <= 12)
            $display("FAIL: cg MISMATCH addr=%08x got=%02x exp=%02x", a, cg_data, exp);
        end
      end
      @(negedge clk); cg_req = 1'b0; @(negedge clk);
    end
  endtask

  // Run a blit-shaped source walk: `rows` rows of `draw` sequential bytes,
  // advancing the row base by `stride`. stride==draw => contiguous (offset 0).
  // stride> draw => the do_rink discontinuity.
  // cg_every: interleave a CPU gfx-window read every N source bytes (0 = none).
  task automatic run_blit(input [31:0] base, input integer rows,
                          input integer draw, input integer stride,
                          input integer cg_every);
    integer r, i, n;
    begin
      src_active = 1'b1;
      src_stream = 1'b1;      // bpp==8, unscaled: exactly wolf_dma.sv:847
      n = 0;
      for (r = 0; r < rows; r = r + 1)
        for (i = 0; i < draw; i = i + 1) begin
          src_read_stream(base + r*stride + i);
          n = n + 1;
          if (cg_every != 0 && (n % cg_every) == 0) begin
            @(negedge clk); src_req = 1'b0; @(negedge clk);
            cg_read(26'h10000 + n[25:0]);
            @(negedge clk);
          end
        end
      @(negedge clk);
      src_req = 1'b0; src_active = 1'b0; src_stream = 1'b0;
      @(negedge clk);
    end
  endtask

  integer cyc;
  always @(posedge clk) cyc <= cyc + 1;

  integer c_reads, c_mism, c_ddr, c_cyc;
  task automatic report_case(input [255:0] name);
    begin
      $display("CASE %0s : src_reads=%0d mismatches=%0d cg_reads=%0d cg_mismatches=%0d ddr_reads=%0d bytes_per_ddr_read=%0d.%02d cycles=%0d cyc_per_byte=%0d.%02d",
               name, reads - c_reads, mism - c_mism, cg_reads, cg_mism,
               ddr_reads - c_ddr,
               (ddr_reads - c_ddr) ? (reads - c_reads) / (ddr_reads - c_ddr) : 0,
               (ddr_reads - c_ddr) ? (((reads - c_reads) * 100) / (ddr_reads - c_ddr)) % 100 : 0,
               cyc - c_cyc,
               (reads - c_reads) ? (cyc - c_cyc) / (reads - c_reads) : 0,
               (reads - c_reads) ? (((cyc - c_cyc) * 100) / (reads - c_reads)) % 100 : 0);
      c_reads = reads; c_mism = mism; c_ddr = ddr_reads; c_cyc = cyc;
    end
  endtask

  integer b, k;
  integer seed_rand;
  integer jr, ja;
  initial begin
    ddr_reads = 0; mism = 0; reads = 0; touts = 0; cg_mism = 0; cg_reads = 0;
    c_reads = 0; c_mism = 0; c_ddr = 0; c_cyc = 0; cyc = 0;
    // preload the DDR3 model from the SAME reference function
    for (b = 0; b < (1<<SW); b = b + 1)
      for (k = 0; k < 8; k = k + 1)
        mem.mem[b][8*k +: 8] = ref_byte(b*8 + k);

    repeat (6) @(posedge clk);
    rst <= 1'b0; sdram_por <= 1'b0;
    repeat (4) @(posedge clk);

    // ---- CASE D: contiguous (a DRAWING command: reg0 = 0) -------------
    // width 400, advance 400. 4 rows.
    run_blit(32'h00001000, 4, 400, 400, 0);
    report_case("D_offset0_contiguous_400x4");

    // ---- CASE E: the do_rink shape (reg0 = 460) ------------------------
    // draw 400, advance 860 -> 460-byte source discontinuity every row.
    run_blit(32'h00004000, 4, 400, 860, 0);
    report_case("E_offset460_dorink_400draw_860stride");

    // ---- CASE E2: same, tall (real rink strips walk many rows) ---------
    run_blit(32'h0000C000, 16, 400, 860, 0);
    report_case("E2_offset460_16rows");

    // ---- CASE F: do_rink shape WITH interleaved CPU gfx-window reads ----
    // (the RTL header claims Open Ice does exactly this during rink spans)
    run_blit(32'h00014000, 6, 400, 860, 37);
    report_case("F_offset460_with_cgfx_interleave");

    // ---- CASE G: adversarial — random jumps, worst case for a runway ----
    seed_rand = 32'h1234_5678;
    src_active = 1'b1; src_stream = 1'b1;
    for (jr = 0; jr < 600; jr = jr + 1) begin
      ja = ($random(seed_rand) & 32'h0001FFFF);
      src_read_stream(32'h00000000 + ja);
    end
    @(negedge clk); src_req = 1'b0; src_active = 1'b0; src_stream = 1'b0; @(negedge clk);
    report_case("G_adversarial_random_jumps");

    // ---- CASE H: backward walk (yflip strips walk sy downward) ---------
    src_active = 1'b1; src_stream = 1'b1;
    for (jr = 0; jr < 400; jr = jr + 1)
      src_read_stream(32'h0001C000 + (399 - jr));
    @(negedge clk); src_req = 1'b0; src_active = 1'b0; src_stream = 1'b0; @(negedge clk);
    report_case("H_backward_walk");

    $display("TOTAL src_reads=%0d src_mismatches=%0d cg_reads=%0d cg_mismatches=%0d timeouts=%0d model_errors=%0d",
             reads, mism, cg_reads, cg_mism, touts, model_errors);
    if (mism == 0 && cg_mism == 0 && touts == 0 && model_errors == 0)
      $display("PASS: every returned byte matched the flat reference in all cases");
    else
      $display("FAIL: cache returned data that diverges from the flat reference");
    $finish;
  end

  initial begin
    #40_000_000;
    $display("FAIL: global timeout");
    $finish;
  end
endmodule
`default_nettype wire
