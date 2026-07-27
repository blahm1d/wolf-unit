// tb_wolf_gfxdl_e2e.sv — gfx-ROM download END-TO-END integration gate:
//     interleave -> gfxdl FIFO -> wolf_gfx_ddr_top (write-combine + RMW be=FF)
//     -> wolf_ddr3_arb (B side; A side idle) -> FAITHFUL ddr3_avalon_model
// with the REAL MiSTer reset semantics every prior TB forgot (and the cab caught):
//     core rst is HIGH from time 0 through the ENTIRE download (core_rst =
//     rst | ioctl_download | ...) and only drops AFTER the download ends.
// A P0022-class regression (write path regated on rst) shows up here as the exact
// cab signature: wait_o stuck high forever = "download hangs".
//
// Also models the PLL-lock -> HPS-transfer idle gap (~500 cycles of nothing after
// sdram_por drops) that dropped the first cut's dl_active phase latch.
//
// GOLDEN = INDEPENDENT TRANSCRIPTION: the expected dest address of every byte is
// computed with the TB's OWN arithmetic straight from the spec in the
// wolf_gfx_interleave.sv header (chip=a>>20, off=a&0xFFFFF, group=chip>>2,
// lane=chip&3, group bases {0,0x400000,0x800000,0xC00000,0x1400000},
// dest=base+off*4+lane) — NOT by calling the interleave module (the DUT path uses
// the module; a broken module then MISMATCHES the golden, see mutant M3).
//
// Primary model config = the MEASURED f2h_sdram1 behavior: cfg_ignore_be=1
// (bridge drops per-byte BE on 1-beat writes, STV P1.5 cab-measured) AND
// cfg_write_lat=255 (max: posted-write realism, STV P1.6). +ignore_be=0 rerun
// must also pass (design writes be=FF only, so both are equivalent FOR IT —
// but NOT for the M2 partial-BE mutant, which only ignore_be=1 kills).
//
// Coverage windows (~4KB each, NOT the full 20MB):
//   W0 chip 0  (lane 0, group 0)
//   W1 chip 3  (lane 3, group 0)   — shares beats with W0 (RMW lane-merge proof)
//   W2 chip 4  (lane 0, group 1)
//   W3 chip 17 (lane 1, group 4)   — exercises the 0x1400000 gap-skip base
//   W4 straddle chip 7 -> chip 8   — crosses group 1 -> group 2 mid-window
//   W5 TRUE timeout-split pair (pipeline drained FIRST — verifier Finding 2: a
//      backlogged FIFO merges the pair into one flush and the case tests nothing):
//      ONE even-offset byte, 150 idle cycles (> the 64-cycle WFLUSH_IDLE so it
//      timeout-flushes ALONE, < the 255-cycle posting window so the partner's
//      flush fires INSIDE it), then its odd-offset partner. The production owner
//      forwards the first write; the current faithful model also specifies exact
//      single-beat RAW ordering, so its same-address RMW read publishes the pending
//      write even when the forwarding fast path is disabled.
//
// PASS = zero mismatches (full src readback + cg sample) + no hang + ack==push
//        + FIFO accepted every push + zero model protocol violations.
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_gfxdl_e2e;
  localparam [28:0] GFX_DDR_BASE = 29'h6800000;   // byte 0x34000000, region {4'd3,...}
  localparam int    MAXN = 21000;                 // 5*4096 + 2 = 20482 pushed bytes
  localparam int    NWIN = 6;

  logic clk = 0; always #5 clk = ~clk;
  logic sdram_por = 1;
  logic rom_download = 1;
  logic gfx_download = 0;
  wire  rst;

  logic        cfg_ib;   // ddr3 model cfg_ignore_be (plusarg, default 1 = measured bridge)
  logic [31:0] ib_arg;

  // ---- interleave: the DUT-path transform, used exactly like the emu top uses it ----
  logic [24:0] il_lin = '0;
  wire  [24:0] il_dest;
  wolf_gfx_interleave u_il (.lin_addr(il_lin), .dest_addr(il_dest));

  // ---- download FIFO -----------------------------------------------------------------
  logic        push = 0;
  logic [24:0] push_addr = '0;
  logic [7:0]  push_data = '0;
  wire         wait_o, fifo_idle;
  wire         dl_wr;  wire [24:0] dl_addr;  wire [7:0] dl_data;  wire dl_ack;
  wire [25:0]  dbg_pushes;
  wolf_gfxdl_fifo u_fifo (
    .clk(clk), .sdram_por(sdram_por),
    .push(push), .push_addr(push_addr), .push_data(push_data),
    .wait_o(wait_o), .idle_o(fifo_idle),
    .dl_wr(dl_wr), .dl_addr(dl_addr), .dl_data(dl_data), .dl_ack(dl_ack),
    .dbg_pushes(dbg_pushes));

  // ---- gfx DDR3 top (write path on sdram_por, read front-ends on rst) -----------------
  logic        src_req = 0;  logic [31:0] src_addr = '0;
  wire  [7:0]  src_data;     wire src_ack;
  logic        cg_req = 0;   logic [25:0] cg_addr = '0;
  wire  [7:0]  cg_data;      wire cg_ack;
  wire  [25:0] dbg_wbeats;   wire [15:0] dbg_srd, dbg_cgrd;
  wire         writer_idle;
  wire  [28:0] b_addr;  wire [7:0] b_burstcnt;  wire b_rd, b_we;
  wire  [63:0] b_din;   wire [7:0] b_be;
  wire         b_busy;  wire [63:0] b_dout;  wire b_dout_ready;
  wolf_gfx_ddr_top #(.GFX_DDR_BASE(GFX_DDR_BASE)) u_gfx (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .cg_req(cg_req), .cg_addr(cg_addr), .cg_data(cg_data), .cg_ack(cg_ack),
    .dl_wr(dl_wr), .dl_addr(dl_addr), .dl_data(dl_data), .dl_ack(dl_ack),
    .dl_idle(writer_idle),
    .dbg_wbeats(dbg_wbeats), .dbg_srd(dbg_srd), .dbg_cgrd(dbg_cgrd),
    .ddram_addr(b_addr), .ddram_burstcnt(b_burstcnt),
    .ddram_rd(b_rd), .ddram_we(b_we), .ddram_din(b_din), .ddram_be(b_be),
    .ddram_busy(b_busy), .ddram_dout(b_dout), .ddram_dout_ready(b_dout_ready));

  wolf_gfxdl_guard #(.QUIET_CYCLES(512)) u_guard (
    .clk(clk), .sdram_por(sdram_por), .rom_download(rom_download),
    .gfx_download(gfx_download),
    .fifo_idle(fifo_idle), .writer_idle(writer_idle), .core_hold(rst));

  // ---- 2-way arbiter: A (VRAM priority) tied to an IDLE requester, B = gfx -----------
  wire [28:0] p_addr;  wire [7:0] p_burstcnt;  wire p_rd, p_we;
  wire [63:0] p_din;   wire [7:0] p_be;
  wire        p_busy;  wire [63:0] p_dout;  wire p_dout_ready;
  wolf_ddr3_arb u_arb (
    .clk(clk),
    .a_addr(29'd0), .a_burstcnt(8'd0), .a_rd(1'b0), .a_we(1'b0),
    .a_din(64'd0), .a_be(8'd0), .a_busy(), .a_dout(), .a_dout_ready(),
    .b_addr(b_addr), .b_burstcnt(b_burstcnt), .b_rd(b_rd), .b_we(b_we),
    .b_din(b_din), .b_be(b_be), .b_busy(b_busy), .b_dout(b_dout), .b_dout_ready(b_dout_ready),
    .ddram_addr(p_addr), .ddram_burstcnt(p_burstcnt), .ddram_rd(p_rd), .ddram_we(p_we),
    .ddram_din(p_din), .ddram_be(p_be),
    .ddram_busy(p_busy), .ddram_dout(p_dout), .ddram_dout_ready(p_dout_ready));

  // ---- faithful DDR3 model: SW=22 (4M beats = 32MB) covers dest up to 0x17FFFFF ------
  wire [31:0] mdl_err;
  ddr3_avalon_model #(.BASE(GFX_DDR_BASE), .SW(22)) u_mdl (
    .clk(clk), .rst(sdram_por),
    .addr(p_addr), .burstcnt(p_burstcnt), .rd(p_rd), .we(p_we), .din(p_din), .be(p_be),
    .busy(p_busy), .dout(p_dout), .dout_ready(p_dout_ready),
    .cfg_busy(8'd2), .cfg_rlat(8'd3), .cfg_maxburst(8'd0), .cfg_gapevery(8'd0),
    .cfg_ignore_be(cfg_ib), .cfg_write_lat(8'd255), .err_count(mdl_err));

  // ---- ack bookkeeping (assertion 9: every push eventually acked, ack==push) ---------
  int ack_cnt = 0;
  always @(posedge clk) if (!sdram_por && dl_ack) ack_cnt <= ack_cnt + 1;

  // ---- golden model: INDEPENDENT dest-address transcription --------------------------
  // (own arithmetic from the wolf_gfx_interleave.sv header spec — NOT the module)
  function automatic [24:0] golden_dest(input [24:0] a);
    logic [31:0] chip, off, grp, lane, base;
    begin
      chip = a >> 20;            // 1MB chips -> chip index 0..19
      off  = a & 32'h000FFFFF;   // offset within the chip
      grp  = chip >> 2;          // 4 chips per group
      lane = chip & 32'h3;       // byte lane within the 32-bit word
      case (grp)
        32'd0:   base = 32'h0000000;
        32'd1:   base = 32'h0400000;
        32'd2:   base = 32'h0800000;
        32'd3:   base = 32'h0C00000;
        32'd4:   base = 32'h1400000;  // skips the empty U114-U117 0x1000000 window
        default: base = 32'h0;
      endcase
      golden_dest = base + off*4 + lane;
    end
  endfunction

  logic [24:0] exp_addr [0:MAXN-1];
  logic [7:0]  exp_data [0:MAXN-1];
  int          exp_win  [0:MAXN-1];
  int n_push = 0;

  // LCG state: logic [31:0] (UNSIGNED — a signed int LCG with % goes negative and
  // corrupts addresses; that exact trap was hit before in tb_wolf_gfx_interleave)
  logic [31:0] lcg = 32'h2C0FFEE1;

  // ---- push one byte through interleave+FIFO like hps_io/emu top does ----------------
  // Respect wait_o backpressure; FAIL if wait_o stays high >100000 consecutive cycles
  // (the "download hangs forever" cab signature).
  task automatic push_byte(input [24:0] lin, input int win);
    int stall;
    logic [7:0] d;
    begin
      lcg = lcg * 32'd1103515245 + 32'd12345;
      d   = lcg[23:16];
      il_lin <= lin;
      @(posedge clk);                       // let the comb interleave output settle
      stall = 0;
      while (wait_o) begin                  // hps_io stalls ioctl while ioctl_wait high
        @(posedge clk);
        stall = stall + 1;
        if (stall > 100000) begin
          $display("RESULT: FAIL -- HANG: wait_o stuck high >100000 cycles at push %0d (acked %0d, download hangs forever)",
                   n_push, ack_cnt);
          $finish;
        end
      end
      push_addr <= il_dest;                 // DUT path: interleave MODULE output
      push_data <= d;
      push      <= 1'b1;
      @(posedge clk);
      push      <= 1'b0;
      exp_addr[n_push] = golden_dest(lin);  // golden path: OWN arithmetic
      exp_data[n_push] = d;
      exp_win[n_push]  = win;
      n_push = n_push + 1;
    end
  endtask

  task automatic push_window(input [24:0] lin_base, input int nbytes, input int win);
    int k;
    begin
      for (k = 0; k < nbytes; k = k + 1) push_byte(lin_base + k[24:0], win);
    end
  endtask

  // ---- readback tasks: hold req LEVEL until ack (wolf_dma / wolf_mem contract) -------
  task automatic rd_src(input [31:0] a, output [7:0] q);
    begin
      @(posedge clk); src_addr <= a; src_req <= 1'b1;
      @(posedge clk); while (!src_ack) @(posedge clk);
      q = src_data; src_req <= 1'b0; @(posedge clk);
    end
  endtask
  task automatic rd_cg(input [25:0] a, output [7:0] q);
    begin
      @(posedge clk); cg_addr <= a; cg_req <= 1'b1;
      @(posedge clk); while (!cg_ack) @(posedge clk);
      q = cg_data; cg_req <= 1'b0; @(posedge clk);
    end
  endtask

  int win_err [0:NWIN-1];
  int errs = 0, proto_errs = 0;
  int k, drain_stall, n_src_rd, n_cg_rd;
  logic [7:0] got;

  initial begin
    if (!$value$plusargs("ignore_be=%d", ib_arg)) ib_arg = 32'd1;
    cfg_ib = ib_arg[0];
    for (k = 0; k < NWIN; k = k + 1) win_err[k] = 0;
    $display("[tb] gfx download e2e: cfg_ignore_be=%0d cfg_write_lat=255 (measured f2h_sdram1)", cfg_ib);

    // (1) power-on reset pulse; core rst STAYS HIGH (real MiSTer download semantics)
    sdram_por = 1;
    repeat (8) @(posedge clk);
    sdram_por <= 1'b0;

    // The framework may close index 0 before opening index 1. The guard must stay
    // armed across that gap or the CPU can run briefly against an empty gfx region.
    repeat (8) @(posedge clk);
    rom_download <= 1'b0;
    repeat (64) @(posedge clk);
    if (!rst) begin
      $display("[tb] FAIL: reset dropped in the index-0 to index-1 gap"); errs = errs + 1;
    end
    gfx_download <= 1'b1;

    // (3) PLL-lock -> HPS-transfer idle gap: ~500 idle cycles BEFORE any data
    // (killed the first cut's dl_active phase latch)
    repeat (500) @(posedge clk);

    // (4) download: ~4KB windows covering all interleave regimes + the group-4 gap-skip
    push_window(25'h0000000, 4096, 0);   // W0: chip 0  (lane 0, group 0)
    push_window(25'h0300000, 4096, 1);   // W1: chip 3  (lane 3, group 0) — same beats as W0
    push_window(25'h0400000, 4096, 2);   // W2: chip 4  (lane 0, group 1)
    push_window(25'h1100000, 4096, 3);   // W3: chip 17 (lane 1, group 4) — 0x1400000 base
    push_window(25'h07FF800, 4096, 4);   // W4: straddle chip 7 -> chip 8 (group 1 -> 2)
    $display("[tb] windows pushed: %0d bytes (rst still HIGH)", n_push);

    // W5: TRUE timeout-split pair. The first version of this case pushed the pair while
    // the FIFO was still backlogged at HWM from W0-W4, so A and B emerged at the write-
    // combiner 2 cycles apart and merged into ONE flush — the case never actually split
    // (verifier Finding 2), and the gate missed a real posted-write stale-read bug
    // (Finding 1). So: DRAIN the pipeline first, then split with a gap chosen INSIDE the
    // bridge's posting window (A flushes at ~64, its posted write lands at ~64+255; B's
    // flush RMW-read fires at ~150+64=214). The owner normally forwards A; the
    // model's ordered single-beat RAW rule also makes the fallback RMW exact.
    drain_stall = 0;
    while (ack_cnt < n_push) begin
      @(posedge clk);
      drain_stall = drain_stall + 1;
      if (drain_stall > 200000) begin
        $display("RESULT: FAIL -- HANG: pre-W5 drain stalled, acked %0d of %0d", ack_cnt, n_push);
        $finish;
      end
    end
    repeat (400) @(posedge clk);         // settle: W4 tail flush + its posted write land
    push_byte(25'h0002000, 5);           // even offset -> dest 0x8000 (beat lane 0)
    repeat (150) @(posedge clk);         // > WFLUSH_IDLE(64) so A timeout-flushes ALONE;
                                         // < cfg_write_lat(255) so B lands IN the window
    push_byte(25'h0002001, 5);           // odd partner -> dest 0x8004 (same beat, lane 4)
    gfx_download <= 1'b0;                // framework closes index 1 after the last push

    // (6) end of download: drain to ack==push while rst is STILL high
    drain_stall = 0;
    while (ack_cnt < n_push) begin
      @(posedge clk);
      drain_stall = drain_stall + 1;
      if (drain_stall > 200000) begin
        $display("RESULT: FAIL -- HANG: drain stalled, acked %0d of %0d pushes", ack_cnt, n_push);
        $finish;
      end
    end
    // Production reset guard: wait for FIFO empty and final DDR commit.
    drain_stall = 0;
    while (rst) begin
      @(posedge clk);
      drain_stall = drain_stall + 1;
      if (drain_stall > 200000) begin
        $display("RESULT: FAIL -- HANG: reset guard never observed a fully drained gfx path");
        $finish;
      end
    end
    if (!fifo_idle || !writer_idle) begin
      $display("[tb] FAIL: reset dropped before fifo/writer idle"); errs = errs + 1;
    end

    // Read the final posted byte immediately. This checks the model's ordered
    // single-beat RAW publication rule; even a shortened quiet period must return
    // the accepted final byte rather than stale DDR contents.
    rd_src({7'd0, exp_addr[n_push-1]}, got);
    if (got !== exp_data[n_push-1]) begin
      $display("[tb] MISMATCH immediate-final dest=%07x got=%02x exp=%02x",
               exp_addr[n_push-1], got, exp_data[n_push-1]);
      errs = errs + 1;
      win_err[exp_win[n_push-1]] = win_err[exp_win[n_push-1]] + 1;
    end

    // (9) ack==push + FIFO accepted everything after the immediate final-byte probe
    if (ack_cnt != n_push) begin
      $display("[tb] FAIL: ack_cnt=%0d != push=%0d (stuck bytes)", ack_cnt, n_push); errs = errs + 1;
    end
    if (dbg_pushes != n_push[25:0]) begin
      $display("[tb] FAIL: fifo dbg_pushes=%0d != push=%0d (FIFO dropped pushes)", dbg_pushes, n_push); errs = errs + 1;
    end
    if (dbg_wbeats != n_push[25:0]) begin
      $display("[tb] FAIL: dbg_wbeats=%0d != push=%0d", dbg_wbeats, n_push); errs = errs + 1;
    end
    $display("[tb] download drained: %0d pushes, %0d acks, dbg_wbeats=%0d", n_push, ack_cnt, dbg_wbeats);

    repeat (50) @(posedge clk);

    // (7) readback A: EVERY pushed byte via the blitter src port
    for (k = 0; k < n_push; k = k + 1) begin
      rd_src({7'd0, exp_addr[k]}, got);
      if (got !== exp_data[k]) begin
        if (errs < 12)
          $display("[tb] MISMATCH src win%0d dest=%07x got=%02x exp=%02x",
                   exp_win[k], exp_addr[k], got, exp_data[k]);
        errs = errs + 1;
        win_err[exp_win[k]] = win_err[exp_win[k]] + 1;
      end
    end
    n_src_rd = n_push + 1;
    $display("[tb] src readback done: %0d bytes, errs so far %0d", n_src_rd, errs);

    // (8) readback B: CPU gfx-window sample, ~1KB spread across all windows
    n_cg_rd = 0;
    for (k = 0; k < n_push; k = k + 20) begin
      rd_cg({1'b0, exp_addr[k]}, got);
      n_cg_rd = n_cg_rd + 1;
      if (got !== exp_data[k]) begin
        if (errs < 24)
          $display("[tb] MISMATCH cg win%0d dest=%07x got=%02x exp=%02x",
                   exp_win[k], exp_addr[k], got, exp_data[k]);
        errs = errs + 1;
        win_err[exp_win[k]] = win_err[exp_win[k]] + 1;
      end
    end
    $display("[tb] cg readback done: %0d bytes sampled", n_cg_rd);

    // model protocol violations are failures too (never weaken the oracle)
    proto_errs = mdl_err;
    if (proto_errs != 0) $display("[tb] FAIL: ddr3 model protocol violations = %0d", proto_errs);

    if (errs == 0 && proto_errs == 0)
      $display("RESULT: PASS -- gfx download e2e bit-exact: %0d bytes pushed under rst-high, %0d src + %0d cg reads, ack==push, cfg_ignore_be=%0d cfg_write_lat=255",
               n_push, n_src_rd, n_cg_rd, cfg_ib);
    else
      $display("RESULT: FAIL -- %0d mismatches (w0_chip0=%0d w1_chip3=%0d w2_chip4=%0d w3_chip17=%0d w4_straddle=%0d w5_tsplit=%0d) proto_errs=%0d ack=%0d push=%0d",
               errs, win_err[0], win_err[1], win_err[2], win_err[3], win_err[4], win_err[5],
               proto_errs, ack_cnt, n_push);
    $finish;
  end

  initial begin
    #100_000_000;   // 10M cycles: global watchdog
    $display("RESULT: FAIL -- TIMEOUT (global watchdog)");
    $finish;
  end
endmodule
`default_nettype wire
