// Gate the complete Wolf scanout seam with the display based on VRAM page 256.
// A static FIRST_ROW=0 line prefetcher serves stale page-0 rows while page 256
// is already visible, so this test fails even though wolf_video's DPYSTRT unit
// test passes in isolation.
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_video_pageflip_seam;
  import wolf_pkg::*;

  localparam int HA=16, HF=2, HS=2, HB=40;
  localparam int VA=4,  VF=3, VS=1, VB=0;
  localparam int NENT=260*512;

  logic clk=0, rst=1;
  always #5 clk=~clk;

  logic [2:0] cediv=0;
  logic ce;
  always_ff @(posedge clk) cediv <= cediv + 1'b1;
  assign ce = (cediv == 0);

  logic [FB_ADDR_W-1:0] base = FB_ADDR_W'(256);
  logic [15:0] vram_arr [0:NENT-1];
  initial begin
    for (int e=0; e<NENT; e++) begin
      if ((e >> 9) >= 256)
        vram_arr[e] = 16'((15'h4100 ^ e) & 15'h7fff);
      else
        vram_arr[e] = 16'((15'h0200 ^ e) & 15'h7fff);
    end
  end

  function automatic [15:0] palf(input [14:0] idx);
    palf = {1'b0, (idx ^ 15'h2d5a)};
  endfunction

  // Reference: direct, one-ce-pixel-latency VRAM.
  logic [FB_ADDR_W-1:0] d_raddr;
  logic [15:0] d_rdata;
  logic [14:0] d_paddr;
  logic [15:0] d_pdata;
  logic [7:0] d_r, d_g, d_b;
  logic d_de, d_hs, d_vs, d_hb, d_vb, d_vi;
  always_ff @(posedge clk) if (ce) begin
    d_rdata <= (d_raddr < NENT) ? vram_arr[d_raddr] : 16'h0000;
    d_pdata <= palf(d_paddr);
  end

  wolf_video #(
    .H_ACT(HA), .H_FP(HF), .H_SYNC(HS), .H_BP(HB),
    .V_ACT(VA), .V_FP(VF), .V_SYNC(VS), .V_BP(VB), .FLIP_SETTLE_CYCLES(8)
  ) u_ref (
    .clk(clk), .rst(rst), .ce_pix(ce), .disp_row0(base), .wr_busy(1'b0),
    .vram_raddr(d_raddr), .vram_rdata(d_rdata),
    .pal_raddr(d_paddr), .pal_rdata(d_pdata),
    .vid_r(d_r), .vid_g(d_g), .vid_b(d_b),
    .hsync(d_hs), .vsync(d_vs), .hblank(d_hb), .vblank(d_vb), .de(d_de),
    .vblank_irq(d_vi)
  );

  // DUT: the same raster through yunit_scanline and the request/ack memory seam.
  logic [14:0] s_paddr;
  logic [15:0] s_pdata;
  logic sc_req;
  logic [18:0] sc_addr;
  logic [15:0] sc_data;
  logic sc_ack;
  logic [7:0] s_r, s_g, s_b;
  logic s_de, s_hs, s_vs, s_hb, s_vb, s_vi;
  always_ff @(posedge clk) if (ce) s_pdata <= palf(s_paddr);

  wolf_video_top #(
    .H_ACT(HA), .H_FP(HF), .H_SYNC(HS), .H_BP(HB),
    .V_ACT(VA), .V_FP(VF), .V_SYNC(VS), .V_BP(VB), .NCOL(HA+56), .FLIP_SETTLE_CYCLES(8)
  ) u_dut (
    .clk(clk), .rst(rst), .ce_pix(ce), .disp_row0(base),
    .wr_busy(1'b0), .blit_busy(1'b0),
    .pal_raddr(s_paddr), .pal_rdata(s_pdata),
    .scan_req(sc_req), .scan_addr(sc_addr), .scan_data(sc_data), .scan_ack(sc_ack),
    .vid_r(s_r), .vid_g(s_g), .vid_b(s_b),
    .hsync(s_hs), .vsync(s_vs), .hblank(s_hb), .vblank(s_vb), .de(s_de),
    .vblank_irq(s_vi)
  );

  sdram_model #(.AW(19), .LATENCY(2)) u_vram (
    .clk(clk), .rst(rst), .addr(sc_addr), .din(16'h0000), .be(2'b00),
    .rd(sc_req), .wr(1'b0), .dout(sc_data), .ack(sc_ack)
  );

  int frame_count=0;
  logic s_vs_q=0;
  always_ff @(posedge clk) begin
    s_vs_q <= s_vs;
    if (s_vs_q && !s_vs) frame_count <= frame_count + 1;
  end

  int errors=0, checked=0;
  always_ff @(posedge clk) begin
    if (!rst && ce && d_de && s_de && frame_count>=3) begin
      checked <= checked + 1;
      if ({d_r,d_g,d_b} !== {s_r,s_g,s_b}) begin
        if (errors < 8)
          $display("FAIL frame=%0d vc=%0d hc=%0d ref=%02x%02x%02x dut=%02x%02x%02x scan_row=%0d",
                   frame_count, u_dut.u_video.vc, u_dut.u_video.hc,
                   d_r,d_g,d_b,s_r,s_g,s_b,u_dut.u_scan.disp_row);
        errors <= errors + 1;
      end
    end
  end

  initial begin
    repeat (3) @(posedge clk);
    rst <= 1'b0;
    @(posedge clk);
    for (int e=0; e<NENT; e++) u_vram.mem[e] = vram_arr[e];
    wait (frame_count >= 7);
    if (checked < 100) begin
      $display("RESULT: FAIL -- only %0d page-256 pixels checked", checked);
      $finish_and_return(1);
    end else if (errors != 0) begin
      $display("RESULT: FAIL -- page-256 scanout seam mismatched %0d/%0d pixels", errors, checked);
      $finish_and_return(1);
    end else begin
      $display("RESULT: PASS -- page-256 scanout seam matched %0d pixels", checked);
      $finish;
    end
  end

  initial begin
    #1000000;
    $display("RESULT: FAIL -- timeout");
    $finish_and_return(1);
  end
endmodule
`default_nettype wire
