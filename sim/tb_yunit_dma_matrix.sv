// tb_yunit_dma_matrix.sv — EXHAUSTIVE golden-model comparison for the Y-unit
// sprite blitter (yunit_dma) against MAME's dma_w + dma_draw semantics.
//
// Golden model = an in-TB behavioral transcription of the MAME spec (behavior
// only, no MAME code), cited per block:
//   dma_w register fill      docs/mame-ref/midyunit_v.cpp:456-462
//   xflip / rowbytes setup   :464-478  (non-yawdim path; Smash T.V.)
//   Y clipping               :481-488  (the `offset +=` clip adjustments at
//   X clipping               :491-512   :484/:496/:507 are DEAD STORES — the
//   offset normalize         :515-518   assignment at :518 overwrites them —
//   row loop / overrun guard dma_draw :276-291 (guard: o>=0x06000000 && mode<0xC,
//                                     per-row, checked on the row's own base)
//   16 draw modes            :294-357
//   completion + IRQ         :370-374 (busy falls, LINT1 asserts; any COMMAND
//                                     write clears — :433)
// yflip (COMMAND bit 5) is documented at :406 but NEVER consumed by dma_w or
// dma_draw — games y-flip via negative ROWBYTES. There is NO pixel-skip or
// prescale on Y-unit (that is T-unit hardware).
//
// Case matrix: all 16 modes x {xflip off,on} x {no clip, left, right, top,
// bottom} on a zero-containing synthetic source (zeros every 3rd pixel), plus
// targeted edges: zero width/height, fully-clipped both directions, the
// overrun boundary mid-blit (catches a stale-guard row-suppression bug),
// full overrun for read modes vs color modes (guard exempts mode>=0xC),
// offset<0x02000000 normalize, negative rowbytes, yflip-bit no-op, all-zero
// source stretch, 512-wide blits, xflip width=xpos edge, bottom band rows
// 510/511, width=1.
//
// Comparison is ORDERED: the DUT must produce exactly MAME's write sequence
// (row-major, tx ascending / descending under xflip), same addresses, same
// {palette,pixel} data. Source patterns are SYNTHETIC (no ROM data).
//
// Run:  cd sim && ./run.sh tb_yunit_dma_matrix

`default_nettype none
`timescale 1ns/1ps

module tb_yunit_dma_matrix;
  import yunit_pkg::*;

  // ---- clock / reset -----------------------------------------------------
  logic clk = 0, rst = 1;
  always #5 clk = ~clk;

  // ---- DUT ---------------------------------------------------------------
  logic        reg_we;
  logic  [3:0] reg_addr;
  logic [15:0] reg_wdata;
  logic [15:0] reg_rdata;
  logic        src_req;
  logic [23:0] src_addr;
  logic  [7:0] src_data;
  logic        src_ack;
  logic        fb_we;
  logic [FB_ADDR_W-1:0] fb_addr;
  logic [15:0] fb_wdata;
  wire         fb_ack = 1'b1;   // 1-cycle write model -> blitter never waits (as before)
  logic        busy, blit_irq;
  logic [15:0] dma_palette;

  yunit_dma dut(.*);

  // ---- Synthetic gfx source (zero-containing; NO ROM data) ---------------
  // 0x0000-0x2FFF: zeros every 3rd pixel, nonzero 6-bit values elsewhere.
  // 0x3000-0x3FFF: all-zero stretch (transparent-mode torture).
  localparam int GFX_N = 'h4000;
  logic [7:0] gfxm [0:GFX_N-1];
  initial begin
    for (int i = 0; i < GFX_N; i++) begin
      if (i >= 'h3000)          gfxm[i] = 8'h00;
      else if ((i % 3) == 0)    gfxm[i] = 8'h00;
      else                      gfxm[i] = 8'h01 | ((i*7 + 3) & 8'h3E);
    end
  end

  // Source model: 1-cycle ack (canonical harness model, same as the
  // integrated TBs). Out-of-range reads return 0x00 — matching MAME's
  // zero-filled m_gfx_rom beyond the loaded pixel data.
  always_ff @(posedge clk) begin
    if (rst) begin src_ack <= 1'b0; src_data <= 8'h00; end
    else begin
      src_ack  <= src_req;
      src_data <= (src_addr < GFX_N) ? gfxm[src_addr[13:0]] : 8'h00;
    end
  end

  // ---- Scoreboard: ordered capture of DUT frame-buffer writes -------------
  localparam int MAXW = 8192;
  logic [17:0] got_addr [0:MAXW-1];
  logic [15:0] got_data [0:MAXW-1];
  int nwr = 0;
  always_ff @(posedge clk) if (!rst && fb_we) begin
    if (nwr < MAXW) begin
      got_addr[nwr] = fb_addr;
      got_data[nwr] = fb_wdata;
    end
    nwr = nwr + 1;
  end

  // ---- Golden model (MAME dma_w + dma_draw, transcribed from spec) --------
  logic [17:0] exp_addr [0:MAXW-1];
  logic [15:0] exp_data [0:MAXW-1];
  int exp_n;

  // Source read as the golden sees it: byte(pixel) index, uint32.
  // Same synthetic array + same OOB->0 rule as the DUT-side model.
  function automatic logic [7:0] gsrc(input logic [31:0] o);
    if (o < GFX_N) gsrc = gfxm[o[13:0]];
    else           gsrc = 8'h00;
  endfunction

  task automatic emit(input integer a, input logic [15:0] d);
    begin
      if (exp_n < MAXW) begin
        exp_addr[exp_n] = a[17:0];
        exp_data[exp_n] = d;
      end
      exp_n = exp_n + 1;
    end
  endtask

  task automatic golden_blit(
    input logic [15:0] cmd, rb, offlo, offhi, xs, ys, w, h, pal, col);
    integer rowbytes, xpos, ypos, width, height, dx, mode;
    integer x, y, tx, ty;
    logic [31:0] gfxoffset, offset, o;
    logic [15:0] pal16, col16;
    logic  [7:0] px;
    begin
      exp_n = 0;

      // dma_w fill-in (midyunit_v.cpp:456-462): rowbytes/xpos/ypos are
      // (int16_t) sign-extended into int32; width/height are uint16->int32;
      // palette = (uint16)(reg<<8); color = reg & 0xff, then pal|color.
      rowbytes  = {{16{rb[15]}}, rb};
      xpos      = {{16{xs[15]}}, xs};
      ypos      = {{16{ys[15]}}, ys};
      width     = {16'd0, w};
      height    = {16'd0, h};
      pal16     = {pal[7:0], 8'h00};
      col16     = pal16 | {8'h00, col[7:0]};
      gfxoffset = {offhi, offlo};

      // xflip setup (:464-478, !yawdim): rebase source to row start, adjust
      // rowbytes, move xpos to the right edge. dx from command bit 4 (:264).
      if (cmd[4]) begin
        gfxoffset = gfxoffset - ((width - 1) * 8);
        rowbytes  = (rowbytes - width + 3) & ~3;
        xpos      = xpos + width - 1;
        dx        = -1;
      end else begin
        rowbytes  = (rowbytes + width + 3) & ~3;
        dx        = 1;
      end

      // Y clipping (:481-488). NOTE: MAME's `m_dma_state.offset +=` terms
      // here and in X clipping are dead stores (overwritten at :518) — the
      // source is NOT advanced for clipped rows/columns. Reproduced.
      if (ypos < 0) begin
        height = height + ypos;
        ypos   = 0;
      end
      if (ypos + height > 512) height = 512 - ypos;

      // X clipping (:491-512)
      if (!cmd[4]) begin
        if (xpos < 0) begin
          width = width + xpos;
          xpos  = 0;
        end
        if (xpos + width > 512) width = 512 - xpos;
      end else begin
        if (xpos >= 512) begin
          width = width - (xpos - 511);
          xpos  = 511;
        end
        if (xpos - width < 0) width = xpos;
      end

      // offset normalize (:515-518) then bits->bytes (dma_draw :268)
      if (gfxoffset < 32'h0200_0000) gfxoffset = gfxoffset + 32'h0200_0000;
      offset = (gfxoffset - 32'h0200_0000) >> 3;

      mode = {28'd0, cmd[3:0]};

      // row loop (dma_draw :276-359)
      for (y = 0; y < height; y = y + 1) begin
        tx = xpos;
        ty = (ypos + y) & 'h1ff;
        o  = offset;
        offset = offset + rowbytes;         // uint32 += int32 (wraps)
        // overrun guard (:290): per-row, on the row's own base, read modes only
        if (!((o >= 32'h0600_0000) && (mode < 12))) begin
          for (x = 0; x < width; x = x + 1) begin
            px = 8'h00;
            if (mode >= 1 && mode <= 11) begin  // cases 0x1-0xB read base[o++]
              px = gsrc(o);
              o  = o + 1;
            end
            case (mode)
              0: ;                                                   // :296 draw nothing
              1:      if (px == 8'h00) emit(ty*512 + tx, pal16);     // :299 draw only 0
              2:      if (px != 8'h00) emit(ty*512 + tx, pal16 | {8'h00, px}); // :305
              3:      emit(ty*512 + tx, pal16 | {8'h00, px});        // :314 draw all
              4, 5:   if (px == 8'h00) emit(ty*512 + tx, col16);     // :319 color only 0
              6, 7:   begin                                          // :326 color 0, copy rest
                        if (px == 8'h00) emit(ty*512 + tx, col16);
                        else             emit(ty*512 + tx, pal16 | {8'h00, px});
                      end
              8, 10:  if (px != 8'h00) emit(ty*512 + tx, col16);     // :335 color non-0
              9, 11:  begin                                          // :342 color non-0, copy rest
                        if (px != 8'h00) emit(ty*512 + tx, col16);
                        else             emit(ty*512 + tx, pal16 | {8'h00, px});
                      end
              default: emit(ty*512 + tx, col16);                     // :351 0xC-0xF color all
            endcase
            tx = tx + dx;
          end
        end
      end
    end
  endtask

  // ---- Case driver ---------------------------------------------------------
  function automatic logic [15:0] s16(input integer v);
    s16 = v[15:0];
  endfunction

  task automatic wr(input [3:0] a, input [15:0] d);
    begin
      @(posedge clk); reg_we <= 1; reg_addr <= a; reg_wdata <= d;
      @(posedge clk); reg_we <= 0; reg_addr <= 0; reg_wdata <= 0;
    end
  endtask

  int errors = 0;
  int ncases = 0;
  int total_writes = 0;

  task automatic run_case(
    input integer id,
    input logic [15:0] cmd, rb, offlo, offhi, xs, ys, w, h, pal, col);
    integer guard, i, casefail;
    begin
      golden_blit(cmd, rb, offlo, offhi, xs, ys, w, h, pal, col);

      wr(DMA_ROWBYTES, rb);
      wr(DMA_OFFSETLO, offlo);
      wr(DMA_OFFSETHI, offhi);
      wr(DMA_XSTART,   xs);
      wr(DMA_YSTART,   ys);
      wr(DMA_WIDTH,    w);
      wr(DMA_HEIGHT,   h);
      wr(DMA_PALETTE,  pal);
      wr(DMA_COLOR,    col);
      nwr = 0;
      wr(DMA_COMMAND, cmd | 16'h8000);   // trigger

      // The trigger write clears blit_irq at its landing edge; the earliest
      // re-assert (empty blit) is 2 edges later. Consume one edge so the wait
      // loop samples the CLEARED value (post-NBA), not the previous case's 1.
      @(posedge clk);

      guard = 0;
      while (!blit_irq && guard < 400000) begin
        @(posedge clk); guard = guard + 1;
      end
      casefail = 0;
      if (guard >= 400000) begin
        $display("FAIL case %0d (cmd=%04x): no completion IRQ", id, cmd);
        casefail = casefail + 1;
      end
      repeat (4) @(posedge clk);
      if (busy) begin
        $display("FAIL case %0d (cmd=%04x): busy still set after IRQ", id, cmd);
        casefail = casefail + 1;
      end
      if (reg_rdata[15]) begin  // reg_addr idles at 0 -> COMMAND readback
        $display("FAIL case %0d: COMMAND bit15 readback still set", id);
        casefail = casefail + 1;
      end

      if (nwr != exp_n) begin
        $display("FAIL case %0d (cmd=%04x xs=%0d ys=%0d w=%0d h=%0d rb=%0d off=%04x_%04x): %0d writes, expected %0d",
                 id, cmd, $signed(xs), $signed(ys), w, h, $signed(rb), offhi, offlo, nwr, exp_n);
        casefail = casefail + 1;
      end else begin
        for (i = 0; i < exp_n; i = i + 1) begin
          if ((got_addr[i] !== exp_addr[i]) || (got_data[i] !== exp_data[i])) begin
            if (casefail < 6)
              $display("FAIL case %0d (cmd=%04x) write %0d: got (y=%0d x=%0d, %04x) exp (y=%0d x=%0d, %04x)",
                       id, cmd, i,
                       got_addr[i][17:9], got_addr[i][8:0], got_data[i],
                       exp_addr[i][17:9], exp_addr[i][8:0], exp_data[i]);
            casefail = casefail + 1;
          end
        end
      end

      if (casefail != 0) errors = errors + 1;
      else               total_writes = total_writes + exp_n;
      ncases = ncases + 1;
    end
  endtask

  // ---- Test program --------------------------------------------------------
  integer id;
  integer m, f, c;
  logic [15:0] cmd;

  initial begin
    reg_we = 0; reg_addr = 0; reg_wdata = 0;
    id = 0;
    repeat (6) @(posedge clk);
    rst <= 0;
    repeat (2) @(posedge clk);

    // ===== Core matrix: 16 modes x {noflip,xflip} x 5 clip classes =========
    // Geometry: w=13 (odd, non-multiple-of-4), h=5, rb=7 (odd -> &~3 rounding
    // live), source byte 0x800 (bit offset 0x02004000), pal=0x12, col=0x34.
    for (m = 0; m < 16; m = m + 1) begin
      for (f = 0; f < 2; f = f + 1) begin
        cmd = s16(m) | (f ? 16'h0010 : 16'h0000);
        // clip: none
        run_case(id, cmd, s16(7), 16'h4000, 16'h0200, s16(100), s16(50),  s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
        // clip: left  (noflip: xpos<0 branch; xflip: width=xpos branch)
        run_case(id, cmd, s16(7), 16'h4000, 16'h0200, s16(-6),  s16(50),  s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
        // clip: right (noflip: 512-xpos branch; xflip: xpos>=512 branch)
        run_case(id, cmd, s16(7), 16'h4000, 16'h0200, s16(505), s16(50),  s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
        // clip: top   (ypos<0 branch; source NOT advanced — MAME dead store)
        run_case(id, cmd, s16(7), 16'h4000, 16'h0200, s16(100), s16(-3),  s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
        // clip: bottom (512-ypos branch)
        run_case(id, cmd, s16(7), 16'h4000, 16'h0200, s16(100), s16(509), s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
      end
    end

    // ===== Targeted edge cases =============================================
    // E1/E2: zero width / zero height -> 0 writes, IRQ still fires
    run_case(id, 16'h0003, s16(0), 16'h4000, 16'h0200, s16(10), s16(10), s16(0),  s16(5), 16'h0012, 16'h0034); id = id + 1;
    run_case(id, 16'h0003, s16(0), 16'h4000, 16'h0200, s16(10), s16(10), s16(13), s16(0), 16'h0012, 16'h0034); id = id + 1;
    // E3-E8: fully clipped in each direction (width/height go <=0)
    run_case(id, 16'h0003, s16(0), 16'h4000, 16'h0200, s16(-50), s16(10),  s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
    run_case(id, 16'h0003, s16(0), 16'h4000, 16'h0200, s16(600), s16(10),  s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
    run_case(id, 16'h0003, s16(0), 16'h4000, 16'h0200, s16(512), s16(10),  s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
    run_case(id, 16'h0013, s16(0), 16'h4000, 16'h0200, s16(-20), s16(10),  s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
    run_case(id, 16'h0003, s16(0), 16'h4000, 16'h0200, s16(10),  s16(-10), s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
    run_case(id, 16'h0003, s16(0), 16'h4000, 16'h0200, s16(10),  s16(520), s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
    // E9: overrun boundary crossed MID-blit (rows 0-1 draw, rows 2-3 skipped).
    // byte base 0x05FFFFF0, rowbytes_adj=8 -> row bases xxF0,xxF8,0x06000000,+8.
    // Catches per-row-guard bugs (e.g. suppressing the last good row's writes).
    run_case(id, 16'h0003, s16(0), 16'hFF80, 16'h31FF, s16(10), s16(10), s16(8), s16(4), 16'h0012, 16'h0034); id = id + 1;
    // E10: fully overrun, read mode -> 0 writes
    run_case(id, 16'h0002, s16(0), 16'h0000, 16'h3200, s16(10), s16(10), s16(8), s16(3), 16'h0012, 16'h0034); id = id + 1;
    // E11: fully "overrun" but mode 0xF -> guard exempt (mode>=0xC), still draws
    run_case(id, 16'h000F, s16(0), 16'h0000, 16'h3200, s16(10), s16(10), s16(8), s16(3), 16'h0012, 16'h0034); id = id + 1;
    // E12: gfxoffset < 0x02000000 -> +0x02000000 normalize (:515)
    run_case(id, 16'h0003, s16(7), 16'h4000, 16'h0000, s16(100), s16(50), s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
    // E13: negative rowbytes (the games' y-flip idiom) — rows walk backwards
    run_case(id, 16'h0003, s16(-40), 16'h0000, 16'h0201, s16(20), s16(20), s16(8), s16(3), 16'h0012, 16'h0034); id = id + 1;
    // E14: COMMAND bit5 ("flip y") set — MAME never consumes it; must be a no-op
    run_case(id, 16'h0023, s16(7), 16'h4000, 16'h0200, s16(100), s16(50), s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
    // E15-E18: all-zero source stretch (byte 0x3000 = bit 0x02018000)
    run_case(id, 16'h0002, s16(7), 16'h8000, 16'h0201, s16(100), s16(50), s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
    run_case(id, 16'h0001, s16(7), 16'h8000, 16'h0201, s16(100), s16(50), s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
    run_case(id, 16'h0008, s16(7), 16'h8000, 16'h0201, s16(100), s16(50), s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
    run_case(id, 16'h0009, s16(7), 16'h8000, 16'h0201, s16(100), s16(50), s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
    // E19/E20: full 512-wide blits (noflip exact fit; xflip 511-width edge)
    run_case(id, 16'h0003, s16(0), 16'h4000, 16'h0200, s16(0), s16(100), s16(512), s16(6), 16'h0012, 16'h0034); id = id + 1;
    run_case(id, 16'h0013, s16(0), 16'h0000, 16'h0201, s16(0), s16(200), s16(512), s16(2), 16'h0012, 16'h0034); id = id + 1;
    // E21/E22: bottom band (rows 510/511 live in-game as the autoerase pattern)
    run_case(id, 16'h0003, s16(0), 16'h4000, 16'h0200, s16(100), s16(510), s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
    run_case(id, 16'h0003, s16(0), 16'h4000, 16'h0200, s16(100), s16(511), s16(13), s16(1), 16'h0012, 16'h0034); id = id + 1;
    // E23: xflip with xpos0 < width (width := xpos edge; column 0 never drawn)
    run_case(id, 16'h0013, s16(0), 16'h4000, 16'h0200, s16(0), s16(30), s16(13), s16(2), 16'h0012, 16'h0034); id = id + 1;
    // E24/E25: width=1, both directions
    run_case(id, 16'h0003, s16(0), 16'h4000, 16'h0200, s16(5), s16(40), s16(1), s16(5), 16'h0012, 16'h0034); id = id + 1;
    run_case(id, 16'h0013, s16(0), 16'h4000, 16'h0200, s16(5), s16(40), s16(1), s16(5), 16'h0012, 16'h0034); id = id + 1;
    // E26/E27: combined X+Y clip, both directions
    run_case(id, 16'h0003, s16(7), 16'h4000, 16'h0200, s16(-6),  s16(-3),  s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;
    run_case(id, 16'h0013, s16(7), 16'h4000, 16'h0200, s16(505), s16(509), s16(13), s16(5), 16'h0012, 16'h0034); id = id + 1;

    // ===== Summary ==========================================================
    if (errors == 0)
      $display("PASS: tb_yunit_dma_matrix — %0d cases, %0d golden writes verified (16 modes x flip x clip + %0d edges)",
               ncases, total_writes, ncases - 160);
    else
      $display("RESULT: %0d failing case(s) of %0d", errors, ncases);
    $finish;
  end

  // global timeout
  initial begin #80000000; $display("FAIL: global timeout"); $finish; end

endmodule

`default_nettype wire
