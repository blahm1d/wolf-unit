// A late VRAM drain must never make the committed DPYSTRT page change in active video.
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_video_flip_guard;
  import wolf_pkg::*;

  localparam int HA=16, HF=2, HS=2, HB=40;
  localparam int VA=4,  VF=3, VS=1, VB=0;

  logic clk=0, rst=1;
  always #5 clk=~clk;
  logic wr_busy=1;
  logic [FB_ADDR_W-1:0] active_row0;
  logic [FB_ADDR_W-1:0] vram_raddr;
  logic [14:0] pal_raddr;
  logic [7:0] r,g,b;
  logic hs,vs,hb,vb,de,virq;

  wolf_video #(
    .H_ACT(HA), .H_FP(HF), .H_SYNC(HS), .H_BP(HB),
    .V_ACT(VA), .V_FP(VF), .V_SYNC(VS), .V_BP(VB), .FLIP_SETTLE_CYCLES(8)
  ) dut (
    .clk(clk), .rst(rst), .ce_pix(1'b1), .disp_row0(FB_ADDR_W'(256)), .wr_busy(wr_busy),
    .active_row0(active_row0), .vram_raddr(vram_raddr), .vram_rdata(16'h0000),
    .pal_raddr(pal_raddr), .pal_rdata(16'h0000),
    .vid_r(r), .vid_g(g), .vid_b(b), .hsync(hs), .vsync(vs),
    .hblank(hb), .vblank(vb), .de(de), .vblank_irq(virq)
  );

  logic [FB_ADDR_W-1:0] active_q=0;
  int errors=0, changes=0, change_vc=-1, change_hc=-1;
  always @(posedge clk) begin
    active_q <= active_row0;
    if (!rst && active_row0 != active_q) begin
      changes <= changes + 1;
      change_vc <= dut.vc;
      change_hc <= dut.hc;
      if (!dut.s0_vb || dut.vc != VA) begin
        errors <= errors + 1;
        $display("FAIL: display page changed outside first blank line: row=%0d vc=%0d hc=%0d",
                 active_row0, dut.vc, dut.hc);
      end
    end
  end

  initial begin
    repeat (4) @(posedge clk);
    rst <= 1'b0;

    // Release during the LAST line of the first vblank. The old any-blank-cycle
    // commit changes pages here with no prefetch time; the guarded version defers.
    wait (virq);
    wait (dut.vc == VA+VF+VS+VB-1 && dut.hc == 12'd8);
    wr_busy <= 1'b0;

    // Keep page 0 through the entire next active frame. An any-vblank-cycle mutant
    // commits before this checkpoint and must fail here.
    while (!(dut.vc == 0 && dut.hc == 0)) @(negedge clk);
    if (active_row0 != 0) begin
      errors = errors + 1;
      $display("FAIL: late-blank release changed the page before the next active frame");
    end

    // The deferred commit must occur specifically on the following first blank line.
    wait (dut.vc == VA && dut.hc == 0);
    repeat (24) @(posedge clk); // includes the reloaded eight-cycle posting settle
    if (active_row0 != FB_ADDR_W'(256) || change_vc != VA) begin
      errors = errors + 1;
      $display("FAIL: deferred commit phase was vc=%0d hc=%0d active=%0d",
               change_vc, change_hc, active_row0);
    end
    if (errors != 0) begin
      $display("RESULT: FAIL -- %0d active-video page change(s)", errors);
      $finish_and_return(1);
    end else if (changes != 1 || active_row0 != FB_ADDR_W'(256)) begin
      $display("RESULT: FAIL -- expected one blanked page commit (changes=%0d active=%0d)", changes, active_row0);
      $finish_and_return(1);
    end else begin
      $display("RESULT: PASS -- late page commit deferred to first blank line");
      $finish;
    end
  end

  initial begin
    #100000;
    $display("RESULT: FAIL -- timeout");
    $finish_and_return(1);
  end
endmodule
`default_nettype wire
