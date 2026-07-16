// Reproduce the hardware startup phase split: wolf_video free-runs while the
// TMS timing registers are still zero, then locks to the real DPYADR load edge.
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_video_tms_lock;
  import wolf_pkg::*;

  localparam int HA=16, HF=2, HS=2, HB=40;
  localparam int VA=4,  VF=3, VS=1, VB=4;
  localparam logic [15:0] HES=16'd2;
  localparam logic [15:0] HEB=16'd42;
  localparam logic [15:0] HSB=16'd58;
  localparam logic [15:0] HT =16'd59;
  localparam logic [15:0] VES=16'd1;
  localparam logic [15:0] VEB=16'd5;
  localparam logic [15:0] VSB=16'd9;
  localparam logic [15:0] VT =16'd11;

  logic clk=0, rst=1;
  always #5 clk=~clk;
  logic timing_programmed=0;
  wire [15:0] th, tv;
  wire tms_vblank_start;
  wire ths,tvs,thb,tvb,tblank,tdi;

  tms34010_video u_tms_video (
    .clk(clk), .rst(rst), .ce(1'b1),
    .hesync(timing_programmed ? HES : 16'd0),
    .heblnk(timing_programmed ? HEB : 16'd0),
    .hsblnk(timing_programmed ? HSB : 16'd0),
    .htotal(timing_programmed ? HT : 16'd0),
    .vesync(timing_programmed ? VES : 16'd0),
    .veblnk(timing_programmed ? VEB : 16'd0),
    .vsblnk(timing_programmed ? VSB : 16'd0),
    .vtotal(timing_programmed ? VT : 16'd0),
    .dpyint(16'd7), .hcount(th), .vcount(tv),
    .hsync(ths), .vsync(tvs), .hblank(thb), .vblank(tvb),
    .blank(tblank), .dpyint_pulse(tdi), .vblank_start(tms_vblank_start)
  );

  logic [FB_ADDR_W-1:0] disp_row0=FB_ADDR_W'(256);
  logic wr_busy=1'b1;
  wire [FB_ADDR_W-1:0] active_row0, vram_raddr;
  wire [14:0] pal_raddr;
  wire [7:0] r,g,b;
  wire hs,vs,hb,vb,de,virq;
  wolf_video #(
    .H_ACT(HA), .H_FP(HF), .H_SYNC(HS), .H_BP(HB),
    .V_ACT(VA), .V_FP(VF), .V_SYNC(VS), .V_BP(VB),
    .FLIP_SETTLE_CYCLES(4), .FLIP_PREFETCH_LINES(2),
    .USE_TMS_RASTER_SYNC(1)
  ) dut (
    .clk(clk), .rst(rst), .ce_pix(1'b1),
    .raster_vblank_start(tms_vblank_start),
    .disp_row0(disp_row0), .wr_busy(wr_busy),
    .active_row0(active_row0), .vram_raddr(vram_raddr), .vram_rdata(16'h0000),
    .pal_raddr(pal_raddr), .pal_rdata(16'h0000),
    .vid_r(r), .vid_g(g), .vid_b(b), .hsync(hs), .vsync(vs),
    .hblank(hb), .vblank(vb), .de(de), .vblank_irq(virq)
  );

  int errors=0, syncs=0;
  logic ownership_en=1'b0;
  logic [FB_ADDR_W-1:0] draw_page='0;
  always @(posedge clk) if (!rst && dut.s0_de && ownership_en && (active_row0 == draw_page)) begin
    errors = errors + 1;
    $display("FAIL: scanout exposed page %0d while software owned it for rectangle drawing",
             draw_page);
  end

  always @(posedge clk) if (!rst && tms_vblank_start) begin
    syncs = syncs + 1;
    #1;
    if (dut.hc != HA+HF || dut.vc != VA-1) begin
      errors = errors + 1;
      $display("FAIL: raster did not lock at TMS VSBLNK (hc=%0d vc=%0d)", dut.hc, dut.vc);
    end
  end

  task automatic check_active_start(input [FB_ADDR_W-1:0] expected_page);
    begin
      wait (dut.hc == 0 && dut.vc == 0);
      @(negedge clk);
      if (th != HEB || tv != VEB) begin
        errors = errors + 1;
        $display("FAIL: active raster phase mismatch: tms=(%0d,%0d) wolf=(%0d,%0d)",
                 th, tv, dut.hc, dut.vc);
      end
      if (active_row0 != expected_page) begin
        errors = errors + 1;
        $display("FAIL: active page=%0d expected=%0d", active_row0, expected_page);
      end
      while (dut.hc == 0 && dut.vc == 0) @(negedge clk);
    end
  endtask

  initial begin
    repeat (4) @(posedge clk);
    rst <= 1'b0;

    // Let the external raster acquire an unrelated phase before the TMS timing
    // registers become live, exactly as happens during game initialization.
    repeat (37) @(posedge clk);
    @(negedge clk); timing_programmed = 1'b1;

    do @(posedge clk); while (!tms_vblank_start);
    #1;
    // Busy at the authoritative boundary blocks publication. A later low is
    // the one-shot drain edge; reasserting busy afterward models writes into
    // the newly hidden page and must not cancel this frame's flip.
    repeat (54) @(posedge clk);
    if (active_row0 != 0) begin
      errors=errors+1;
      $display("FAIL: TMS page published before the initial write drain");
    end
    @(negedge clk); wr_busy = 1'b0;
    repeat (2) @(posedge clk);
    @(negedge clk); wr_busy = 1'b1;
    wait (active_row0 == FB_ADDR_W'(256));
    check_active_start(FB_ADDR_W'(256));
    draw_page = '0;
    ownership_en = 1'b1;

    @(negedge clk); wr_busy = 1'b0;
    do @(posedge clk); while (!tms_vblank_start);
    #1;
    @(negedge clk);
    // Model the game's in-vblank DPYADR override. It applies to this frame and
    // must be captured without waiting for an unrelated local frame boundary.
    disp_row0 = '0;
    draw_page = FB_ADDR_W'(256);
    check_active_start('0);

    if (errors != 0) begin
      $display("RESULT: FAIL -- %0d TMS raster-lock error(s)", errors);
      $finish_and_return(1);
    end else if (syncs < 2) begin
      $display("RESULT: FAIL -- only %0d TMS vblank edge(s) observed", syncs);
      $finish_and_return(1);
    end else begin
      $display("RESULT: PASS -- scanout phase-locked to TMS DPYADR boundary");
      $finish;
    end
  end

  initial begin
    #500000;
    $display("RESULT: FAIL -- timeout hc=%0d vc=%0d active=%0d pend=%0d armed=%b wait=%b settle=%0d busy=%b syncs=%0d",
             dut.hc, dut.vc, active_row0, dut.disp_row0_pend, dut.flip_armed,
             dut.flip_wait_drain, dut.flip_settle, wr_busy, syncs);
    $finish_and_return(1);
  end
endmodule
`default_nettype wire
