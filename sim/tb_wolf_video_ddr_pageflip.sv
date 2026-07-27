// Full Wolf display chain: DPYSTRT page commit -> line prefetch -> DDR row cache.
// Late page-B framebuffer writes remain posted across vblank; the emitted RGB must
// still match direct VRAM scanout without stale rows, mixed row chunks, or active flips.
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_video_ddr_pageflip;
  import wolf_pkg::*;

  localparam [28:0] DDRB = 29'h6400000;
  localparam int HA=16, HF=2, HS=2, HB=80;
  localparam int VA=4,  VF=3, VS=1, VB=0;

  logic clk=0, rst=1, sdram_por=1;
  always #5 clk=~clk;
  logic [2:0] cediv=0;
  logic ce;
  always_ff @(posedge clk) cediv <= cediv + 1'b1;
  assign ce = (cediv == 0);

  logic [FB_ADDR_W-1:0] target_row=0;
  logic fb_we=0;
  logic [18:0] fb_addr=0;
  logic [15:0] fb_wdata=0;
  logic fb_ack, wr_busy;

  logic scan_req;
  logic [18:0] scan_addr;
  logic [15:0] scan_data;
  logic scan_ack;
  logic [28:0] ddram_addr;
  logic [7:0] ddram_burstcnt, ddram_be;
  logic ddram_rd, ddram_we, ddram_busy, ddram_dout_ready;
  logic [63:0] ddram_din, ddram_dout;
  logic [31:0] model_errors;

  stv_vram_ddr_top #(.VRAM_DDR_BASE(DDRB)) u_vram (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .req(1'b0), .we(1'b0), .widx(28'd0), .boff(4'd0), .sz(6'd0), .wd(32'd0),
    .videobank(1'b0), .dma_palette(16'd0), .rdata(), .done(),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack),
    .wr_busy(wr_busy), .dbg_cst(),
    .erase_start(1'b0), .erase_row0(9'd0), .erase_lines(10'd0), .erase_busy(),
    .scan_req(scan_req), .scan_addr(scan_addr), .scan_data(scan_data), .scan_ack(scan_ack),
    .ddram_addr(ddram_addr), .ddram_burstcnt(ddram_burstcnt),
    .ddram_rd(ddram_rd), .ddram_we(ddram_we), .ddram_din(ddram_din), .ddram_be(ddram_be),
    .ddram_busy(ddram_busy), .ddram_dout(ddram_dout), .ddram_dout_ready(ddram_dout_ready)
  );

  ddr3_avalon_model #(.BASE(DDRB), .SW(18)) u_ddr (
    .clk(clk), .rst(sdram_por), .addr(ddram_addr), .burstcnt(ddram_burstcnt),
    .rd(ddram_rd), .we(ddram_we), .din(ddram_din), .be(ddram_be),
    .busy(ddram_busy), .dout(ddram_dout), .dout_ready(ddram_dout_ready),
    .cfg_busy(8'd2), .cfg_rlat(8'd8), .cfg_maxburst(8'd32), .cfg_gapevery(8'd7),
    .cfg_ignore_be(1'b1), .cfg_write_lat(8'd255), .err_count(model_errors)
  );

  function automatic [15:0] palf(input [14:0] idx);
    palf = {1'b0, (idx ^ 15'h35a6)};
  endfunction

  // DUT: full request/ack scanout path.
  logic [14:0] s_paddr;
  logic [15:0] s_pdata;
  logic [7:0] s_r,s_g,s_b;
  logic s_hs,s_vs,s_hb,s_vb,s_de,s_virq;
  always_ff @(posedge clk) if (ce) s_pdata <= palf(s_paddr);
  wolf_video_top #(
    .H_ACT(HA), .H_FP(HF), .H_SYNC(HS), .H_BP(HB),
    .V_ACT(VA), .V_FP(VF), .V_SYNC(VS), .V_BP(VB), .NCOL(HA+56),
    .FLIP_SETTLE_CYCLES(8), .FLIP_PREFETCH_LINES(1)
  ) u_dut (
    .clk(clk), .rst(rst), .ce_pix(ce), .disp_row0(target_row),
    .wr_busy(wr_busy), .blit_busy(1'b0),
    .pal_raddr(s_paddr), .pal_rdata(s_pdata),
    .scan_req(scan_req), .scan_addr(scan_addr), .scan_data(scan_data), .scan_ack(scan_ack),
    .vid_r(s_r), .vid_g(s_g), .vid_b(s_b),
    .hsync(s_hs), .vsync(s_vs), .hblank(s_hb), .vblank(s_vb), .de(s_de),
    .vblank_irq(s_virq)
  );

  // Reference: identical raster/page gate, direct one-ce read from the DDR model's landed data.
  logic [FB_ADDR_W-1:0] r_active, r_addr;
  logic [15:0] r_data;
  logic [14:0] r_paddr;
  logic [15:0] r_pdata;
  logic [7:0] r_r,r_g,r_b;
  logic r_hs,r_vs,r_hb,r_vb,r_de,r_virq;
  always_ff @(posedge clk) if (ce) begin
    case (r_addr[1:0])
      2'd0: r_data <= u_ddr.mem[r_addr[18:2]][15:0];
      2'd1: r_data <= u_ddr.mem[r_addr[18:2]][31:16];
      2'd2: r_data <= u_ddr.mem[r_addr[18:2]][47:32];
      default: r_data <= u_ddr.mem[r_addr[18:2]][63:48];
    endcase
    r_pdata <= palf(r_paddr);
  end
  wolf_video #(
    .H_ACT(HA), .H_FP(HF), .H_SYNC(HS), .H_BP(HB),
    .V_ACT(VA), .V_FP(VF), .V_SYNC(VS), .V_BP(VB),
    .FLIP_SETTLE_CYCLES(8), .FLIP_PREFETCH_LINES(1)
  ) u_ref (
    .clk(clk), .rst(rst), .ce_pix(ce), .disp_row0(target_row), .wr_busy(wr_busy),
    .active_row0(r_active), .vram_raddr(r_addr), .vram_rdata(r_data),
    .pal_raddr(r_paddr), .pal_rdata(r_pdata), .vid_r(r_r), .vid_g(r_g), .vid_b(r_b),
    .hsync(r_hs), .vsync(r_vs), .hblank(r_hb), .vblank(r_vb), .de(r_de),
    .vblank_irq(r_virq)
  );

  task automatic write_pixel(input [18:0] a, input [15:0] d);
    begin
      @(negedge clk); fb_addr=a; fb_wdata=d; fb_we=1'b1;
      while (!fb_ack) @(negedge clk);
      fb_we=1'b0;
      @(negedge clk);
    end
  endtask

  int frame_count=0;
  logic s_vs_q=0;
  always_ff @(posedge clk) begin
    s_vs_q <= s_vs;
    if (s_vs_q && !s_vs) frame_count <= frame_count + 1;
  end

  logic compare_en=0;
  int checked=0, errors=0;
  always_ff @(posedge clk) begin
    if (!rst && ce && compare_en && s_de && r_de) begin
      checked <= checked + 1;
      if ({s_r,s_g,s_b} !== {r_r,r_g,r_b}) begin
        if (errors < 8)
          $display("FAIL frame=%0d vc=%0d hc=%0d scan=%05x dut=%02x%02x%02x ref=%02x%02x%02x",
                   frame_count, u_dut.u_video.vc, u_dut.u_video.hc, scan_addr,
                   s_r,s_g,s_b,r_r,r_g,r_b);
        errors <= errors + 1;
      end
    end
  end

  integer row, beat;
  reg [15:0] p0, p1, p2, p3;
  initial begin
    repeat (3) @(posedge clk);
    // Distinct page/row/column identities across the whole row-cache fill window.
    for (row=0; row<8; row=row+1) begin
      for (beat=0; beat<128; beat=beat+1) begin
        p0=16'((15'h0100 ^ (row<<6) ^ (beat*4+0)) & 15'h7fff);
        p1=16'((15'h0100 ^ (row<<6) ^ (beat*4+1)) & 15'h7fff);
        p2=16'((15'h0100 ^ (row<<6) ^ (beat*4+2)) & 15'h7fff);
        p3=16'((15'h0100 ^ (row<<6) ^ (beat*4+3)) & 15'h7fff);
        u_ddr.mem[(row<<7)+beat]={p3,p2,p1,p0};
        p0=16'((15'h4100 ^ (row<<6) ^ (beat*4+0)) & 15'h7fff);
        p1=16'((15'h4100 ^ (row<<6) ^ (beat*4+1)) & 15'h7fff);
        p2=16'((15'h4100 ^ (row<<6) ^ (beat*4+2)) & 15'h7fff);
        p3=16'((15'h4100 ^ (row<<6) ^ (beat*4+3)) & 15'h7fff);
        u_ddr.mem[((row+256)<<7)+beat]={p3,p2,p1,p0};
      end
    end
    // Open Ice's page-0 DPYADR=000c transforms to rowaddr=0xfff. MAME's
    // (rowaddr<<9)&0x3fe00 then displays physical row 511 followed by 0,1,...
    // Give row 511 a unique pattern so a line-buffer tag of 0x3ff (rather than
    // the masked physical row 0x1ff) cannot accidentally pass this regression.
    for (beat=0; beat<128; beat=beat+1) begin
      p0=16'((15'h7100 ^ (beat*4+0)) & 15'h7fff);
      p1=16'((15'h7100 ^ (beat*4+1)) & 15'h7fff);
      p2=16'((15'h7100 ^ (beat*4+2)) & 15'h7fff);
      p3=16'((15'h7100 ^ (beat*4+3)) & 15'h7fff);
      u_ddr.mem[(511<<7)+beat]={p3,p2,p1,p0};
    end

    repeat (3) @(posedge clk);
    rst<=1'b0; sdram_por<=1'b0;

    // Late in a page-A active frame, select page B and update three complete beats there.
    wait (frame_count >= 2);
    wait (u_dut.u_video.vc == VA-1 && u_dut.u_video.hc >= 60);
    target_row=FB_ADDR_W'(256);
    for (beat=0; beat<12; beat=beat+1)
      write_pixel(19'((256<<9)+56+beat), 16'(15'h6200+beat));

    // The write tail is still posted at vblank. Comparison begins only after the shared
    // page gate commits B and the prefetcher has had the remainder of blanking to prime it.
    wait (r_active == FB_ADDR_W'(256));
    wait (s_vb);
    wait (!s_vb);
    compare_en=1'b1;
    repeat (3) begin wait (s_vb); wait (!s_vb); end
    compare_en=1'b0;

    // Exercise the exact Open Ice page-0 row value, not the UMK3-only 0/256
    // pair. The direct reference applies MAME's 9-bit physical-row mask.
    target_row=FB_ADDR_W'(12'hfff);
    wait (r_active == FB_ADDR_W'(12'hfff));
    wait (s_vb);
    wait (!s_vb);
    compare_en=1'b1;
    repeat (3) begin wait (s_vb); wait (!s_vb); end
    compare_en=1'b0;

    if (model_errors != 0) begin
      $display("RESULT: FAIL -- DDR model reported %0d protocol errors", model_errors);
      $finish_and_return(1);
    end else if (checked < 100) begin
      $display("RESULT: FAIL -- only %0d full-chain pixels checked", checked);
      $finish_and_return(1);
    end else if (errors != 0) begin
      $display("RESULT: FAIL -- full-chain page-B RGB mismatched %0d/%0d pixels", errors, checked);
      $finish_and_return(1);
    end else begin
      $display("RESULT: PASS -- full DDR page-flip chain matched %0d RGB pixels", checked);
      $finish;
    end
  end

  initial begin
    #3000000;
    $display("RESULT: FAIL -- timeout");
    $finish_and_return(1);
  end
endmodule
`default_nettype wire
