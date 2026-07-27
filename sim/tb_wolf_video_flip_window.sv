// LENS B -- is the wolf_video page-flip COMMIT WINDOW ever SATISFIABLE?
//
// Instrument-only (no RTL edits). wolf_video at the EXACT cabinet configuration:
//   geometry           wolf_top.sv:27-28   400x254, H_TOTAL=506, V_TOTAL=289
//   FLIP_SETTLE_CYCLES wolf_video_top.sv:28 default 128 (wolf_top.sv:517-526 overrides neither)
//   FLIP_PREFETCH_LINES wolf_video_top.sv:29 default 4  -> FLIP_COMMIT_LIMIT=285 (wolf_video.sv:114)
//   USE_TMS_RASTER_SYNC wolf_top.sv:521 = 1
//   ce_pix = 1-in-10 of 80MHz            Arcade-SmashTV.sv ce_pix divider
//
// Two measurements:
//  M1  WINDOW WIDTH. Count ce_pix ticks per frame for which the commit term at
//      wolf_video.sv:176 (s0_vb && vc < FLIP_COMMIT_LIMIT) is TRUE, and the first/last
//      in-frame ce tick at which it holds.
//  M2  DRAIN DEADLINE. wr_busy is held high from the VSBLNK pulse and released
//      REL ce_pix ticks later. Sweep REL across frames; report the largest REL that
//      still commits this frame. If deadline == window_end - FLIP_SETTLE, the settle
//      fits and the design is SATISFIABLE on width; the failure must be elsewhere.
//
// plusargs: +rel0= +relstep= +nframes= +ovr= (in-blank DPYADR override ce tick; -1 = off)
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_video_flip_window;
  import wolf_pkg::*;

  localparam int HA=400, HF=5, HS=43, HB=58;
  localparam int VA=254, VF=15, VS=3,  VB=17;
  localparam int HT=HA+HF+HS+HB;   // 506
  localparam int VT=VA+VF+VS+VB;   // 289
  localparam int FRAME_PIX=HT*VT;  // 146234
  localparam int PREFETCH_LINES=4;
  parameter  int SETTLE=128;
  localparam int COMMIT_LIMIT=VT-PREFETCH_LINES; // 285

  localparam [FB_ADDR_W-1:0] ROW_A = FB_ADDR_W'(19'h0FFF); // Open Ice DPYSTRT 000C
  localparam [FB_ADDR_W-1:0] ROW_B = FB_ADDR_W'(19'h00FD); // Open Ice DPYSTRT F02C

  logic clk=0; always #6.25 clk=~clk;   // 80 MHz
  logic rst=1;
  int   cediv=0;
  always @(posedge clk) cediv <= (cediv==9)?0:cediv+1;
  wire  ce_pix = (cediv==0);

  int rel0=15000, relstep=50, nframes=24, ovr=2000;
  int frame=0, pixcnt=0;
  logic vbs=0;

  // release offset for THIS frame
  int rel_now;
  assign rel_now = rel0 + frame*relstep;

  // wr_busy: high from the VSBLNK pulse, released rel_now ce ticks later, low after.
  // Stands for wolf_video_top.sv:58 render_busy = wr_busy || blit_busy.
  wire wr_busy = (pixcnt < rel_now);

  always @(posedge clk) begin
    if (rst) begin pixcnt<=0; vbs<=0; end
    else if (ce_pix) begin
      if (pixcnt==FRAME_PIX-1) begin pixcnt<=0; vbs<=1; end
      else begin pixcnt<=pixcnt+1; vbs<=0; end
    end
  end

  logic [FB_ADDR_W-1:0] disp_row0 = ROW_A;
  logic page_sel=0;
  always @(posedge clk) if (!rst && ce_pix && ovr>=0 && pixcnt==ovr) begin
    page_sel  <= ~page_sel;
    disp_row0 <= page_sel ? ROW_A : ROW_B;
  end

  logic [FB_ADDR_W-1:0] active_row0, vram_raddr;
  logic [14:0] pal_raddr; logic [7:0] r,g,b;
  logic hs_o,vs_o,hb_o,vb_o,de_o,virq;

  wolf_video #(
    .H_ACT(HA), .H_FP(HF), .H_SYNC(HS), .H_BP(HB),
    .V_ACT(VA), .V_FP(VF), .V_SYNC(VS), .V_BP(VB),
    .FLIP_SETTLE_CYCLES(SETTLE), .FLIP_PREFETCH_LINES(PREFETCH_LINES),
    .USE_TMS_RASTER_SYNC(1)
  ) dut (
    .clk(clk), .rst(rst), .ce_pix(ce_pix), .raster_vblank_start(vbs),
    .disp_row0(disp_row0), .wr_busy(wr_busy),
    .active_row0(active_row0), .vram_raddr(vram_raddr), .vram_rdata(16'h0000),
    .pal_raddr(pal_raddr), .pal_rdata(16'h0000),
    .vid_r(r), .vid_g(g), .vid_b(b), .hsync(hs_o), .vsync(vs_o),
    .hblank(hb_o), .vblank(vb_o), .de(de_o), .vblank_irq(virq)
  );

  // commit term exactly as written at wolf_video.sv:176
  wire commit_term = (dut.vc >= VA) && (dut.vc < COMMIT_LIMIT);

  logic [FB_ADDR_W-1:0] active_q=0;
  int win_ticks=0, win_first=-1, win_last=-1;
  int f_commits=0, f_commit_pix=-1, f_commit_vc=-1;
  int best_rel=-1;
  int frames_reported=0;

  always @(posedge clk) if (!rst && ce_pix) begin
    active_q <= active_row0;
    if (commit_term) begin
      win_ticks <= win_ticks + 1;
      if (win_first < 0) win_first = pixcnt;
      win_last = pixcnt;
    end
    if (active_row0 !== active_q) begin
      f_commits <= f_commits + 1;
      f_commit_pix = pixcnt;
      f_commit_vc  = dut.vc;
    end
    if (vbs && frame > 0) begin
      $display("frame %0d rel=%0d : commits=%0d commit_pix=%0d commit_vc=%0d | window_ticks=%0d first_pix=%0d last_pix=%0d",
               frame, rel_now, f_commits, f_commit_pix, f_commit_vc,
               win_ticks, win_first, win_last);
      if (f_commits > 0 && rel_now > best_rel) best_rel = rel_now;
      frames_reported = frames_reported + 1;
      f_commits <= 0; f_commit_pix = -1; f_commit_vc = -1;
      win_ticks <= 0; win_first = -1; win_last = -1;
    end
    if (vbs) frame <= frame + 1;
    if (frame > nframes) begin
      $display("== SUMMARY ==");
      $display("H_TOTAL=%0d V_TOTAL=%0d FLIP_COMMIT_LIMIT=%0d FLIP_SETTLE=%0d", HT, VT, COMMIT_LIMIT, SETTLE);
      $display("largest rel (ce ticks of sustained busy after VSBLNK) that still committed: %0d", best_rel);
      $finish;
    end
  end

  initial begin
    if ($value$plusargs("rel0=%d", rel0)) ;
    if ($value$plusargs("relstep=%d", relstep)) ;
    if ($value$plusargs("nframes=%d", nframes)) ;
    if ($value$plusargs("ovr=%d", ovr)) ;
    repeat (40) @(posedge clk);
    rst <= 0;
    #4000ms;
    $display("TIMEOUT");
    $finish;
  end
endmodule
`default_nettype wire
