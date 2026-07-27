// LENS A -- HONESTY AUDIT of tb_wolf_video_flip_starve.sv.
//
// The original bench drives wolf_video.wr_busy from a SYNTHETIC square wave.
// The real signal is wolf_video_top.sv:58
//     render_busy = wr_busy || blit_busy
// where blit_busy is documented at wolf_video_top.sv:38 as high "including
// write-free gaps" and at wolf_top.sv:891-892 as COMMIT-GATED (held high until
// the write path drains).
//
// This bench keeps the identical DUT / geometry / ce_pix and adds:
//   1. an explicit blit_busy term OR'd in at the same point wolf_video_top does
//      (+blit_pct=NN : blit_busy high for NN% of the frame starting at frame start,
//       +blit_lat=NN : blit_busy start delayed NN% into the frame)
//   2. optional PHASE JITTER on the wr_busy square wave (+jit=N : every N-th period
//      is one clk longer) to test whether a "starve" verdict survives the loss of
//      exact commensurability with the /10 ce_pix divider
//   3. NARC's satisfiability instrumentation: longest render_busy run and longest
//      idle gap, in clk cycles, per frame, vs FLIP_COMMIT_LIMIT.
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_video_flip_starve_real;
  import wolf_pkg::*;

  localparam int HA=400, HF=5, HS=43, HB=58;
  localparam int VA=254, VF=15, VS=3,  VB=17;
  localparam int HT=HA+HF+HS+HB;   // 506
  localparam int VT=VA+VF+VS+VB;   // 289
  localparam int FRAME_PIX=HT*VT;  // 146234
  localparam int FRAME_CLK=FRAME_PIX*10;
  localparam int PREFETCH_LINES=4;
  localparam int COMMIT_LIMIT=VT-PREFETCH_LINES; // 285
  localparam int NFRAMES=8;

  localparam [FB_ADDR_W-1:0] ROW_A = FB_ADDR_W'(19'h0FFF);
  localparam [FB_ADDR_W-1:0] ROW_B = FB_ADDR_W'(19'h00FD);

  logic clk=0; always #6.25 clk=~clk;
  logic rst=1;
  int   cediv=0;
  always @(posedge clk) cediv <= (cediv==9)?0:cediv+1;
  wire  ce_pix = (cediv==0);

  // ---- raster phase counter (drives both stimulus shapes) --------------
  int  pixcnt=0;
  logic vbs=0;
  always @(posedge clk) begin
    if (rst) begin pixcnt<=0; vbs<=0; end
    else if (ce_pix) begin
      if (pixcnt==FRAME_PIX-1) begin pixcnt<=0; vbs<=1; end
      else begin pixcnt<=pixcnt+1; vbs<=0; end
    end
  end
  wire in_vblank_phase = (pixcnt < (VT-VA)*HT);

  // ---- wr_busy: square wave, optional phase jitter ---------------------
  int busy_hi=0, busy_lo=1, busy_mode=0, jit=0;
  int busy_cnt=0, per_idx=0;
  int per_len;
  always_comb per_len = busy_hi + busy_lo + ((jit>0 && (per_idx % jit)==0) ? 1 : 0);
  always @(posedge clk) begin
    if (busy_hi+busy_lo <= 0) begin busy_cnt <= 0; end
    else if (busy_cnt >= per_len-1) begin busy_cnt <= 0; per_idx <= per_idx+1; end
    else busy_cnt <= busy_cnt+1;
  end
  wire wr_busy_sq = (busy_mode==1) ? in_vblank_phase :
                    (busy_mode==2) ? !in_vblank_phase :
                                     (busy_cnt < busy_hi);

  // ---- blit_busy: COARSE, frame-correlated level -----------------------
  // Real blit_busy is a level held for the whole duration of a DMA blit run
  // (write-free gaps included), released only when the write path drains.
  int blit_pct=0, blit_lat=0;
  int blit_lo_pix, blit_hi_pix;
  always_comb begin
    blit_lo_pix = (FRAME_PIX*blit_lat)/100;
    blit_hi_pix = (FRAME_PIX*(blit_lat+blit_pct))/100;
  end
  wire blit_busy = (blit_pct>0) && (pixcnt >= blit_lo_pix) && (pixcnt < blit_hi_pix);

  // ---- the exact expression wolf_video_top.sv:58 forms -----------------
  wire render_busy = (wr_busy_sq === 1'b1) || (blit_busy === 1'b1);

  logic [FB_ADDR_W-1:0] disp_row0 = ROW_A;
  logic page_sel=0;
  always @(posedge clk) if (!rst && ce_pix && pixcnt==2000) begin
    page_sel  <= ~page_sel;
    disp_row0 <= page_sel ? ROW_A : ROW_B;
  end

  logic [FB_ADDR_W-1:0] active_row0, vram_raddr;
  logic [14:0] pal_raddr; logic [7:0] r,g,b;
  logic hs_o,vs_o,hb_o,vb_o,de_o,virq;

  wolf_video #(
    .H_ACT(HA), .H_FP(HF), .H_SYNC(HS), .H_BP(HB),
    .V_ACT(VA), .V_FP(VF), .V_SYNC(VS), .V_BP(VB),
    .FLIP_SETTLE_CYCLES(128), .FLIP_PREFETCH_LINES(PREFETCH_LINES),
    .USE_TMS_RASTER_SYNC(1)
  ) dut (
    .clk(clk), .rst(rst), .ce_pix(ce_pix), .raster_vblank_start(vbs),
    .disp_row0(disp_row0), .wr_busy(render_busy),
    .active_row0(active_row0), .vram_raddr(vram_raddr), .vram_rdata(16'h0000),
    .pal_raddr(pal_raddr), .pal_rdata(16'h0000),
    .vid_r(r), .vid_g(g), .vid_b(b), .hsync(hs_o), .vsync(vs_o),
    .hblank(hb_o), .vblank(vb_o), .de(de_o), .vblank_irq(virq)
  );

  // ---- satisfiability instrumentation (clk domain, NOT ce_pix domain) --
  int run_busy=0, run_idle=0, f_max_busy_run=0, f_max_idle_gap=0;
  always @(posedge clk) if (!rst) begin
    if (render_busy) begin
      run_busy <= run_busy + 1; run_idle <= 0;
      if (run_idle > f_max_idle_gap) f_max_idle_gap <= run_idle;
    end else begin
      run_idle <= run_idle + 1; run_busy <= 0;
      if (run_busy > f_max_busy_run) f_max_busy_run <= run_busy;
    end
  end

  // ---- per-frame instrumentation (ce_pix domain) ----------------------
  logic [FB_ADDR_W-1:0] active_q=0;
  logic armed_q=0;
  int frame=0;
  int f_arms=0, f_commits=0, f_busy_ticks=0, f_ticks=0, f_idle_seen=0;
  int f_commit_vc=-1;
  int total_commits=0, frames_with_commit=0, frames_done=0;
  int min_commits=1000000;

  always @(posedge clk) if (!rst && ce_pix) begin
    active_q <= active_row0;
    armed_q  <= dut.flip_armed;
    f_ticks  <= f_ticks + 1;
    if (render_busy) f_busy_ticks <= f_busy_ticks + 1;
    else f_idle_seen <= f_idle_seen + 1;
    if (dut.flip_armed && !armed_q) f_arms <= f_arms + 1;
    if (active_row0 !== active_q) begin
      f_commits <= f_commits + 1;
      f_commit_vc = dut.vc;
    end
    if (vbs && frame > 0) begin
      $display("frame %0d: arms=%0d commits=%0d commit_vc=%0d base_row=%05h busy_ce=%0d/%0d (%0d.%02d%%) idle_ce=%0d maxbusyrun_clk=%0d maxidlegap_clk=%0d",
               frame, f_arms, f_commits, f_commit_vc, active_row0,
               f_busy_ticks, f_ticks,
               (f_ticks>0)?(f_busy_ticks*100)/f_ticks:0,
               (f_ticks>0)?((f_busy_ticks*10000)/f_ticks)%100:0,
               f_idle_seen, f_max_busy_run, f_max_idle_gap);
      total_commits = total_commits + f_commits;
      if (f_commits > 0) frames_with_commit = frames_with_commit + 1;
      if (f_commits < min_commits) min_commits = f_commits;
      frames_done = frames_done + 1;
      f_arms<=0; f_commits<=0; f_busy_ticks<=0; f_ticks<=0; f_idle_seen<=0;
      f_max_busy_run<=0; f_max_idle_gap<=0;
      f_commit_vc = -1;
    end
    if (vbs) frame <= frame + 1;
  end

  string tag;
  initial begin
    if (!$value$plusargs("mode=%d", busy_mode))       busy_mode = 0;
    if (!$value$plusargs("hi=%d", busy_hi))           busy_hi = 0;
    if (!$value$plusargs("lo=%d", busy_lo))           busy_lo = 1;
    if (!$value$plusargs("jit=%d", jit))              jit = 0;
    if (!$value$plusargs("blit_pct=%d", blit_pct))    blit_pct = 0;
    if (!$value$plusargs("blit_lat=%d", blit_lat))    blit_lat = 0;
    if (!$value$plusargs("tag=%s", tag))              tag = "case";
    $display("=== CASE %0s : mode=%0d wr_busy hi=%0d lo=%0d jit=%0d | blit_pct=%0d blit_lat=%0d | FLIP_COMMIT_LIMIT=%0d lines ===",
             tag, busy_mode, busy_hi, busy_lo, jit, blit_pct, blit_lat, COMMIT_LIMIT);
    repeat (20) @(posedge clk);
    rst <= 1'b0;
    wait (frame == NFRAMES+1);
    $display("SUMMARY %0s: frames=%0d total_commits=%0d frames_with_commit=%0d min_commits_per_frame=%0d final_base_row=%05h",
             tag, frames_done, total_commits, frames_with_commit, min_commits, active_row0);
    if (frames_with_commit == 0)
      $display("VERDICT %0s: STARVED -- base_row PINNED at %05h for all %0d frames", tag, active_row0, frames_done);
    else if (frames_with_commit < frames_done)
      $display("VERDICT %0s: PARTIAL -- %0d/%0d frames missed the commit", tag, frames_done-frames_with_commit, frames_done);
    else
      $display("VERDICT %0s: HEALTHY -- every frame committed", tag);
    $finish;
  end

  initial begin
    #400000000;
    $display("VERDICT %0s: FAIL -- timeout", tag);
    $finish_and_return(1);
  end
endmodule
`default_nettype wire
