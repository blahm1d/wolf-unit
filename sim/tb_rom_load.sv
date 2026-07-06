// tb_rom_load.sv — verifies the program-ROM byte-interleave load path: the emu writes
// each 34010 word @ROMW+j as two byte-masked SDRAM writes — u105[j] to the LOW lane
// (be=01) and u89[j] to the HIGH lane (be=10). This drives the arbiter's iol channel
// exactly that way (low byte then high byte of each golden word) through the real phy
// + behavioral MT48LC16M16, then checks the reconstructed words == smashtv_maindata.hex.
// Proves byte-masked iol writes compose correctly (the crux of the on-chip interleave).
`timescale 1ns/1ps
`default_nettype none
module tb_rom_load;
  logic clk=0; always #5 clk=~clk;
  logic rst=1;
  localparam [24:0] ROMW_BASE = 25'h0C0000;
  localparam int    NW        = 512;          // words to check (fast; mechanism is uniform)

  logic [24:0] sd_addr; logic [15:0] sd_din, sd_dout; logic [1:0] sd_be;
  logic sd_rd, sd_wr, sd_ack, sd_ready;
  wire [15:0] DQ; logic [12:0] A; logic [1:0] BA; logic DQML,DQMH,nCS,nRAS,nCAS,nWE,CKE;

  // iol channel driven by this tb; others idle
  logic iol_wr, iol_ack; logic [24:0] iol_addr; logic [15:0] iol_din; logic [1:0] iol_be;

  yunit_sdram_arb #(.SD_AW(25)) u_arb (
    .clk(clk), .rst(rst),
    .vsd_addr(25'd0), .vsd_din(16'd0), .vsd_be(2'b00), .vsd_rd(1'b0), .vsd_wr(1'b0), .vsd_dout(), .vsd_ack(),
    .cgfx_rd(1'b0), .cgfx_addr(24'd0), .cgfx_data(), .cgfx_ack(),
    .src_rd(1'b0), .src_addr(24'd0), .src_data(), .src_ack(),
    .iol_wr(iol_wr), .iol_addr(iol_addr), .iol_din(iol_din), .iol_be(iol_be), .iol_ack(iol_ack),
    .unp_rd(1'b0), .unp_wr(1'b0), .unp_addr(25'd0), .unp_din(16'd0), .unp_dout(), .unp_ack(),
    .sd_addr(sd_addr), .sd_din(sd_din), .sd_be(sd_be), .sd_rd(sd_rd), .sd_wr(sd_wr),
    .sd_dout(sd_dout), .sd_ack(sd_ack));

  logic rst_q, sd_init;
  always_ff @(posedge clk) begin rst_q <= rst; sd_init <= (rst_q & ~rst); end
  sdram_phy #(.CAS(2), .RASCAS(3), .TRP(3), .TRFC(9), .REFRESH_IV(780)) u_phy (
    .clk(clk), .init(sd_init), .addr(sd_addr), .din(sd_din), .be(sd_be), .rd(sd_rd), .wr(sd_wr),
    .dout(sd_dout), .ack(sd_ack), .ready(sd_ready),
    .SDRAM_DQ(DQ), .SDRAM_A(A), .SDRAM_BA(BA), .SDRAM_DQML(DQML), .SDRAM_DQMH(DQMH),
    .SDRAM_nCS(nCS), .SDRAM_nRAS(nRAS), .SDRAM_nCAS(nCAS), .SDRAM_nWE(nWE), .SDRAM_CKE(CKE));
  sdram_chip #(.CAS(2)) chip (
    .DQ(DQ), .A(A), .BA(BA), .DQML(DQML), .DQMH(DQMH),
    .nCS(nCS), .nRAS(nRAS), .nCAS(nCAS), .nWE(nWE), .CKE(CKE), .clk(clk));

  logic [15:0] golden [0:(1<<20)-1];
  initial begin for (int i=0;i<(1<<20);i++) golden[i]=16'hxxxx; $readmemh("build/smashtv_maindata.hex", golden); end

  // drive one iol write (grant-held: assert until ack, then a bubble)
  task automatic iol_write(input [24:0] a, input [15:0] d, input [1:0] be);
    begin
      iol_addr<=a; iol_din<=d; iol_be<=be; iol_wr<=1'b1;
      do @(posedge clk); while (!iol_ack);
      iol_wr<=1'b0; @(posedge clk); @(posedge clk);   // release + bubble
    end
  endtask

  int errs=0;
  initial begin
    iol_wr=0; iol_addr=0; iol_din=0; iol_be=2'b11;
    repeat(8) @(posedge clk); rst<=0;
    @(posedge sd_ready); repeat(4) @(posedge clk);
    // emulate the emu: for each word, LOW-lane write (u105) then HIGH-lane write (u89)
    for (int j=0;j<NW;j++) begin
      iol_write(ROMW_BASE + j[24:0], {8'h00, golden[j][7:0]},  2'b01);   // u105 -> low
      iol_write(ROMW_BASE + j[24:0], {golden[j][15:8], 8'h00}, 2'b10);   // u89  -> high
    end
    repeat(4) @(posedge clk);
    for (int j=0;j<NW;j++) begin
      if (chip.mem[ROMW_BASE + j[24:0]] !== golden[j]) begin
        if (errs<12) $display("  MISMATCH word %0d: got %04x exp %04x", j, chip.mem[ROMW_BASE+j[24:0]], golden[j]);
        errs++;
      end
    end
    $display("== tb_rom_load: checked=%0d words, errs=%0d", NW, errs);
    if (errs==0) $display("== ROM LOAD PASS (byte-masked iol writes reconstruct maindata words)");
    else         $display("== ROM LOAD FAIL (%0d mismatches)", errs);
    $finish;
  end
  initial begin #(64'd200000000); $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
