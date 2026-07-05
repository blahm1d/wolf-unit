// tb_sdram_full.sv — capstone: the full SDRAM controller stack (yunit_sdram_arb + sdram_phy)
// against the behavioral MT48LC16M16 chip. Confirms the arbiter's word port composes with
// the physical controller's req/ack contract (grant-held bubble + edge-accept) end-to-end.
`timescale 1ns/1ps
`default_nettype none
module tb_sdram_full;
  localparam int AW=25;
  localparam [AW-1:0] GFXW=25'h000000, ROMW=25'h0C0000, VRAMW=25'h0E0000;
  localparam [23:0]   GFXB=24'h180000;
  logic clk=0; always #5 clk=~clk;
  logic init=0;

  // arbiter channels
  logic [AW-1:0] vsd_addr=0; logic [15:0] vsd_din=0; logic [1:0] vsd_be=0; logic vsd_rd=0, vsd_wr=0; logic [15:0] vsd_dout; logic vsd_ack;
  logic cgfx_rd=0; logic [23:0] cgfx_addr=0; logic [7:0] cgfx_data; logic cgfx_ack;
  logic src_rd=0; logic [23:0] src_addr=0; logic [7:0] src_data; logic src_ack;
  logic iol_wr=0; logic [AW-1:0] iol_addr=0; logic [15:0] iol_din=0; logic iol_ack;
  // arbiter <-> phy word port
  logic [AW-1:0] w_addr; logic [15:0] w_din, w_dout; logic [1:0] w_be; logic w_rd, w_wr, w_ack;
  // phy <-> chip pins
  wire [15:0] DQ; logic [12:0] A; logic [1:0] BA; logic DQML, DQMH, nCS, nRAS, nCAS, nWE, CKE;

  yunit_sdram_arb #(.SD_AW(AW), .GFXW_BASE(GFXW), .ROMW_BASE(ROMW), .VRAMW_BASE(VRAMW), .GFX_BYTES(GFXB)) arb (
    .clk(clk), .rst(init),
    .vsd_addr(vsd_addr), .vsd_din(vsd_din), .vsd_be(vsd_be), .vsd_rd(vsd_rd), .vsd_wr(vsd_wr), .vsd_dout(vsd_dout), .vsd_ack(vsd_ack),
    .cgfx_rd(cgfx_rd), .cgfx_addr(cgfx_addr), .cgfx_data(cgfx_data), .cgfx_ack(cgfx_ack),
    .src_rd(src_rd), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .iol_wr(iol_wr), .iol_addr(iol_addr), .iol_din(iol_din), .iol_ack(iol_ack),
    .sd_addr(w_addr), .sd_din(w_din), .sd_be(w_be), .sd_rd(w_rd), .sd_wr(w_wr), .sd_dout(w_dout), .sd_ack(w_ack));

  sdram_phy #(.CAS(2), .RASCAS(3), .TRP(3), .TRFC(9), .REFRESH_IV(780)) phy (
    .clk(clk), .init(init), .addr(w_addr), .din(w_din), .be(w_be), .rd(w_rd), .wr(w_wr), .dout(w_dout), .ack(w_ack),
    .SDRAM_DQ(DQ), .SDRAM_A(A), .SDRAM_BA(BA), .SDRAM_DQML(DQML), .SDRAM_DQMH(DQMH),
    .SDRAM_nCS(nCS), .SDRAM_nRAS(nRAS), .SDRAM_nCAS(nCAS), .SDRAM_nWE(nWE), .SDRAM_CKE(CKE));
  sdram_chip #(.CAS(2)) chip (
    .DQ(DQ), .A(A), .BA(BA), .DQML(DQML), .DQMH(DQMH), .nCS(nCS), .nRAS(nRAS), .nCAS(nCAS), .nWE(nWE), .CKE(CKE), .clk(clk));

  int errs=0;
  task automatic iol_write(input [AW-1:0] wa, input [15:0] d);
    @(posedge clk); iol_addr<=wa; iol_din<=d; iol_wr<=1'b1;
    @(posedge clk); iol_wr<=1'b0; while(!iol_ack) @(posedge clk); @(posedge clk);
  endtask
  task automatic vsd_write(input [AW-1:0] wa, input [15:0] d);
    @(posedge clk); vsd_addr<=wa; vsd_din<=d; vsd_be<=2'b11; vsd_wr<=1'b1;
    @(posedge clk); vsd_wr<=1'b0; while(!vsd_ack) @(posedge clk); @(posedge clk);
  endtask
  task automatic vsd_read(input [AW-1:0] wa, output [15:0] q);
    @(posedge clk); vsd_addr<=wa; vsd_rd<=1'b1;
    @(posedge clk); vsd_rd<=1'b0; while(!vsd_ack) @(posedge clk); q=vsd_dout; @(posedge clk);
  endtask
  task automatic cgfx_read(input [23:0] ba, output [7:0] q);
    @(posedge clk); cgfx_addr<=ba; cgfx_rd<=1'b1;
    @(posedge clk); cgfx_rd<=1'b0; while(!cgfx_ack) @(posedge clk); q=cgfx_data; @(posedge clk);
  endtask
  task automatic chk8(input [7:0] g, input [7:0] e, input string n);
    if (g===e) $display("PASS %-12s = %02x", n, g); else begin $display("FAIL %-12s got=%02x exp=%02x", n, g, e); errs++; end endtask
  task automatic chk16(input [15:0] g, input [15:0] e, input string n);
    if (g===e) $display("PASS %-12s = %04x", n, g); else begin $display("FAIL %-12s got=%04x exp=%04x", n, g, e); errs++; end endtask

  logic [7:0] b; logic [15:0] w;
  initial begin
    repeat(2) @(posedge clk); init<=1'b1; @(posedge clk); init<=1'b0;
    repeat(21000) @(posedge clk);                    // wait for phy init
    // ioctl-load gfx word 5 = 0xABCD, then CPU gfx byte reads via the arbiter through the phy+chip
    iol_write(GFXW+5, 16'hABCD);
    cgfx_read(24'd10, b); chk8(b, 8'hCD, "cgfx_lo");
    cgfx_read(24'd11, b); chk8(b, 8'hAB, "cgfx_hi");
    // VRAM word r/w (mapped @VRAMW) all the way through the stack
    vsd_write(25'd100, 16'hBEEF); vsd_read(25'd100, w); chk16(w, 16'hBEEF, "vsd_rw");
    vsd_write(25'd101, 16'h5A5A); vsd_read(25'd101, w); chk16(w, 16'h5A5A, "vsd_rw2");

    if (errs==0) $display("== tb_sdram_full PASS (arb + phy + MT48LC16M16 end-to-end)");
    else         $display("== tb_sdram_full FAIL (%0d)", errs);
    $finish;
  end
  initial begin #4000000; $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
