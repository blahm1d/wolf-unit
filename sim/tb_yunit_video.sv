// tb_yunit_video.sv — verify the video scanout pixel pipeline:
// VRAM word -> pen_map6 -> palette (xRGB1555) -> RGB888, in raster order.
// Tiny geometry (8x4) for a fast, exact check. Icarus-clean.

`timescale 1ns/1ps
module tb_yunit_video;
  import yunit_pkg::*;

  localparam int H_ACT=8, V_ACT=4;

  logic clk=0, rst=1; always #5 clk=~clk;
  logic ce = 1'b1;

  logic [FB_ADDR_W-1:0] vram_raddr;
  logic [15:0]          vram_rdata;
  logic [11:0]          pal_raddr;
  logic [15:0]          pal_rdata;
  logic [7:0] vr, vg, vb;
  logic de, hs, vs, hb, vbl, virq;

  // registered VRAM + palette read models (1-clk latency, like BRAM)
  logic [15:0] vram [0:512*8-1];
  logic [15:0] pal  [0:4095];
  always_ff @(posedge clk) if (ce) begin
    vram_rdata <= vram[vram_raddr];
    pal_rdata  <= pal[pal_raddr];
  end

  yunit_video #(.H_ACT(H_ACT), .H_FP(2), .H_SYNC(2), .H_BP(2),
                .V_ACT(V_ACT), .V_FP(1), .V_SYNC(1), .V_BP(1), .DISP_ROW0(0)) dut (
    .clk(clk), .rst(rst), .ce_pix(ce),
    .vram_raddr(vram_raddr), .vram_rdata(vram_rdata),
    .pal_raddr(pal_raddr), .pal_rdata(pal_rdata),
    .vid_r(vr), .vid_g(vg), .vid_b(vb),
    .hsync(hs), .vsync(vs), .hblank(hb), .vblank(vbl), .de(de), .vblank_irq(virq)
  );

  int errors=0, cap_idx=0;
  logic [23:0] cap [0:H_ACT*V_ACT-1];

  // capture the first frame's active pixels in raster order
  always_ff @(posedge clk) if (!rst && ce && de && cap_idx < H_ACT*V_ACT) begin
    cap[cap_idx] <= {vr, vg, vb};
    cap_idx <= cap_idx + 1;
  end

  task automatic chk(input int x, y, input logic [23:0] want);
    logic [23:0] got; got = cap[y*H_ACT + x];
    if (got !== want) begin
      $display("FAIL: pixel (%0d,%0d) = %06x, want %06x", x, y, got, want);
      errors++;
    end
  endtask

  initial begin
    for (int i=0;i<512*8;i++) vram[i]=16'h0000;
    for (int i=0;i<4096;i++)  pal[i]=16'h0000;
    // palette entries (xRGB1555): white, blue, red, green
    pal[16'h001] = 16'h7FFF;  // white
    pal[16'h082] = 16'h001F;  // blue
    pal[16'h0AA] = 16'h7C00;  // red
    pal[16'h123] = 16'h03E0;  // green
    // frame-buffer pixels -> pen_map6 -> palette index
    vram[0*512 + 0] = 16'h0001;  // pen 0x001 -> white
    vram[0*512 + 1] = 16'h0000;  // pen 0x000 -> black (pal[0]=0)
    vram[1*512 + 2] = 16'h8002;  // {11:8=0,15:14=10,5:0=000010} -> 0x082 -> blue
    vram[2*512 + 3] = 16'h802A;  // {11:8=0,15:14=10,5:0=101010} -> 0x0AA -> red
    vram[3*512 + 7] = 16'h0123;  // {1,00,100011} -> 0x123 -> green

    repeat (3) @(posedge clk); rst <= 1'b0;
    // run ~1.5 frames so the first frame is fully captured
    repeat ( (8+6)*(4+3)*2 ) @(posedge clk);

    chk(0,0, 24'hFFFFFF);   // white
    chk(1,0, 24'h000000);   // black
    chk(2,1, 24'h0000FF);   // blue
    chk(3,2, 24'hFF0000);   // red
    chk(7,3, 24'h00FF00);   // green
    chk(4,0, 24'h000000);   // untouched -> black

    $display("captured %0d active pixels (expect %0d)", cap_idx, H_ACT*V_ACT);
    if (cap_idx != H_ACT*V_ACT) begin $display("FAIL: active pixel count"); errors++; end

    $display("----");
    if (errors==0) $display("PASS: tb_yunit_video (VRAM->pen_map6->palette->RGB, raster order)");
    else           $display("RESULT: %0d error(s)", errors);
    $finish;
  end
  initial begin #200000; $display("FAIL: timeout"); $finish; end
endmodule
