// LENS A -- does the wolf_video page-flip FSM STARVE under wr_busy pressure?
//
// Instrument-only bench (no RTL edits). Instantiates wolf_video with the EXACT
// cabinet configuration:
//   - geometry = wolf_video.sv:56-63 defaults (400x254 active, H_TOTAL=506, V_TOTAL=289)
//   - FLIP_SETTLE_CYCLES=128, FLIP_PREFETCH_LINES=4  (wolf_video_top.sv:28-29 defaults,
//     wolf_top.sv:490-496 overrides neither)
//   - USE_TMS_RASTER_SYNC=1                          (wolf_top.sv:494)
//   - ce_pix = 1-in-10 of clk                        (Arcade-SmashTV.sv:252-253, 80MHz/10=8MHz)
//   - disp_row0 alternates 0x0FFF <-> 0x00FD every frame, written INSIDE blanking,
//     which is exactly Open Ice's DPYSTRT 000C<->F02C through
//     wolf_top.sv:507  19'((dpyadr_w ^ 16'hfffc) >> 4)
//
// wr_busy here stands for wolf_video_top.sv:58 render_busy = wr_busy || blit_busy.
// It is driven as a square wave on clk with +hi=/+lo= clk-cycle plusargs so the
// duty cycle AND the burst granularity can be swept independently.
//
// Reports per frame: arm events, commits (base_row updates), the vc at commit,
// and the wr_busy duty measured in the ce_pix domain (which is the only domain
// wolf_video can observe it in).
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_video_flip_starve;
  import wolf_pkg::*;

  localparam int HA=400, HF=5, HS=43, HB=58;
  localparam int VA=254, VF=15, VS=3,  VB=17;
  localparam int HT=HA+HF+HS+HB;   // 506
  localparam int VT=VA+VF+VS+VB;   // 289
  localparam int FRAME_PIX=HT*VT;  // 146234
  localparam int PREFETCH_LINES=4;
  localparam int COMMIT_LIMIT=VT-PREFETCH_LINES; // 285
  localparam int NFRAMES=8;

  localparam [FB_ADDR_W-1:0] ROW_A = FB_ADDR_W'(19'h0FFF); // DPYSTRT 000C
  localparam [FB_ADDR_W-1:0] ROW_B = FB_ADDR_W'(19'h00FD); // DPYSTRT F02C

  // ---- clock / ce_pix -------------------------------------------------
  logic clk=0; always #6.25 clk=~clk;   // 80 MHz
  logic rst=1;
  int   cediv=0;
  always @(posedge clk) cediv <= (cediv==9)?0:cediv+1;
  wire  ce_pix = (cediv==0);

  // ---- wr_busy stimulus ----------------------------------------------
  int busy_hi=0, busy_lo=1;   // clk cycles high / low
  int busy_mode=0;            // 0=square wave, 1=busy only during VBLANK, 2=busy only during ACTIVE
  int busy_cnt=0;
  logic wr_busy;
  always @(posedge clk) begin
    if (busy_hi+busy_lo <= 0) busy_cnt <= 0;
    else busy_cnt <= (busy_cnt >= busy_hi+busy_lo-1) ? 0 : busy_cnt+1;
  end
  wire in_vblank_phase = (pixcnt < (VT-VA)*HT);
  // mode 3: starve (busy across all blanking) for frames 0..3, then relieve -> recovery test
  assign wr_busy = (busy_mode==3) ? (in_vblank_phase && (frame < 4)) :
                   (busy_mode==1) ? in_vblank_phase :
                   (busy_mode==2) ? !in_vblank_phase :
                                    (busy_cnt < busy_hi);

  // ---- TMS VSBLNK pulse (one ce_pix tick per frame) -------------------
  int  pixcnt=0;
  logic vbs=0;
  always @(posedge clk) begin
    if (rst) begin pixcnt<=0; vbs<=0; end
    else if (ce_pix) begin
      if (pixcnt==FRAME_PIX-1) begin pixcnt<=0; vbs<=1; end
      else begin pixcnt<=pixcnt+1; vbs<=0; end
    end
  end

  // ---- game's in-blank DPYADR override --------------------------------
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
    .disp_row0(disp_row0), .wr_busy(wr_busy),
    .active_row0(active_row0), .vram_raddr(vram_raddr), .vram_rdata(16'h0000),
    .pal_raddr(pal_raddr), .pal_rdata(16'h0000),
    .vid_r(r), .vid_g(g), .vid_b(b), .hsync(hs_o), .vsync(vs_o),
    .hblank(hb_o), .vblank(vb_o), .de(de_o), .vblank_irq(virq)
  );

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
    if (wr_busy) f_busy_ticks <= f_busy_ticks + 1;
    else f_idle_seen <= f_idle_seen + 1;
    if (dut.flip_armed && !armed_q) f_arms <= f_arms + 1;
    if (active_row0 !== active_q) begin
      f_commits <= f_commits + 1;
      f_commit_vc = dut.vc;
    end
    if (vbs && frame > 0) begin
      $display("frame %0d: arms=%0d commits=%0d commit_vc=%0d base_row=%05h busy_ce_ticks=%0d/%0d (%0d.%02d%%) idle_ce_ticks=%0d",
               frame, f_arms, f_commits, f_commit_vc, active_row0,
               f_busy_ticks, f_ticks,
               (f_ticks>0)?(f_busy_ticks*100)/f_ticks:0,
               (f_ticks>0)?((f_busy_ticks*10000)/f_ticks)%100:0,
               f_idle_seen);
      total_commits = total_commits + f_commits;
      if (f_commits > 0) frames_with_commit = frames_with_commit + 1;
      if (f_commits < min_commits) min_commits = f_commits;
      frames_done = frames_done + 1;
      f_arms<=0; f_commits<=0; f_busy_ticks<=0; f_ticks<=0; f_idle_seen<=0;
      f_commit_vc = -1;
    end
    if (vbs) frame <= frame + 1;
  end

  string tag;
  initial begin
    if (!$value$plusargs("mode=%d", busy_mode)) busy_mode = 0;
    if (!$value$plusargs("hi=%d", busy_hi)) busy_hi = 0;
    if (!$value$plusargs("lo=%d", busy_lo)) busy_lo = 1;
    if (!$value$plusargs("tag=%s", tag))    tag = "case";
    $display("=== CASE %0s : wr_busy hi=%0d lo=%0d clk-cycles (nominal duty %0d.%02d%%) ===",
             tag, busy_hi, busy_lo,
             (busy_hi*100)/(busy_hi+busy_lo), ((busy_hi*10000)/(busy_hi+busy_lo))%100);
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
