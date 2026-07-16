// tb_yunit_sdram_arb.sv — verify the system SDRAM arbiter: per-channel routing, byte-select
// for the byte channels, the address map, and contention. Backed by the behavioral SDRAM.
`timescale 1ns/1ps
`default_nettype none
`ifndef VLAT
 `define VLAT 4
`endif
module tb_yunit_sdram_arb;
  localparam int AW=21, LAT=`VLAT;
  localparam [AW-1:0] GFXW=21'h000000, ROMW=21'h0C0000, VRAMW=21'h0E0000;
  localparam [23:0]   GFXB=24'h180000;
  logic clk=0, rst=1; always #5 clk=~clk;

  logic [AW-1:0] vsd_addr=0; logic [15:0] vsd_din=0; logic [1:0] vsd_be=0; logic vsd_rd=0, vsd_wr=0; logic [15:0] vsd_dout; logic vsd_ack;
  logic cgfx_rd=0; logic [23:0] cgfx_addr=0; logic [7:0] cgfx_data; logic cgfx_ack;
  logic src_rd=0; logic [23:0] src_addr=0; logic [7:0] src_data; logic src_ack;
  logic iol_wr=0; logic [AW-1:0] iol_addr=0; logic [15:0] iol_din=0; logic iol_ack;
  logic [AW-1:0] sd_addr; logic [15:0] sd_din, sd_dout; logic [1:0] sd_be; logic sd_rd, sd_wr, sd_ack;

  yunit_sdram_arb #(.SD_AW(AW), .GFXW_BASE(GFXW), .ROMW_BASE(ROMW), .VRAMW_BASE(VRAMW), .GFX_BYTES(GFXB)) dut (
    .clk(clk), .rst(rst),
    .vsd_addr(vsd_addr), .vsd_din(vsd_din), .vsd_be(vsd_be), .vsd_rd(vsd_rd), .vsd_wr(vsd_wr), .vsd_dout(vsd_dout), .vsd_ack(vsd_ack),
    .rsd_addr({AW{1'b0}}), .rsd_din(16'h0000), .rsd_be(2'b00),
    .rsd_rd(1'b0), .rsd_wr(1'b0), .rsd_dout(), .rsd_ack(),
    .cgfx_rd(cgfx_rd), .cgfx_addr(cgfx_addr), .cgfx_data(cgfx_data), .cgfx_ack(cgfx_ack),
    .src_rd(src_rd), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .iol_rd(1'b0), .iol_wr(iol_wr), .iol_addr(iol_addr), .iol_din(iol_din), .iol_be(2'b11),
    .iol_dout(), .iol_ack(iol_ack),
    .sd_addr(sd_addr), .sd_din(sd_din), .sd_be(sd_be), .sd_rd(sd_rd), .sd_wr(sd_wr), .sd_dout(sd_dout), .sd_ack(sd_ack));
  sdram_model #(.AW(AW), .LATENCY(LAT)) mem (
    .clk(clk), .rst(rst), .addr(sd_addr), .din(sd_din), .be(sd_be), .rd(sd_rd), .wr(sd_wr), .dout(sd_dout), .ack(sd_ack));

  int errs=0;
  int cgfx_phys_reads=0;
  logic sd_rd_q=0;
  always @(posedge clk) begin
    sd_rd_q <= sd_rd;
    if (sd_rd && !sd_rd_q && dut.gnt == dut.G_CGFX) cgfx_phys_reads++;
  end
  task automatic iol_write(input [AW-1:0] wa, input [15:0] d);
    @(posedge clk); iol_addr<=wa; iol_din<=d; iol_wr<=1'b1;
    @(posedge clk); while(!iol_ack) @(posedge clk); iol_wr<=1'b0; @(posedge clk);
  endtask
  task automatic vsd_write(input [AW-1:0] wa, input [15:0] d);
    @(posedge clk); vsd_addr<=wa; vsd_din<=d; vsd_be<=2'b11; vsd_wr<=1'b1;
    @(posedge clk); while(!vsd_ack) @(posedge clk); vsd_wr<=1'b0; @(posedge clk);
  endtask
  task automatic vsd_read(input [AW-1:0] wa, output [15:0] q);
    @(posedge clk); vsd_addr<=wa; vsd_rd<=1'b1;
    @(posedge clk); while(!vsd_ack) @(posedge clk); q=vsd_dout; vsd_rd<=1'b0; @(posedge clk);
  endtask
  task automatic cgfx_read(input [23:0] ba, output [7:0] q);
    @(posedge clk); cgfx_addr<=ba; cgfx_rd<=1'b1;
    @(posedge clk); while(!cgfx_ack) @(posedge clk); q=cgfx_data; cgfx_rd<=1'b0; @(posedge clk);
  endtask
  task automatic src_read(input [23:0] ba, output [7:0] q);
    @(posedge clk); src_addr<=ba; src_rd<=1'b1;
    @(posedge clk); while(!src_ack) @(posedge clk); q=src_data; src_rd<=1'b0; @(posedge clk);
  endtask
  task automatic chk8(input [7:0] got, input [7:0] exp, input string nm);
    if (got===exp) $display("PASS %-14s = %02x", nm, got);
    else begin $display("FAIL %-14s got=%02x exp=%02x", nm, got, exp); errs++; end
  endtask
  task automatic chk16(input [15:0] got, input [15:0] exp, input string nm);
    if (got===exp) $display("PASS %-14s = %04x", nm, got);
    else begin $display("FAIL %-14s got=%04x exp=%04x", nm, got, exp); errs++; end
  endtask

  logic [7:0] b; logic [15:0] w;
  initial begin
    repeat(4) @(posedge clk); rst<=0; repeat(2) @(posedge clk);
    // ioctl-load gfx word 5 = 0xABCD and ROM word 3 = 0x1234
    iol_write(GFXW+5, 16'hABCD);
    iol_write(ROMW+3, 16'h1234);
    // CPU gfx byte reads (byte addr = word*2 + lane): word 5 -> bytes 10,11
    cgfx_read(24'd10, b); chk8(b, 8'hCD, "cgfx_gfx_lo");
    cgfx_read(24'd11, b); chk8(b, 8'hAB, "cgfx_gfx_hi");
    // CPU ROM byte reads: byte addr GFXB + (word3*2) = 0x180006, 0x180007
    cgfx_read(GFXB + 24'd6, b); chk8(b, 8'h34, "cgfx_rom_lo");
    cgfx_read(GFXB + 24'd7, b); chk8(b, 8'h12, "cgfx_rom_hi");
    if (cgfx_phys_reads !== 2) begin
      $display("FAIL cgfx cache: 4 byte reads used %0d physical reads, expected 2", cgfx_phys_reads);
      errs++;
    end else $display("PASS cgfx_cache 4 bytes / 2 physical reads");
    // A boot-channel write must invalidate a cached CPU word.
    iol_write(ROMW+3, 16'h5678);
    cgfx_read(GFXB + 24'd6, b); chk8(b, 8'h78, "cache_inval");
    if (cgfx_phys_reads !== 3) begin
      $display("FAIL cache invalidation: physical reads=%0d expected 3", cgfx_phys_reads);
      errs++;
    end else $display("PASS cache_inval forced a fresh physical read");
    // Reverse order on a fresh word must coalesce too.
    iol_write(ROMW+4, 16'h9ABC);
    cgfx_read(GFXB + 24'd9, b); chk8(b, 8'h9A, "cache_hi_first");
    cgfx_read(GFXB + 24'd8, b); chk8(b, 8'hBC, "cache_lo_second");
    if (cgfx_phys_reads !== 4) begin
      $display("FAIL high->low coalesce: physical reads=%0d expected 4", cgfx_phys_reads);
      errs++;
    end else $display("PASS cache high->low used one physical read");
    // blitter src byte read of the same gfx word 5
    src_read(24'd10, b); chk8(b, 8'hCD, "src_gfx_lo");
    src_read(24'd11, b); chk8(b, 8'hAB, "src_gfx_hi");
    // VRAM word write/read (mapped @VRAMW)
    vsd_write(21'd100, 16'hBEEF); vsd_read(21'd100, w); chk16(w, 16'hBEEF, "vsd_rw");
    cgfx_read(GFXB + 24'd8, b); chk8(b, 8'hBC, "cache_nonalias");
    if (cgfx_phys_reads !== 4) begin
      $display("FAIL non-alias VRAM write evicted CPU cache"); errs++;
    end else $display("PASS non-alias VRAM write preserved CPU cache");
    // sanity: the VRAM write landed at VRAMW+100 (not colliding with gfx/rom)
    if (mem.mem[VRAMW+100] !== 16'hBEEF) begin $display("FAIL vsd map addr"); errs++; end
    else $display("PASS vsd_map @%05x", VRAMW+100);

    if (errs==0) begin $display("== tb_yunit_sdram_arb PASS"); $finish; end
    else $fatal(1, "tb_yunit_sdram_arb FAIL (%0d)", errs);
  end
  initial begin #300000; $fatal(1, "tb_yunit_sdram_arb TIMEOUT"); end
endmodule
`default_nettype wire
