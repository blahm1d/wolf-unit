// tb_wolf_gfxdl_full.sv — FULL-SCALE (20,971,520-byte) gfx boot-copy gate.
//
// WHY (cab evidence 2026-07-10, first playable p0021 flash): the game BOOTS and runs
// attract, but SOME blit sources render as deterministic rectangular NOISE (identical
// across attract cycles) while others (title screen) are pixel-perfect. Noise = reads
// of never-written HPS DDR3 (Linux residue). Every copy-path PIECE is individually
// proven (interleave 5040/5040, wc/RMW adversarially verified, e2e windows 5x4KB) —
// but the integration was never run at the real 20 MB scale (gate-the-FSM lesson:
// module-proven != integration-proven; scale bugs live at 2^N boundaries and in
// FIFO/backpressure/timeout interplay only a full-length stream exercises).
//
// GATE: stream ALL 20 chips' real bytes (sim/build/umk3_gfx_linear.hex = the exact
// MRA-part order the HPS sends) through the REAL emu chain — wolf_gfx_interleave ->
// wolf_gfxdl_fifo -> wolf_gfx_ddr_top (write-combine + RMW full-beat) -> wolf_ddr3_arb
// -> ddr3_avalon_model with the CAB-MEASURED bridge config (cfg_ignore_be=1,
// cfg_write_lat=255, the STV P1.5/P1.6 silicon behavior). Then byte-diff the model's
// entire memory against an INDEPENDENT golden transform (own arithmetic from the
// wolf_gfx_interleave.sv header spec, same independence rule as tb_wolf_gfxdl_e2e).
//
// REPORT: total mismatches + first 20 detail lines + a PER-CHIP histogram (chip = the
// 1 MB MRA part) — a nonzero chip bucket names exactly which board ROM's art breaks,
// directly checkable against the cab photos (graveyard/The Pit corruption etc.).
// PASS iff 0 mismatches across all 20 MB (no tolerance, no sampling).

`default_nettype none
`timescale 1ns/1ps

module tb_wolf_gfxdl_full;

  localparam [28:0] GFX_DDR_BASE = 29'h6800000;
  localparam int    NBYTES       = 20*1048576;   // 20 chips x 1 MB

  // ---- clocks / resets (same shape as tb_wolf_gfxdl_e2e) ------------------------------
  logic clk = 0;  always #5 clk = ~clk;          // 100 MHz-ish; ratio irrelevant
  logic sdram_por = 1, rst = 1;

  // ---- REAL MRA-order byte stream ------------------------------------------------------
  logic [7:0] lin [0:NBYTES-1];
  integer rom_fd, rom_bytes;
  initial begin
    $display("startup: loading 20 MB binary ROM stream");
    rom_fd = $fopen("build/umk3_gfx_linear.bin", "rb");
    if (rom_fd == 0) begin
      $display("RESULT: FAIL -- cannot open build/umk3_gfx_linear.bin");
      $finish;
    end
    rom_bytes = $fread(lin, rom_fd);
    $fclose(rom_fd);
    if (rom_bytes != NBYTES) begin
      $display("RESULT: FAIL -- binary ROM size %0d, expected %0d", rom_bytes, NBYTES);
      $finish;
    end
    $display("startup: binary ROM stream loaded");
  end

  // ---- DUT chain: interleave -> FIFO -> gfx_ddr_top -> arb -> faithful DDR3 model ------
  logic [24:0] il_lin = '0;
  wire  [24:0] il_dest;
  wolf_gfx_interleave u_il (
    .mk3_layout_i(1'b0), .lin_addr(il_lin), .dest_addr(il_dest)
  );

  logic        push = 0;
  logic [24:0] push_addr = '0;
  logic [7:0]  push_data = '0;
  wire         wait_o;
  wire         dl_wr;  wire [24:0] dl_addr;  wire [7:0] dl_data;  wire dl_ack;
  wire [25:0]  dbg_pushes;
  wolf_gfxdl_fifo u_fifo (
    .clk(clk), .sdram_por(sdram_por),
    .push(push), .push_addr(push_addr), .push_data(push_data), .wait_o(wait_o),
    .idle_o(),
    .dl_wr(dl_wr), .dl_addr(dl_addr), .dl_data(dl_data), .dl_ack(dl_ack),
    .dbg_pushes(dbg_pushes));

  logic        src_req = 0;  logic [31:0] src_addr = '0;
  wire  [7:0]  src_data;     wire src_ack;
  logic        cg_req = 0;   logic [25:0] cg_addr = '0;
  wire  [7:0]  cg_data;      wire cg_ack;
  wire  [25:0] dbg_wbeats;   wire [15:0] dbg_srd, dbg_cgrd;
  wire  [28:0] b_addr;  wire [7:0] b_burstcnt;  wire b_rd, b_we;
  wire  [63:0] b_din;   wire [7:0] b_be;
  wire         b_busy;  wire [63:0] b_dout;  wire b_dout_ready;
  wolf_gfx_ddr_top #(.GFX_DDR_BASE(GFX_DDR_BASE)) u_gfx (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .src_req(src_req), .src_addr(src_addr), .src_active(1'b0), .src_stream(1'b0),
    .src_data(src_data), .src_ack(src_ack), .dcs_safe(),
    .cg_req(cg_req), .cg_addr(cg_addr), .cg_data(cg_data), .cg_ack(cg_ack),
    .dl_wr(dl_wr), .dl_addr(dl_addr), .dl_data(dl_data), .dl_ack(dl_ack), .dl_idle(),
    .dbg_wbeats(dbg_wbeats), .dbg_srd(dbg_srd), .dbg_cgrd(dbg_cgrd),
    .ddram_addr(b_addr), .ddram_burstcnt(b_burstcnt),
    .ddram_rd(b_rd), .ddram_we(b_we), .ddram_din(b_din), .ddram_be(b_be),
    .ddram_busy(b_busy), .ddram_dout(b_dout), .ddram_dout_ready(b_dout_ready));

  wire [28:0] p_addr;  wire [7:0] p_burstcnt;  wire p_rd, p_we;
  wire [63:0] p_din;   wire [7:0] p_be;
  wire        p_busy;  wire [63:0] p_dout;  wire p_dout_ready;
  wolf_ddr3_arb u_arb (
    .clk(clk), .b_allow(1'b1),
    .a_addr(29'd0), .a_burstcnt(8'd0), .a_rd(1'b0), .a_we(1'b0),
    .a_din(64'd0), .a_be(8'd0), .a_busy(), .a_dout(), .a_dout_ready(),
    .b_addr(b_addr), .b_burstcnt(b_burstcnt), .b_rd(b_rd), .b_we(b_we),
    .b_din(b_din), .b_be(b_be), .b_busy(b_busy), .b_dout(b_dout), .b_dout_ready(b_dout_ready),
    .ddram_addr(p_addr), .ddram_burstcnt(p_burstcnt), .ddram_rd(p_rd), .ddram_we(p_we),
    .ddram_din(p_din), .ddram_be(p_be),
    .ddram_busy(p_busy), .ddram_dout(p_dout), .ddram_dout_ready(p_dout_ready));

  // faithful DDR3 model, CAB-MEASURED worst-case bridge config: BE dropped + posted writes
  wire [31:0] mdl_err;
  ddr3_avalon_model #(.BASE(GFX_DDR_BASE), .SW(22), .INIT_MEM(0)) u_mdl (
    .clk(clk), .rst(sdram_por),
    .addr(p_addr), .burstcnt(p_burstcnt), .rd(p_rd), .we(p_we), .din(p_din), .be(p_be),
    .busy(p_busy), .dout(p_dout), .dout_ready(p_dout_ready),
    .cfg_busy(8'd2), .cfg_rlat(8'd3), .cfg_maxburst(8'd0), .cfg_gapevery(8'd0),
    .cfg_ignore_be(1'b1), .cfg_write_lat(8'd255), .err_count(mdl_err));

  // ---- INDEPENDENT golden dest transform (spec arithmetic, not the module) -------------
  function automatic [24:0] golden_dest(input [24:0] a);
    logic [31:0] chip, off, grp, lane, base;
    begin
      chip = a >> 20;
      off  = a & 32'h000FFFFF;
      grp  = chip >> 2;
      lane = chip & 32'h3;
      case (grp)
        32'd0:   base = 32'h0000000;
        32'd1:   base = 32'h0400000;
        32'd2:   base = 32'h0800000;
        32'd3:   base = 32'h0C00000;
        32'd4:   base = 32'h1400000;  // gap-skip (empty U114-U117 window) — midwunit.cpp gospel
        default: base = 32'h0;
      endcase
      golden_dest = base + off*4 + lane;
    end
  endfunction

  // ---- pre-seed the model with NOISE so "never written" != "happens to be 0" -----------
  // (real HPS DDR3 holds Linux residue; a hole must FAIL the diff, not luck into a match)
  initial begin
    $display("startup: seeding 32 MB DDR model");
    for (int w = 0; w < (1<<22); w++) begin
      u_mdl.mem[w] = {w ^ 32'h1F123BB5, w ^ 32'hBADC0FFE};
    end
    $display("startup: DDR model seeded");
  end

  // ---- push one byte exactly like hps_io/emu (respect wait_o backpressure) -------------
  int n_push = 0;
  task automatic push_byte(input [24:0] a);
    int stall;
    begin
      il_lin <= a;
      @(negedge clk);                       // settle and inspect backpressure mid-cycle
      stall = 0;
      while (wait_o) begin
        @(negedge clk);
        stall = stall + 1;
        if (stall > 100000) begin
          $display("RESULT: FAIL -- HANG: wait_o stuck >100000 cycles at push %0d", n_push);
          $finish;
        end
      end
      push_addr <= il_dest;
      push_data <= lin[a];
      push      <= 1'b1;
      @(posedge clk);
      push      <= 1'b0;
      n_push = n_push + 1;
    end
  endtask

  // ---- main ----------------------------------------------------------------------------
  // +PACED=1: HPS-equivalent pacing — the tight loop never lets the FIFO drain or the
  // write-combine idle-timeout (WFLUSH_IDLE=64) fire mid-stream; the real ARM download
  // has SD-read stalls and chunked bursts. Deterministic, simulation-bounded gaps:
  //   * every 64KB chunk: 80..207 cycles (FIFO drains dry, straggler flush fires)
  //   * every 1MB (per-chip file boundary): +512 cycles
  // This drives hundreds of wc/RMW straggler + FIFO-empty + resume seams across the
  // real 20MB while preserving the one-byte-per-clock ioctl throughput contract.
  int errors = 0;
  int chip_err [0:19];
  logic [24:0] dest;
  logic [7:0]  got, exp;
  int paced = 0;
  logic [31:0] plcg = 32'h5EEDFACE;
  initial begin
    if (!$value$plusargs("PACED=%d", paced)) paced = 0;
    for (int c = 0; c < 20; c++) chip_err[c] = 0;
    $display("startup: ROM image loaded; beginning full stream (paced=%0d)", paced);
    repeat (8) @(posedge clk);
    sdram_por <= 0;                          // POR release; core rst stays HIGH during
    repeat (4) @(posedge clk);               // download (the real cab state: P0022 domain)

    for (int a = 0; a < NBYTES; a++) begin
      push_byte(a[24:0]);
      if (paced != 0) begin
        if ((a & 32'h0FFFF) == 32'h0FFFF) begin       // every 64KB chunk
          plcg = plcg * 32'd1103515245 + 32'd12345;
          repeat (80 + plcg[6:0]) @(posedge clk);     // > WFLUSH_IDLE, bounded for simulation
        end
        if ((a & 32'h0FFFFF) == 32'h0FFFFF)           // per-chip file boundary
          repeat (512) @(posedge clk);
      end
      if ((a & 32'h0FFFFF) == 32'h0FFFFF)
        $display("progress: chip %0d/20 streamed (%0d pushes, %0d wbeats)",
                 (a>>20)+1, n_push, dbg_wbeats);
    end

    // drain: idle long past WFLUSH_IDLE(64) + posted-write latency (255) + FIFO depth
    repeat (4000) @(posedge clk);

    // ---- FULL 20 MB diff: model memory vs golden transform of the real stream ---------
    for (int a = 0; a < NBYTES; a++) begin
      dest = golden_dest(a[24:0]);
      got  = u_mdl.mem[dest[24:3]] >> (dest[2:0]*8);
      exp  = lin[a];
      if (got !== exp) begin
        if (errors < 20)
          $display("MISMATCH lin=%07x chip=u?%0d dest=%07x exp=%02x got=%02x",
                   a, a>>20, dest, exp, got);
        errors++;
        chip_err[a>>20]++;
      end
    end

    $display("---- per-chip mismatch histogram (chip index = MRA part order) ----");
    for (int c = 0; c < 20; c++)
      if (chip_err[c] != 0) $display("  chip[%0d] (MRA part %0d): %0d mismatched bytes", c, c, chip_err[c]);
    if (errors == 0 && mdl_err == 0)
      $display("PASS: tb_wolf_gfxdl_full -- all %0d bytes byte-exact in DDR3 (pushes=%0d, model_err=%0d)",
               NBYTES, n_push, mdl_err);
    else
      $display("RESULT: FAIL — %0d mismatched bytes of %0d (model_err=%0d)", errors, NBYTES, mdl_err);
    $finish;
  end

  // global timeout: 20M bytes x ~4 cycles + abbreviated pacing gaps + margin
  initial begin
    repeat (600_000_000) @(posedge clk);
    $display("RESULT: FAIL -- global timeout (streamed %0d of %0d)", n_push, NBYTES);
    $finish;
  end

endmodule

`default_nettype wire
