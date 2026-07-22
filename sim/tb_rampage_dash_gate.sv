// Exact discriminator for the cabinet's diagonal black dashes.
// Feed the final Wolf post-stage a solid non-black 400-pixel active raster. Production
// must be transparent. MUT_PIXEL_RATE_VLINE restores the removed counter and must create
// interior black gaps whose X positions walk across successive 506-clock rows.
`timescale 1ns/1ps
`default_nettype none
module tb_rampage_dash_gate;
  localparam int H_ACT = 400;
  localparam int H_TOTAL = 506;
  logic clk = 0;
  always #5 clk = ~clk;
  logic ce_pix = 1;
  logic [7:0] r0 = 8'h5a, g0 = 8'ha5, b0 = 8'h3c;
  logic hs0 = 0, vs0 = 1, hb0 = 1, vb0 = 1, de0 = 0;
  logic [7:0] r, g, b;
  logic hs, vs, hb, vb, de;

  wolf_video_post #(.H_ACT(H_ACT), .V_ACT(254)) dut (
    .clk(clk), .ce_pix(ce_pix),
    .vid_r_pre(r0), .vid_g_pre(g0), .vid_b_pre(b0),
    .hsync_pre(hs0), .vsync_pre(vs0), .hblank_pre(hb0), .vblank_pre(vb0), .de_pre(de0),
    .vid_r(r), .vid_g(g), .vid_b(b), .hsync(hs), .vsync(vs),
    .hblank(hb), .vblank(vb), .de(de));

  integer x, y;
  integer unexpected_black = 0;
  integer first_x[0:5];
  initial begin
    for (y = 0; y < 6; y = y + 1) first_x[y] = -1;
    // Establish known blank/sync state and fill the mutation's old delay chain.
    repeat (40) @(posedge clk);
    vs0 = 0; vb0 = 0;
    for (y = 0; y < 6; y = y + 1) begin
      hb0 = 0; de0 = 1;
      for (x = 0; x < H_ACT; x = x + 1) begin
        @(posedge clk); #1;
        // Stay well away from line transitions; any black/DE drop here is internal.
        if ((x >= 32) && (x < H_ACT-32) &&
            ((!de) || (r == 0) || (g == 0) || (b == 0))) begin
          unexpected_black = unexpected_black + 1;
          if (first_x[y] < 0) first_x[y] = x;
        end
      end
      hb0 = 1; de0 = 0;
      repeat (H_TOTAL-H_ACT) @(posedge clk);
    end

    $display("INTERIOR_BLACK=%0d FIRST_X=%0d,%0d,%0d,%0d,%0d,%0d",
             unexpected_black, first_x[0], first_x[1], first_x[2],
             first_x[3], first_x[4], first_x[5]);
    if (unexpected_black == 0)
      $display("RESULT: PASS -- final Wolf handoff is transparent; no diagonal blanking gaps");
    else
      $display("RESULT: FAIL -- pixel-rate vline gate created walking black gaps");
    $finish;
  end
endmodule
`default_nettype wire
