// tb_wolf_vram_srt_dlane.sv — unit TB for the stv_vram_ddr_top D lane (SRT row-pair
// engine, P0027 Phase 2). Drives the srt_req/srt_we/srt_entry sideband directly
// against the faithful behavioral DDR3 model (posted writes + burst under-delivery
// armed) and checks, with directed oracles:
//
//   [case latch]      latch rows 510/511: srt_e0e1 returns the two base entries.
//   [case transfer]   transfer to rows 8/9: all 1024 FULL 16-bit entries (palette-
//                     high bytes included) land in the DDR backing store.
//                     <- the "drop last sub-burst" mutation dies here.
//   [case cpuvis]     a CPU (A-lane) read issued IMMEDIATELY after srt_done sees the
//                     transferred data (ordering: ack = retired to the backing store).
//   [case scaninv]    a scan row warmed BEFORE a transfer to it must NOT be served
//                     stale afterwards (the transfer must fire the row-cache
//                     invalidation with its 2-row span).
//                     <- the "skip invalidation" mutation dies here.
//   [case wrbusy]     wr_busy is asserted for the whole transfer (page publication
//                     must wait on an in-flight SRT erase).
//   [case corder]     fb (C-lane) writes accepted BEFORE a latch are visible in the
//                     latched buffer (D parks behind a drained C).
//
// Fork of the tb_wolf_vram_aba_partial conventions (same [case]/[oracle]/RESULT
// grammar; runner sim/run_wolf_vram_srt_dlane.sh compiles baseline + mutants).
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_vram_srt_dlane;
  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic rst = 1'b1;
  logic sdram_por = 1'b1;

  // ---- DUT accessor ports ----
  logic        req = 1'b0, we = 1'b0;
  logic [27:0] widx = '0;
  logic [3:0]  boff = '0;
  logic [5:0]  sz = 6'd16;
  logic [31:0] wd = '0;
  logic        videobank = 1'b1;
  logic [15:0] dma_palette = 16'h0000;
  logic [31:0] rdata;
  logic        done;
  logic        fb_we = 1'b0;
  logic [18:0] fb_addr = '0;
  logic [15:0] fb_wdata = '0;
  logic        fb_ack, wr_busy;
  logic [2:0]  dbg_cst;
  logic        scan_req = 1'b0;
  logic [18:0] scan_addr = '0;
  logic [15:0] scan_data;
  logic        scan_ack;
  logic        srt_req = 1'b0, srt_we = 1'b0;
  logic [18:0] srt_entry = '0;
  logic        srt_done;
  logic [31:0] srt_e0e1;

  // ---- DDR3 Avalon wires ----
  logic [28:0] ddram_addr;  logic [7:0] ddram_burstcnt;
  logic        ddram_rd, ddram_we;
  logic [63:0] ddram_din;   logic [7:0] ddram_be;
  logic        ddram_busy;
  logic [63:0] ddram_dout;  logic ddram_dout_ready;
  logic [31:0] err_count;

  stv_vram_ddr_top #(.VRAMW(32'h80000), .VRAM_DDR_BASE(29'h6400000)) dut (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .req(req), .we(we), .widx(widx), .boff(boff), .sz(sz), .wd(wd),
    .videobank(videobank), .dma_palette(dma_palette), .rdata(rdata), .done(done),
    .srt_req(srt_req), .srt_we(srt_we), .srt_entry(srt_entry),
    .srt_done(srt_done), .srt_e0e1(srt_e0e1),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack), .wr_busy(wr_busy),
    .dbg_cst(dbg_cst),
    .erase_start(1'b0), .erase_row0(9'd0), .erase_lines(10'd0), .erase_busy(),
    .scan_req(scan_req), .scan_addr(scan_addr), .scan_data(scan_data), .scan_ack(scan_ack),
    .ddram_addr(ddram_addr), .ddram_burstcnt(ddram_burstcnt), .ddram_rd(ddram_rd), .ddram_we(ddram_we),
    .ddram_din(ddram_din), .ddram_be(ddram_be),
    .ddram_busy(ddram_busy), .ddram_dout(ddram_dout), .ddram_dout_ready(ddram_dout_ready));

  // Faithful oracle: backpressure + read latency + 32-beat under-delivery cap +
  // 1-deep posted writes (the silicon hazard set the C/A lanes were hardened for).
  ddr3_avalon_model #(.BASE(29'h6400000), .SW(18), .INIT_MEM(1)) u_ddr (
    .clk(clk), .rst(sdram_por),
    .addr(ddram_addr), .burstcnt(ddram_burstcnt), .rd(ddram_rd), .we(ddram_we),
    .din(ddram_din), .be(ddram_be),
    .busy(ddram_busy), .dout(ddram_dout), .dout_ready(ddram_dout_ready),
    .cfg_busy(8'd2), .cfg_rlat(8'd3), .cfg_maxburst(8'd32), .cfg_gapevery(8'd0),
    .cfg_ignore_be(1'b0), .cfg_write_lat(8'd6),
    .err_count(err_count));

  // ---- helpers ------------------------------------------------------------
  integer fails = 0;

  function automatic logic [15:0] preseed_entry(input int unsigned r, input int unsigned c);
    if (r == 510)      preseed_entry = 16'h1500 ^ 16'(c);
    else if (r == 511) preseed_entry = 16'h2600 ^ 16'(c);
    else               preseed_entry = 16'h8000 | 16'((r*13 + c*5) & 'h7FFF);
  endfunction

  task automatic bd_set_entry(input int unsigned e, input logic [15:0] v);
    u_ddr.mem[e >> 2][16*(e & 3) +: 16] = v;
  endtask
  function automatic logic [15:0] bd_get_entry(input int unsigned e);
    bd_get_entry = u_ddr.mem[e >> 2][16*(e & 3) +: 16];
  endfunction

  task automatic srt_op(input logic op_we, input int unsigned entry_base,
                        input int timeout_cyc);
    int t;
    @(posedge clk);
    srt_we    <= op_we;
    srt_entry <= 19'(entry_base);
    srt_req   <= 1'b1;
    @(posedge clk);
    srt_req   <= 1'b0;
    t = 0;
    while (srt_done !== 1'b1) begin
      @(posedge clk);
      t++;
      if (t > timeout_cyc) begin
        $display("[oracle] TIMEOUT: srt op we=%0d base=%0h did not complete in %0d cycles", op_we, entry_base, timeout_cyc);
        $display("RESULT: FAIL");
        $finish;
      end
    end
  endtask

  // CPU A-lane 16-bit aligned read of word widx_i on the selected plane.
  task automatic cpu_read16(input int unsigned widx_i, input logic vbank,
                            output logic [15:0] v);
    int t;
    @(posedge clk);
    videobank <= vbank; we <= 1'b0; widx <= 28'(widx_i); boff <= 4'd0; sz <= 6'd16;
    req <= 1'b1;
    @(posedge clk);
    req <= 1'b0;
    t = 0;
    while (done !== 1'b1) begin
      @(posedge clk); t++;
      if (t > 20000) begin
        $display("[oracle] TIMEOUT: cpu read widx=%0h", widx_i);
        $display("RESULT: FAIL"); $finish;
      end
    end
    v = rdata[15:0];
    @(posedge clk);
  endtask

  // full-entry readback via the two byte planes
  task automatic cpu_read_entry(input int unsigned e, output logic [15:0] v);
    logic [15:0] lo, hi;
    int unsigned w;
    w = e >> 1;
    cpu_read16(w, 1'b1, lo);   // pixel plane: {e1[7:0], e0[7:0]}
    cpu_read16(w, 1'b0, hi);   // palette plane: {e1[15:8], e0[15:8]}
    if (e & 1) v = {hi[15:8], lo[15:8]};
    else       v = {hi[7:0],  lo[7:0]};
  endtask

  task automatic fb_write(input int unsigned e, input logic [15:0] v);
    int t;
    @(posedge clk);
    fb_addr <= 19'(e); fb_wdata <= v; fb_we <= 1'b1;
    t = 0;
    while (fb_ack !== 1'b1) begin
      @(posedge clk); t++;
      if (t > 20000) begin
        $display("[oracle] TIMEOUT: fb write e=%0h", e);
        $display("RESULT: FAIL"); $finish;
      end
    end
    fb_we <= 1'b0;
    @(posedge clk);
  endtask

  task automatic scan_read(input int unsigned e, output logic [15:0] v);
    int t;
    @(posedge clk);
    scan_addr <= 19'(e); scan_req <= 1'b1;
    t = 0;
    while (scan_ack !== 1'b1) begin
      @(posedge clk); t++;
      if (t > 60000) begin
        $display("[oracle] TIMEOUT: scan read e=%0h", e);
        $display("RESULT: FAIL"); $finish;
      end
    end
    v = scan_data;
    scan_req <= 1'b0;
    @(posedge clk);
  endtask

  task automatic check16(input string what, input logic [15:0] got, input logic [15:0] exp);
    if (got !== exp) begin
      fails++;
      $display("[oracle] MISMATCH %s: got %04h expected %04h", what, got, exp);
    end
  endtask

  // ---- main ---------------------------------------------------------------
  int unsigned r, c, e;
  logic [15:0] v;
  int busy_lo_during_xfer;

  initial begin : main
    // reset: persistent agent on sdram_por, engines on rst (P0022 split)
    repeat (8) @(posedge clk);
    sdram_por = 1'b0;
    repeat (4) @(posedge clk);
    rst = 1'b0;
    repeat (4) @(posedge clk);

    // preseed the DDR backing store (contract preseed for rows 0..511)
    for (r = 0; r < 512; r++)
      for (c = 0; c < 512; c++)
        bd_set_entry(r*512 + c, preseed_entry(r, c));

    // ---- [case latch]: rows 510/511 -> buffer; e0e1 = base entries --------
    $display("[case] latch rows 510/511");
    srt_op(1'b0, 510*512, 200000);
    check16("srt_e0e1 lo", srt_e0e1[15:0],  preseed_entry(510, 0));
    check16("srt_e0e1 hi", srt_e0e1[31:16], preseed_entry(510, 1));

    // ---- [case transfer]: buffer -> rows 8/9 (full entries, incl. bit15) --
    $display("[case] transfer to rows 8/9");
    busy_lo_during_xfer = 0;
    fork
      begin
        srt_op(1'b1, 8*512, 400000);
      end
      begin : busy_watch
        // wr_busy must rise with the op and hold until srt_done. (The op is latched
        // one clk after the srt_req pulse — wait for the first assertion, then any
        // low cycle before srt_done is a hole.)
        int tw;
        tw = 0;
        while (wr_busy !== 1'b1) begin
          @(posedge clk); tw++;
          if (tw > 100) begin
            $display("[oracle] WRBUSY-HOLE: wr_busy never rose for the SRT transfer");
            busy_lo_during_xfer = 1000;
            disable busy_watch;
          end
        end
        while (srt_done !== 1'b1) begin
          if (wr_busy !== 1'b1) busy_lo_during_xfer++;
          @(posedge clk);
        end
      end
    join
    $display("[case] wrbusy low-cycles during transfer = %0d", busy_lo_during_xfer);
    if (busy_lo_during_xfer != 0) begin
      fails++;
      $display("[oracle] WRBUSY-HOLE: wr_busy dropped %0d cycles inside an SRT transfer", busy_lo_during_xfer);
    end

    // ---- [case cpuvis]: an immediate CPU read sees the transferred tail ----
    $display("[case] cpuvis: read the LAST transferred entry right after srt_done");
    cpu_read_entry(8*512 + 1023, v);
    check16("cpuvis tail entry", v, preseed_entry(511, 511));
    // settle the posted backstop, then backdoor-verify ALL 1024 entries
    repeat (32) @(posedge clk);
    for (e = 0; e < 1024; e++) begin
      r = (e < 512) ? 510 : 511;
      c = e & 511;
      if (bd_get_entry(8*512 + e) !== preseed_entry(r, c)) begin
        fails++;
        if (fails < 12)
          $display("[oracle] DATA-MISMATCH: dst entry %0d = %04h expected %04h",
                   e, bd_get_entry(8*512 + e), preseed_entry(r, c));
      end
    end
    if (fails == 0) $display("[case] transfer data check: 1024/1024 entries exact");

    // ---- [case scaninv]: warmed scan row must not serve stale data --------
    $display("[case] scaninv: warm row 16, transfer over it, re-scan");
    // seed a distinct pattern in rows 16/17 so old != new
    for (c = 0; c < 512; c++) begin
      bd_set_entry(16*512 + c, 16'h4100 ^ 16'(c));
      bd_set_entry(17*512 + c, 16'h4200 ^ 16'(c));
    end
    scan_read(16*512 + 7, v);
    check16("scaninv warm read", v, 16'h4100 ^ 16'd7);
    // latch rows 510/511 again, then transfer over rows 16/17
    srt_op(1'b0, 510*512, 200000);
    srt_op(1'b1, 16*512, 400000);
    scan_read(16*512 + 7, v);
    check16("scaninv post-transfer read", v, preseed_entry(510, 7));
    if (v !== preseed_entry(510, 7))
      $display("[oracle] STALE-SCAN: row cache served pre-transfer data after an SRT transfer");

    // ---- [case corder]: fb (C) writes accepted BEFORE a latch are latched --
    $display("[case] corder: fb writes then latch rows 24/25");
    for (e = 0; e < 8; e++) fb_write(24*512 + e, 16'hB000 | 16'(e));
    srt_op(1'b0, 24*512, 200000);   // D must park behind the drained C first
    check16("corder e0", srt_e0e1[15:0],  16'hB000);
    check16("corder e1", srt_e0e1[31:16], 16'hB001);
    // transfer to rows 32/33 and verify the fb-written head landed
    srt_op(1'b1, 32*512, 400000);
    repeat (32) @(posedge clk);
    for (e = 0; e < 8; e++)
      if (bd_get_entry(32*512 + e) !== (16'hB000 | 16'(e))) begin
        fails++;
        $display("[oracle] CORDER-MISS: dst entry %0d = %04h expected %04h",
                 e, bd_get_entry(32*512 + e), 16'hB000 | 16'(e));
      end

    if (err_count !== 0) begin
      fails++;
      $display("[oracle] DDR-PROTOCOL: model err_count=%0d", err_count);
    end

    $display("[stats] fails=%0d ddr_err=%0d", fails, err_count);
    if (fails == 0) $display("RESULT: PASS");
    else            $display("RESULT: FAIL");
    $finish;
  end

  initial begin : watchdog
    #40_000_000;
    $display("[oracle] TIMEOUT: global watchdog");
    $display("RESULT: FAIL");
    $finish;
  end
endmodule
`default_nettype wire
