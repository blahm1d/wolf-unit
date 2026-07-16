// A page that drains after the first blank line must still publish in the same
// vblank, while a page that settles in the reserved prefetch tail must defer.
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_video_flip_guard;
  import wolf_pkg::*;

  localparam int HA=16, HF=2, HS=2, HB=40;
  localparam int VA=4,  VF=3, VS=1, VB=4;
  localparam int VT=VA+VF+VS+VB;
  localparam int PREFETCH_LINES=2;
  localparam int COMMIT_LIMIT=VT-PREFETCH_LINES;

  logic clk=0, rst=1;
  always #5 clk=~clk;
  logic wr_busy=1;
  logic [FB_ADDR_W-1:0] disp_row0=FB_ADDR_W'(256);
  logic [FB_ADDR_W-1:0] active_row0;
  logic [FB_ADDR_W-1:0] vram_raddr;
  logic [14:0] pal_raddr;
  logic [7:0] r,g,b;
  logic hs,vs,hb,vb,de,virq;

  wolf_video #(
    .H_ACT(HA), .H_FP(HF), .H_SYNC(HS), .H_BP(HB),
    .V_ACT(VA), .V_FP(VF), .V_SYNC(VS), .V_BP(VB),
    .FLIP_SETTLE_CYCLES(8), .FLIP_PREFETCH_LINES(PREFETCH_LINES)
  ) dut (
    .clk(clk), .rst(rst), .ce_pix(1'b1), .raster_vblank_start(1'b0),
    .disp_row0(disp_row0), .wr_busy(wr_busy),
    .active_row0(active_row0), .vram_raddr(vram_raddr), .vram_rdata(16'h0000),
    .pal_raddr(pal_raddr), .pal_rdata(16'h0000),
    .vid_r(r), .vid_g(g), .vid_b(b), .hsync(hs), .vsync(vs),
    .hblank(hb), .vblank(vb), .de(de), .vblank_irq(virq)
  );

  logic [FB_ADDR_W-1:0] active_q=0;
  int errors=0, changes=0;
  int change_vc[0:3];
  always @(posedge clk) begin
    active_q <= active_row0;
    if (!rst && active_row0 != active_q) begin
      change_vc[changes] = dut.vc;
      changes = changes + 1;
      if (!dut.s0_vb || dut.vc >= COMMIT_LIMIT) begin
        errors = errors + 1;
        $display("FAIL: display page changed outside safe blank window: row=%0d vc=%0d hc=%0d",
                 active_row0, dut.vc, dut.hc);
      end
    end
  end

  initial begin
    repeat (4) @(posedge clk);
    rst <= 1'b0;

    // The old first-line-only gate misses this page. Drain on blank line 3,
    // then immediately resume writes to the newly hidden page. The one-shot
    // barrier must ignore those later writes and publish page 256 this frame.
    wait (virq);
    wait (dut.vc == VA+2 && dut.hc == 12'd8);
    @(negedge clk); wr_busy = 1'b0;
    repeat (2) @(posedge clk);
    @(negedge clk); wr_busy = 1'b1;
    wait (active_row0 == FB_ADDR_W'(256));
    if (dut.vc >= COMMIT_LIMIT) begin
      errors = errors + 1;
      $display("FAIL: mid-blank page did not commit before prefetch reserve");
    end
    wait (dut.vc == 0 && dut.hc == 0);
    if (active_row0 != FB_ADDR_W'(256)) begin
      errors = errors + 1;
      $display("FAIL: page 256 was not active at the next visible frame");
    end

    // A genuinely late drain must not publish in the final reserved lines.
    disp_row0 = '0;
    wait (virq);
    wait (dut.vc == VT-1 && dut.hc == 12'd8);
    @(negedge clk); wr_busy = 1'b0;
    wait (dut.vc == 0 && dut.hc == 0);
    if (active_row0 != FB_ADDR_W'(256)) begin
      errors = errors + 1;
      $display("FAIL: final-line settle stole the scanline prefetch reserve");
    end

    // The same target is captured again and now commits early in blanking.
    wait (virq);
    wait (active_row0 == 0);
    wait (dut.vc == 0 && dut.hc == 0);

    if (errors != 0) begin
      $display("RESULT: FAIL -- %0d guarded page-publication error(s)", errors);
      $finish_and_return(1);
    end else if (changes != 2 || change_vc[0] <= VA || change_vc[0] >= COMMIT_LIMIT ||
                 change_vc[1] != VA) begin
      $display("RESULT: FAIL -- unexpected commits changes=%0d vc0=%0d vc1=%0d",
               changes, change_vc[0], change_vc[1]);
      $finish_and_return(1);
    end else begin
      $display("RESULT: PASS -- mid-blank page commit preserved prefetch margin");
      $finish;
    end
  end

  initial begin
    #200000;
    $display("RESULT: FAIL -- timeout");
    $finish_and_return(1);
  end
endmodule
`default_nettype wire
