// A write-free stretch inside a transparent blit must not publish the page.
// wolf_dma remains busy while the VRAM write queue is completely idle here.
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_video_blit_guard;
  import wolf_pkg::*;

  localparam int HA=16, HF=1, HS=1, HB=1;
  localparam int VA=4, VF=256, VS=1, VB=4;

  logic clk=0, rst=1;
  always #5 clk=~clk;

  logic reg_we=0;
  logic [3:0] reg_addr='0;
  logic [15:0] reg_wdata='0;
  wire [15:0] reg_rdata;
  wire src_req;
  wire [31:0] src_addr;
  wire fb_we;
  wire [FB_ADDR_W-1:0] fb_addr;
  wire [15:0] fb_wdata;
  wire dma_busy, blit_irq;
  wire [15:0] dma_palette;

  // Mode 2 copies nonzero pixels and skips zero pixels. An all-zero source
  // keeps DMA active for the whole rectangle while producing no VRAM writes.
  wolf_dma u_dma (
    .clk(clk), .rst(rst),
    .reg_we(reg_we), .reg_addr(reg_addr), .reg_wdata(reg_wdata), .reg_rdata(reg_rdata),
    .src_req(src_req), .src_addr(src_addr), .src_data(8'h00), .src_ack(src_req),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(1'b1),
    .wr_busy(1'b0), .busy(dma_busy), .blit_irq(blit_irq), .dma_palette(dma_palette)
  );

  logic raster_vblank_start=0;
  logic [FB_ADDR_W-1:0] disp_row0='0;
  wire [14:0] pal_raddr;
  wire scan_req;
  wire [18:0] scan_addr;
  wire [7:0] r,g,b;
  wire hs,vs,hb,vb,de,virq;

  wolf_video_top #(
    .H_ACT(HA), .H_FP(HF), .H_SYNC(HS), .H_BP(HB),
    .V_ACT(VA), .V_FP(VF), .V_SYNC(VS), .V_BP(VB),
    .COL_TAP(0), .NCOL(HA), .FLIP_SETTLE_CYCLES(4),
    .FLIP_PREFETCH_LINES(2), .USE_TMS_RASTER_SYNC(1)
  ) dut (
    .clk(clk), .rst(rst), .ce_pix(1'b1),
    .raster_vblank_start(raster_vblank_start), .disp_row0(disp_row0),
    .wr_busy(1'b0), .blit_busy(dma_busy),
    .pal_raddr(pal_raddr), .pal_rdata(16'h0000),
    .scan_req(scan_req), .scan_addr(scan_addr),
    .scan_data(16'h0000), .scan_ack(scan_req),
    .vid_r(r), .vid_g(g), .vid_b(b), .hsync(hs), .vsync(vs),
    .hblank(hb), .vblank(vb), .de(de), .vblank_irq(virq)
  );

  task automatic dma_write(input [3:0] a, input [15:0] d);
    begin
      @(negedge clk);
      reg_addr=a; reg_wdata=d; reg_we=1'b1;
      @(negedge clk);
      reg_we=1'b0;
    end
  endtask

  int errors=0;
  int fb_writes=0;
  always @(posedge clk) if (!rst && fb_we) fb_writes <= fb_writes + 1;
  always @(negedge clk) if (!rst && dma_busy && dut.active_row0 != '0) begin
    errors = errors + 1;
    $display("FAIL: page published while blitter still busy (active=%0d state=%0d)",
             dut.active_row0, u_dma.state);
  end

  initial begin
    repeat (5) @(posedge clk);
    rst=1'b0;

    // Program both clip banks, then a 64x8 transparent mode-2 rectangle.
    dma_write(4'hf,16'h0000); dma_write(4'hc,16'h0000); dma_write(4'hd,16'h03ff);
    dma_write(4'hf,16'h0020); dma_write(4'hc,16'h0000); dma_write(4'hd,16'h01ff);
    dma_write(4'h2,16'h0000); dma_write(4'h3,16'h0000);
    dma_write(4'h4,16'h0000); dma_write(4'h5,16'h0000);
    dma_write(4'h6,16'd64);   dma_write(4'h7,16'd8);
    dma_write(4'h8,16'h0000); dma_write(4'h9,16'h0000);
    dma_write(4'ha,16'h0000); dma_write(4'hb,16'h0000);
    dma_write(4'h0,16'h0000); dma_write(4'h1,16'h8002);

    wait (dma_busy);
    @(negedge clk);
    disp_row0=FB_ADDR_W'(256);
    raster_vblank_start=1'b1;
    @(negedge clk);
    raster_vblank_start=1'b0;

    wait (!dma_busy);
    if (dut.active_row0 != '0) begin
      errors = errors + 1;
      $display("FAIL: page changed before the DMA completion edge");
    end
    if (fb_writes != 0) begin
      errors = errors + 1;
      $display("FAIL: transparent discriminator unexpectedly wrote %0d pixels", fb_writes);
    end

    wait (dut.active_row0 == FB_ADDR_W'(256));
    if (errors != 0) begin
      $display("RESULT: FAIL -- %0d blit-publication error(s)", errors);
      $finish_and_return(1);
    end
    $display("RESULT: PASS -- page publication waited for transparent blit completion");
    $finish;
  end

  initial begin
    #200000;
    $display("RESULT: FAIL -- timeout dma_busy=%b active=%0d armed=%b wait=%b",
             dma_busy, dut.active_row0, dut.u_video.flip_armed, dut.u_video.flip_wait_drain);
    $finish_and_return(1);
  end
endmodule
`default_nettype wire
