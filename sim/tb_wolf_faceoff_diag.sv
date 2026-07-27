`timescale 1ns/1ps
`default_nettype none
module tb_wolf_faceoff_diag;
  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic rst = 1'b1;
  logic ce_pix = 1'b1;
  logic enable = 1'b0;
  logic px_evt = 1'b0;
  logic [9:0] px_x = 10'd0;
  logic [8:0] px_y = 9'd0;
  logic px_write = 1'b0;
  logic px_copy_nz = 1'b0;
  logic px_color = 1'b0;
  logic [18:0] active_row0 = 19'd511;
  logic [7:0] g_r = 8'h12, g_g = 8'h34, g_b = 8'h56;
  logic g_hs = 1'b0, g_vs = 1'b0, g_hb = 1'b0;
  logic g_vb = 1'b0, g_de = 1'b1;
  logic [7:0] vid_r, vid_g, vid_b;
  logic hsync, vsync, hblank, vblank, de;
  logic [7:0] final_r, final_g, final_b;
  logic final_hs, final_vs, final_hb, final_vb, final_de;

  wolf_faceoff_diag_overlay dut (
    .clk(clk), .rst(rst), .ce_pix(ce_pix), .enable(enable),
    .px_evt(px_evt), .px_x(px_x), .px_y(px_y),
    .px_write(px_write), .px_copy_nz(px_copy_nz), .px_color(px_color),
    .active_row0(active_row0),
    .g_r(g_r), .g_g(g_g), .g_b(g_b),
    .g_hs(g_hs), .g_vs(g_vs), .g_hb(g_hb), .g_vb(g_vb), .g_de(g_de),
    .vid_r(vid_r), .vid_g(vid_g), .vid_b(vid_b),
    .hsync(hsync), .vsync(vsync), .hblank(hblank), .vblank(vblank), .de(de)
  );

  // Production's final Wolf video stage follows the diagnostic. Verify the
  // classification image reaches that actual handoff instead of stopping at
  // an internal overlay-only seam.
  wolf_video_post u_post (
    .clk(clk), .ce_pix(ce_pix),
    .vid_r_pre(vid_r), .vid_g_pre(vid_g), .vid_b_pre(vid_b),
    .hsync_pre(hsync), .vsync_pre(vsync),
    .hblank_pre(hblank), .vblank_pre(vblank), .de_pre(de),
    .vid_r(final_r), .vid_g(final_g), .vid_b(final_b),
    .hsync(final_hs), .vsync(final_vs),
    .hblank(final_hb), .vblank(final_vb), .de(final_de)
  );

  task automatic emit_px(
    input [9:0] x,
    input [8:0] y,
    input logic wr,
    input logic copy_nz,
    input logic color
  );
    begin
      @(negedge clk);
      px_x = x; px_y = y; px_write = wr;
      px_copy_nz = copy_nz; px_color = color; px_evt = 1'b1;
      @(negedge clk);
      px_evt = 1'b0;
    end
  endtask

  task automatic expect_rgb(input [23:0] exp, input [255:0] label_text);
    begin
      #1;
      if ({vid_r,vid_g,vid_b} !== exp) begin
        $display("FAIL %0s: got %06x exp %06x", label_text,
                 {vid_r,vid_g,vid_b}, exp);
        $fatal(1);
      end
      if ({final_r,final_g,final_b} !== exp) begin
        $display("FAIL %0s final handoff: got %06x exp %06x", label_text,
                 {final_r,final_g,final_b}, exp);
        $fatal(1);
      end
    end
  endtask

  initial begin
    repeat (3) @(posedge clk);
    rst = 1'b0;

    // Disabled mode must be a transparent RGB/control handoff.
    #1;
    expect_rgb(24'h123456, "disabled RGB pass-through");
    if ({hsync,vsync,hblank,vblank,de} !==
        {g_hs,g_vs,g_hb,g_vb,g_de}) begin
      $display("FAIL disabled timing pass-through");
      $fatal(1);
    end
    if ({final_hs,final_vs,final_hb,final_vb,final_de} !==
        {g_hs,g_vs,g_hb,g_vb,g_de}) begin
      $display("FAIL final timing handoff");
      $fatal(1);
    end

    // Page 0 row tile 4: tiles 1..4 exercise each classification.
    // page0 relative row 129 maps to physical row 128.
    emit_px(10'd121, 9'd128, 1'b0, 1'b0, 1'b0); // tile1: skip
    emit_px(10'd185, 9'd128, 1'b1, 1'b0, 1'b0); // tile2: zero COPY write
    emit_px(10'd249, 9'd128, 1'b1, 1'b0, 1'b1); // tile3: COLOR
    emit_px(10'd313, 9'd128, 1'b1, 1'b1, 1'b0); // tile4: nonzero COPY
    // Page 1 tile1/row4: nonzero COPY, proves page isolation.
    emit_px(10'd121, 9'd382, 1'b1, 1'b1, 1'b0);

    // Latch the completed live maps.
    @(negedge clk); g_vb = 1'b1;
    @(posedge clk); #1;
    g_vb = 1'b0;

    enable = 1'b1;
    force dut.gy = 8'd128; // row tile 4, on its two-pixel top border
    active_row0 = 19'd511;

    force dut.gx = 9'd0;   expect_rgb(24'h0060FF, "page0 no traversal");
    force dut.gx = 9'd64;  expect_rgb(24'hFF00FF, "page0 skipped");
    force dut.gx = 9'd128; expect_rgb(24'hFF2000, "page0 zero copy");
    force dut.gx = 9'd192; expect_rgb(24'hFFFF00, "page0 color fill");
    force dut.gx = 9'd256; expect_rgb(24'h00FF40, "page0 nonzero copy");

    active_row0 = 19'd253;
    force dut.gx = 9'd64;  expect_rgb(24'h00FF40, "page1 nonzero copy");
    force dut.gx = 9'd128; expect_rgb(24'h0060FF, "page1 isolation");

    // The permanent top key makes the diagnostic unmistakable before any
    // render evidence exists. Verify all five fixed color blocks.
    force dut.gy = 8'd0;
    force dut.gx = 9'd0;   expect_rgb(24'h0060FF, "key blue");
    force dut.gx = 9'd32;  expect_rgb(24'hFF00FF, "key magenta");
    force dut.gx = 9'd64;  expect_rgb(24'hFF2000, "key red");
    force dut.gx = 9'd96;  expect_rgb(24'hFFFF00, "key yellow");
    force dut.gx = 9'd128; expect_rgb(24'h00FF40, "key green");

    release dut.gx;
    release dut.gy;
    $display("RESULT: PASS -- page-aware faceoff classifier and disabled handoff");
    $finish;
  end
endmodule
`default_nettype wire
