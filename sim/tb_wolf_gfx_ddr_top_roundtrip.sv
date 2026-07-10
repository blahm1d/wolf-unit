// tb_wolf_gfx_ddr_top_roundtrip.sv — write/read round-trip proof for wolf_gfx_ddr_top's
// posted per-byte boot-copy write side: write known pseudo-random byte patterns via dl_wr,
// then read every byte back via the ALREADY-real-data-proven src_req path.
//
// TWO stimulus sections, both byte-exact-verified:
//   A) SEQUENTIAL addresses 0..NBYTES-1 (the original pattern — covers dense beat fill).
//   B) STRIDE-4 addresses (dest = base + i*4 + lane, lane 0..3 — the pattern the REAL
//      interleave transform produces). This is the discriminating case the first cut's
//      beat-accumulator bug slipped through: lanes 0..2 NEVER produce addr[2:0]==7, so any
//      "accumulate 8 then commit on ==7" scheme silently drops them. A sequential-only TB
//      cannot catch that (self-consistent-TB blind spot); this section would FAIL against
//      the reverted accumulator design.
//
// Handshake contract under test (WRITE-COMBINE design): every byte's dl_ack is FAST
// (accepted into the combine buffer, ~1-2 cycles) — NOT DDR3-completion. The tail byte(s)
// of a burst only reach DDR3 via the ~64-cycle idle-timeout flush, so after the FINAL push
// the TB waits ~300 cycles before any readback. The DDR3 model runs cfg_ignore_be=1 (the
// MEASURED bridge behavior, STV P1.5: partial BE is cab-refuted) — the DUT must emit
// full-beat be=FF RMW writes only; a partial-BE design FAILS this gate.
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_gfx_ddr_top_roundtrip;
  localparam [28:0] GFX_DDR_BASE = 29'h6800000;
  localparam int NBYTES  = 4096;          // section A: several beats, edge alignment cases
  localparam int SBASE   = 32'h8000;      // section B base (disjoint from section A range)
  localparam int SPERLN  = 1024;          // section B: bytes per lane
  localparam int SNBYTES = 4*SPERLN;      // section B total

  logic clk = 0; always #5 clk = ~clk;
  logic rst = 1;
  logic sdram_por = 1;

  logic        src_req=0; logic [31:0] src_addr=0; logic [7:0] src_data; logic src_ack;
  logic [7:0]  cg_data; logic cg_ack;
  logic        dl_wr=0;   logic [24:0] dl_addr=0;  logic [7:0] dl_data=0; logic dl_ack;

  wire [28:0] ddram_addr; wire [7:0] ddram_burstcnt; wire ddram_rd, ddram_we;
  wire [63:0] ddram_din; wire [7:0] ddram_be; wire ddram_busy;
  wire [63:0] ddram_dout; wire ddram_dout_ready;

  wolf_gfx_ddr_top #(.GFX_DDR_BASE(GFX_DDR_BASE)) dut (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .cg_req(1'b0), .cg_addr(26'd0), .cg_data(cg_data), .cg_ack(cg_ack),
    .dl_wr(dl_wr), .dl_addr(dl_addr), .dl_data(dl_data), .dl_ack(dl_ack),
    .dbg_wbeats(), .dbg_srd(), .dbg_cgrd(),
    .ddram_addr(ddram_addr), .ddram_burstcnt(ddram_burstcnt),
    .ddram_rd(ddram_rd), .ddram_we(ddram_we), .ddram_din(ddram_din), .ddram_be(ddram_be),
    .ddram_busy(ddram_busy), .ddram_dout(ddram_dout), .ddram_dout_ready(ddram_dout_ready));

  ddr3_avalon_model #(.BASE(GFX_DDR_BASE), .SW(16)) u_ddrm (
    .clk(clk), .rst(sdram_por), .addr(ddram_addr), .burstcnt(ddram_burstcnt),
    .rd(ddram_rd), .we(ddram_we), .din(ddram_din), .be(ddram_be),
    .busy(ddram_busy), .dout(ddram_dout), .dout_ready(ddram_dout_ready),
    .cfg_busy(8'd2), .cfg_rlat(8'd3), .cfg_maxburst(8'd0), .cfg_gapevery(8'd0),
    .cfg_ignore_be(1'b1), .cfg_write_lat(8'd0), .err_count());   // ignore_be=1 = measured bridge (STV P1.5)

  logic [7:0] model_seq [0:NBYTES-1];
  logic [7:0] model_str [0:SNBYTES-1];   // indexed lane*SPERLN + i; addr = SBASE + i*4 + lane
  integer i, lane, seed;
  int errs=0;

  task automatic wr_byte(input [24:0] a, input [7:0] d);
    begin
      @(posedge clk); dl_addr<=a; dl_data<=d; dl_wr<=1'b1;
      @(posedge clk); while(!dl_ack) @(posedge clk);   // per-byte multi-cycle ack
      dl_wr<=1'b0; @(posedge clk);
    end
  endtask
  task automatic rd_byte(input [31:0] a, output [7:0] q);
    begin
      @(posedge clk); src_addr<=a; src_req<=1'b1;
      @(posedge clk); while(!src_ack) @(posedge clk);
      q = src_data; src_req<=1'b0; @(posedge clk);
    end
  endtask

  logic [7:0] got;
  initial begin
    seed = 32'hC0FFEE;
    repeat(3) @(posedge clk); rst<=0; sdram_por<=0; repeat(50) @(posedge clk);

    // ---- section A: sequential write pass -------------------------------------------
    for (i=0;i<NBYTES;i=i+1) begin
      seed = seed*1103515245+12345; model_seq[i] = seed[7:0];
      wr_byte(i[24:0], model_seq[i]);
    end
    $display("[tb] section A write pass done: %0d sequential bytes", NBYTES);

    // ---- section B: stride-4 interleave-shaped write pass ----------------------------
    // dest = SBASE + i*4 + lane — lanes 0..2 never hit addr[2:0]==7 (accumulator killer)
    for (lane=0;lane<4;lane=lane+1) begin
      for (i=0;i<SPERLN;i=i+1) begin
        seed = seed*1103515245+12345; model_str[lane*SPERLN+i] = seed[7:0];
        wr_byte(SBASE + i*4 + lane, model_str[lane*SPERLN+i]);
      end
    end
    $display("[tb] section B write pass done: %0d stride-4 bytes (4 lanes x %0d)", SNBYTES, SPERLN);

    // post-push settle: acks are fast (combine-buffer accept); the tail beat only flushes
    // via the ~64-cycle idle timeout — wait well past it so the last bytes land in DDR3.
    repeat(300) @(posedge clk);

    // ---- section A readback -----------------------------------------------------------
    for (i=0;i<NBYTES;i=i+1) begin
      rd_byte(i[31:0], got);
      if (got !== model_seq[i]) begin
        if (errs<12) $display("FAIL seq addr=%0d got=%02x exp=%02x", i, got, model_seq[i]);
        errs++;
      end
    end
    $display("[tb] section A readback done: %0d bytes, errs so far %0d", NBYTES, errs);

    // ---- section B readback -----------------------------------------------------------
    for (lane=0;lane<4;lane=lane+1) begin
      for (i=0;i<SPERLN;i=i+1) begin
        rd_byte(SBASE + i*4 + lane, got);
        if (got !== model_str[lane*SPERLN+i]) begin
          if (errs<12) $display("FAIL stride lane=%0d i=%0d addr=%0h got=%02x exp=%02x",
                                lane, i, SBASE+i*4+lane, got, model_str[lane*SPERLN+i]);
          errs++;
        end
      end
    end

    if (errs==0) $display("RESULT: PASS -- wolf_gfx_ddr_top round-trip bit-exact (%0d seq + %0d stride-4 bytes)", NBYTES, SNBYTES);
    else         $display("RESULT: FAIL -- %0d mismatches", errs);
    $finish;
  end
  initial begin #60_000_000; $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
