// tb_wolf_vram_hirow.sv — discriminating gate for the 19-bit VRAM entry-address fix.
//
// THE BUG THIS GATES (cab gfx corruption, root-caused 2026-07-10): the Wolf fork doubled
// VRAM to 0x80000 entries (1024 rows) but inherited the STV donor's 18-bit fb_addr/
// scan_addr ports and entry math (stv_vram_ddr_top, vram_sdram_top, vram_sdram) — bit 18
// was silently pruned in synthesis, so every blit destined for rows >=512 aliased down
// 512 rows. MAME gospel: the attract issues ~1800 such blits per cycle (ystarthist.lua);
// all bit-exact gates before this one happened to run scenes confined below row 512.
//
// GATE: through the REAL stv_vram_ddr_top + faithful DDR3 model —
//   (1) fb-write distinctive data at entries in rows 512..1023 (bit 18 SET),
//   (2) fb-write different data at the aliased twins (entry - 0x40000, rows 0..511),
//   (3) verify BOTH survive independently in the model (4-entries/beat layout),
//   (4) scan-read a high row back through the scan port and compare.
// A truncating port folds (1) onto (2) -> named FAIL.
//
// MUTATE=1 (run_wolf_vram_hirow.sh) re-narrows fb_addr/scan_addr to [17:0] in a temp
// copy of stv_vram_ddr_top.sv — the exact shipped bug — and this TB MUST FAIL.

`timescale 1ns/1ps
`default_nettype none

module tb_wolf_vram_hirow;
  localparam int    VRAMW     = 32'h80000;
  localparam [28:0] VRAM_DDRB = 29'h6400000;

  logic clk = 0;  always #5 clk = ~clk;
  logic rst = 1, sdram_por = 1;

  logic        fb_we = 0;
  logic [18:0] fb_addr = '0;
  logic [15:0] fb_wdata = '0;
  wire         fb_ack;
  logic        scan_req = 0;
  logic [18:0] scan_addr = '0;
  wire  [15:0] scan_data;
  wire         scan_ack;
  wire  [31:0] rdata_nc;  wire done_nc, erase_busy_nc;

  wire [28:0] va_addr; wire [7:0] va_bc; wire va_rd, va_we;
  wire [63:0] va_din;  wire [7:0] va_be;
  wire        va_busy; wire [63:0] va_dout; wire va_drdy;
  stv_vram_ddr_top #(.VRAMW(VRAMW), .VRAM_DDR_BASE(VRAM_DDRB)) u_vram (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .req(1'b0), .we(1'b0), .widx(28'd0), .boff(4'd0), .sz(6'd0), .wd(32'd0),
    .videobank(1'b0), .dma_palette(16'd0), .rdata(rdata_nc), .done(done_nc),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack),
    .erase_start(1'b0), .erase_row0(9'd0), .erase_lines(10'd0), .erase_busy(erase_busy_nc),
    .scan_req(scan_req), .scan_addr(scan_addr), .scan_data(scan_data), .scan_ack(scan_ack),
    .ddram_addr(va_addr), .ddram_burstcnt(va_bc), .ddram_rd(va_rd), .ddram_we(va_we),
    .ddram_din(va_din), .ddram_be(va_be),
    .ddram_busy(va_busy), .ddram_dout(va_dout), .ddram_dout_ready(va_drdy));

  wire [31:0] derr;
  ddr3_avalon_model #(.BASE(VRAM_DDRB), .SW(22)) u_ddrm (
    .clk(clk), .rst(sdram_por), .addr(va_addr), .burstcnt(va_bc), .rd(va_rd), .we(va_we),
    .din(va_din), .be(va_be), .busy(va_busy), .dout(va_dout), .dout_ready(va_drdy),
    .cfg_busy(8'd2), .cfg_rlat(8'd3), .cfg_maxburst(8'd32), .cfg_gapevery(8'd7),
    .cfg_ignore_be(1'b1), .cfg_write_lat(8'd255), .err_count(derr));

  // fb write: raise on edge, hold until ack (the wolf_dma contract)
  task automatic fbw(input [18:0] a, input [15:0] d);
    begin
      @(posedge clk); fb_addr <= a; fb_wdata <= d; fb_we <= 1'b1;
      @(posedge clk);
      while (!fb_ack) @(posedge clk);
      fb_we <= 1'b0;
      @(posedge clk);
    end
  endtask
  task automatic scanr(input [18:0] a, output [15:0] d);
    begin
      @(posedge clk); scan_addr <= a; scan_req <= 1'b1;
      @(posedge clk);
      while (!scan_ack) @(posedge clk);
      d = scan_data;
      scan_req <= 1'b0;
      @(posedge clk);
    end
  endtask

  function automatic [15:0] pat_hi(input [18:0] e); pat_hi = {1'b1, e[14:0]}; endfunction
  function automatic [15:0] pat_lo(input [18:0] e); pat_lo = {1'b0, e[14:0]}; endfunction

  int errors = 0;
  logic [18:0] e_hi, e_lo;
  logic [15:0] got, exp;
  logic [15:0] beat_lane;
  initial begin
    repeat (5) @(posedge clk);
    sdram_por <= 0;
    repeat (50) @(posedge clk);
    rst <= 0;
    repeat (5) @(posedge clk);

    // rows 512..1023 sample: one entry per 64 rows + the exact gospel case sy=1015
    for (int r = 512; r < 1024; r += 64) begin
      e_hi = 19'((r * 512) + (r & 255));         // bit 18 set for r>=512
      e_lo = e_hi - 19'h40000;                   // the aliased twin (row r-512)
      fbw(e_hi, pat_hi(e_hi));
      fbw(e_lo, pat_lo(e_lo));                   // write the twin AFTER: truncation folds hi onto lo
    end
    fbw(19'(1015*512 + 190), pat_hi(19'(1015*512+190)));   // the captured gospel blit dest

    repeat (400) @(posedge clk);                 // drain posted writes

    // (a) model-level check: both entries hold their OWN data (4 entries/beat)
    for (int r = 512; r < 1024; r += 64) begin
      e_hi = 19'((r * 512) + (r & 255));
      e_lo = e_hi - 19'h40000;
      beat_lane = u_ddrm.mem[e_hi >> 2] >> ((e_hi & 2'b11) * 16);
      if (beat_lane !== pat_hi(e_hi)) begin
        $display("FAIL hi entry %05X (row %0d): got %04X exp %04X%s", e_hi, r, beat_lane, pat_hi(e_hi),
                 (beat_lane === pat_lo(e_lo)) ? "  [ALIASED: holds the low twin's data]" : "");
        errors++;
      end
      beat_lane = u_ddrm.mem[e_lo >> 2] >> ((e_lo & 2'b11) * 16);
      if (beat_lane !== pat_lo(e_lo)) begin
        $display("FAIL lo entry %05X (row %0d): got %04X exp %04X%s", e_lo, r-512, beat_lane, pat_lo(e_lo),
                 (beat_lane === pat_hi(e_hi)) ? "  [CLOBBERED by the high twin]" : "");
        errors++;
      end
    end

    // (b) scan-port readback of a high row (bit 18 must survive the scan path too)
    e_hi = 19'((512+128) * 512 + ((512+128) & 255));
    scanr(e_hi, got); exp = pat_hi(e_hi);
    if (got !== exp) begin
      $display("FAIL scan hi entry %05X: got %04X exp %04X", e_hi, got, exp);
      errors++;
    end

    if (derr != 0) begin $display("FAIL: ddr protocol errs=%0d", derr); errors++; end
    if (errors == 0) $display("PASS: tb_wolf_vram_hirow (rows 512-1023 land + twins independent + scan hi-row)");
    else             $display("RESULT: %0d error(s)", errors);
    $finish;
  end

  initial begin repeat (2_000_000) @(posedge clk); $display("RESULT: FAIL timeout"); $finish; end
endmodule
`default_nettype wire
