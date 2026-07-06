// tb_gfx_unpack.sv — golden test for the boot-time gfx planar->flat unpacker.
// Preloads the SDRAM scratch region with the RAW gfx planes (smashtv_gfx_planes.hex),
// runs yunit_gfx_unpack through the real arbiter + phy + behavioral MT48LC16M16, then
// checks the flat gfx it wrote (@GFXW_BASE) is BYTE-IDENTICAL to smashtv_gfx.hex (the
// golden output of make_gfx_hex.py / MAME init_gfxrom). A small PLANE_WORDS keeps the
// sim fast; the loop is uniform so a prefix match proves the pixel math + addressing.
`timescale 1ns/1ps
`default_nettype none
module tb_gfx_unpack;
  logic clk=0; always #5 clk=~clk;               // 100 MHz
  logic rst=1;

  // scaled-down pass: 0x400 plane-words = 0x1000 flat words = 0x2000 pixels verified
  localparam [24:0] SCRATCH_WBASE = 25'h120000;
  localparam [24:0] GFXW_BASE     = 25'h000000;
  localparam [23:0] PLANE_WORDS    = 24'h000400;

  // ---- arbiter <-> phy <-> chip ----------------------------------------------
  logic [24:0] sd_addr; logic [15:0] sd_din, sd_dout; logic [1:0] sd_be;
  logic sd_rd, sd_wr, sd_ack, sd_ready;
  wire [15:0] DQ; logic [12:0] A; logic [1:0] BA; logic DQML,DQMH,nCS,nRAS,nCAS,nWE,CKE;

  // unpack channel
  logic unp_rd, unp_wr, unp_ack; logic [24:0] unp_addr; logic [15:0] unp_din, unp_dout;
  logic unp_start, unp_busy, unp_done;

  yunit_sdram_arb #(.SD_AW(25)) u_arb (
    .clk(clk), .rst(rst),
    .vsd_addr(25'd0), .vsd_din(16'd0), .vsd_be(2'b00), .vsd_rd(1'b0), .vsd_wr(1'b0),
    .vsd_dout(), .vsd_ack(),
    .cgfx_rd(1'b0), .cgfx_addr(24'd0), .cgfx_data(), .cgfx_ack(),
    .src_rd(1'b0), .src_addr(24'd0), .src_data(), .src_ack(),
    .iol_wr(1'b0), .iol_addr(25'd0), .iol_din(16'd0), .iol_be(2'b11), .iol_ack(),
    .unp_rd(unp_rd), .unp_wr(unp_wr), .unp_addr(unp_addr), .unp_din(unp_din),
    .unp_dout(unp_dout), .unp_ack(unp_ack),
    .sd_addr(sd_addr), .sd_din(sd_din), .sd_be(sd_be), .sd_rd(sd_rd), .sd_wr(sd_wr),
    .sd_dout(sd_dout), .sd_ack(sd_ack));

  logic rst_q, sd_init;
  always_ff @(posedge clk) begin rst_q <= rst; sd_init <= (rst_q & ~rst); end

  sdram_phy #(.CAS(2), .RASCAS(3), .TRP(3), .TRFC(9), .REFRESH_IV(780)) u_phy (
    .clk(clk), .init(sd_init),
    .addr(sd_addr), .din(sd_din), .be(sd_be), .rd(sd_rd), .wr(sd_wr), .dout(sd_dout), .ack(sd_ack),
    .ready(sd_ready),
    .SDRAM_DQ(DQ), .SDRAM_A(A), .SDRAM_BA(BA), .SDRAM_DQML(DQML), .SDRAM_DQMH(DQMH),
    .SDRAM_nCS(nCS), .SDRAM_nRAS(nRAS), .SDRAM_nCAS(nCAS), .SDRAM_nWE(nWE), .SDRAM_CKE(CKE));

  sdram_chip #(.CAS(2)) chip (
    .DQ(DQ), .A(A), .BA(BA), .DQML(DQML), .DQMH(DQMH),
    .nCS(nCS), .nRAS(nRAS), .nCAS(nCAS), .nWE(nWE), .CKE(CKE), .clk(clk));

  yunit_gfx_unpack #(
    .SD_AW(25), .SCRATCH_WBASE(SCRATCH_WBASE), .GFXW_BASE(GFXW_BASE), .PLANE_WORDS(PLANE_WORDS)
  ) u_unp (
    .clk(clk), .rst(rst), .start(unp_start), .busy(unp_busy), .done(unp_done),
    .unp_rd(unp_rd), .unp_wr(unp_wr), .unp_addr(unp_addr), .unp_din(unp_din),
    .unp_dout(unp_dout), .unp_ack(unp_ack));

  // ---- preload scratch with raw planes; load golden flat gfx for compare -------
  localparam int NPB = 32'h120000;              // full planes byte stream
  localparam int NGB = 32'h180000;              // full golden gfx bytes
  logic [7:0] pb [0:NPB-1];
  logic [7:0] gb [0:NGB-1];
  initial begin
    for (int i=0;i<NPB;i++) pb[i]=8'h00;
    $readmemh("build/smashtv_gfx_planes.hex", pb);
    $readmemh("build/smashtv_gfx.hex", gb);
    // plane0 @ SCRATCH, plane1 @ +PLANE_WORDS, plane2 @ +2*PLANE_WORDS (byte-packed words)
    for (int w=0; w<PLANE_WORDS; w++) begin
      chip.mem[SCRATCH_WBASE                 + w] = {pb[         2*w+1], pb[         2*w]};
      chip.mem[SCRATCH_WBASE +   PLANE_WORDS + w] = {pb['h60000 + 2*w+1], pb['h60000 + 2*w]};
      chip.mem[SCRATCH_WBASE + 2*PLANE_WORDS + w] = {pb['hC0000 + 2*w+1], pb['hC0000 + 2*w]};
    end
    $display("[tb_gfx_unpack] preloaded %0d plane-words x3 @0x%06x", PLANE_WORDS, SCRATCH_WBASE);
  end

  int errs=0; int checked=0;
  initial begin
    unp_start = 0;
    repeat(8) @(posedge clk); rst<=0;
    // wait for SDRAM init
    @(posedge sd_ready); repeat(4) @(posedge clk);
    unp_start<=1; @(posedge clk); unp_start<=0;
    // run to completion (bounded)
    fork
      begin @(posedge unp_done); end
      begin repeat(4_000_000) @(posedge clk); $display("== TIMEOUT waiting for unp_done"); $finish; end
    join_any
    repeat(4) @(posedge clk);
    // compare flat gfx words [0, 4*PLANE_WORDS) vs golden {gb[2i+1],gb[2i]}
    for (int i=0; i<4*PLANE_WORDS; i++) begin
      logic [15:0] got, exp;
      got = chip.mem[GFXW_BASE + i];
      exp = {gb[2*i+1], gb[2*i]};
      checked++;
      if (got !== exp) begin
        if (errs < 12) $display("  MISMATCH word %0d (pix %0d/%0d): got %04x exp %04x", i, 2*i, 2*i+1, got, exp);
        errs++;
      end
    end
    $display("== tb_gfx_unpack: checked=%0d words, errs=%0d", checked, errs);
    if (errs==0) $display("== GFX UNPACK PASS (flat gfx byte-identical to make_gfx_hex golden)");
    else         $display("== GFX UNPACK FAIL (%0d mismatches)", errs);
    $finish;
  end
endmodule
`default_nettype wire
