// tb_wolf_video_flip_replay.sv -- THE ANCHORED FLIP GATE.
//
// Replays a CAPTURED REAL trace into the REAL wolf_video flip FSM at the REAL
// VSBLNK phase, over >=8 consecutive Open Ice frames, and counts commits/frame.
//
// Nothing in this bench is synthetic:
//   raster_vblank_start <- the exact TMS34010 VSBLNK edges measured by
//                          sim/capture_openice_flip_phase.lua
//                          (screen:time_until_vblank_start, 80 MHz cycles)
//   disp_row0           <- the captured DPYADR writes, base=(DPYADR^0xfffc)>>4
//                          (tms34010.cpp:1150-1152, cited wolf_video.sv:88-91)
//   wr_busy             <- the REAL render_busy = wr_busy||blit_busy RLE
//                          measured by sim/tb_render_busy_probe.sv off
//                          stv_vram_ddr_top.wr_busy and wolf_dma.busy, i.e.
//                          exactly the predicate wolf_video_top.sv:58 forms.
//                          NOT a home-grown quiescence predicate.
// All three live on ONE 80 MHz timebase; alignment is done in
// sim/gen_wolf_flip_replay_stim.py (see its header) -- NO raster-origin sweep.
//
// DUT config = the exact cab config, wolf_top.sv:517-527.
//
// COMMIT DEADLINE, derived from the FSM at wolf_video.sv:150-181 (ce_pix domain,
// tick 0 = the frame_start tick):
//   frame_start sets hc=H_ACT+H_FP=405, vc=V_ACT-1=253, flip_wait_drain<=wr_busy,
//   flip_settle<=128.  s0_vb (vc>=254) becomes true 101 ticks later; vc<285 holds
//   until tick 101+31*506 = 15787.  If the first tick with wr_busy==0 is d, the
//   settle burns d+1..d+128 and the commit tick is d+129.  So
//        COMMIT  <=>  d + 129 <= 15787   <=>   d <= 15658 ce ticks.
//
// This bench makes NO RTL change.  wolf_video.sv is SHARED by six titles.
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_video_flip_replay;
  import wolf_pkg::*;

  // ---- exact cab geometry (wolf_video.sv:57-68 defaults, wolf_top.sv:517-527)
  localparam int HA=400, HF=5, HS=43, HB=58;
  localparam int VA=254, VF=15, VS=3,  VB=17;
  localparam int HT=HA+HF+HS+HB;                 // 506
  localparam int VT=VA+VF+VS+VB;                 // 289
  localparam int PREFETCH_LINES=4;
  localparam int SETTLE=128;
  localparam int COMMIT_LIMIT=VT-PREFETCH_LINES; // 285
  localparam int DEADLINE_TICKS = 101 + (COMMIT_LIMIT-VA)*HT - (SETTLE+1); // 15658

  localparam int MAXVS=64, MAXRB=200000, MAXDPY=4096;

  logic clk=0; always #6.25 clk=~clk;            // 80 MHz
  logic rst=1;
  int   cediv=0;
  always @(posedge clk) if (!rst) cediv <= (cediv==9)?0:cediv+1;
  wire  ce_pix = (cediv==0);

  // ---- captured stimulus -------------------------------------------------
  reg [63:0] vs_mem  [0:MAXVS-1];
  reg [63:0] rb_mem  [0:MAXRB-1];
  reg [63:0] dpy_mem [0:MAXDPY-1];
  int nvs=0, nrb=0, ndpy=0;
  int ivs=0, irb=0, idpy=0;
  longint cyc=0;

  string dir;
  int    mut_stretch = 0;   // coverage/mutation knob: extend every busy run by N clk
  int    nframes_run = 0;

  logic vbs=0;
  logic rb=0;
  logic [FB_ADDR_W-1:0] disp_row0 = '0;

  // ---- DUT: EXACT cab config --------------------------------------------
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
    .disp_row0(disp_row0), .wr_busy(rb),
    .active_row0(active_row0), .vram_raddr(vram_raddr), .vram_rdata(16'h0000),
    .pal_raddr(pal_raddr), .pal_rdata(16'h0000),
    .vid_r(r), .vid_g(g), .vid_b(b), .hsync(hs_o), .vsync(vs_o),
    .hblank(hb_o), .vblank(vb_o), .de(de_o), .vblank_irq(virq)
  );

  // ---- stimulus playback (clk domain, exact captured cycles) -------------
  longint rb_hold_until = -1;
  always @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;
    // render_busy level changes
    while (irb < nrb && longint'(rb_mem[irb][63:1]) <= cyc) begin
      if (rb_mem[irb][0]) begin
        rb <= 1'b1;
        rb_hold_until <= -1;
      end else if (mut_stretch > 0) begin
        rb_hold_until <= longint'(rb_mem[irb][63:1]) + mut_stretch;
      end else begin
        rb <= 1'b0;
      end
      irb = irb + 1;   // blocking: the while condition must advance
    end
    if (rb_hold_until >= 0 && cyc >= rb_hold_until) begin
      rb <= 1'b0;
      rb_hold_until <= -1;
    end
    // DPYADR -> disp_row0
    while (idpy < ndpy && longint'(dpy_mem[idpy][63:20]) <= cyc) begin
      disp_row0 <= FB_ADDR_W'(dpy_mem[idpy][19:0]);
      idpy = idpy + 1;   // blocking: the while condition must advance
    end
    // VSBLNK edge: raise, and let the next ce_pix consume it
    if (ce_pix && vbs) vbs <= 1'b0;
    if (ivs < nvs && longint'(vs_mem[ivs]) <= cyc) begin
      vbs  <= 1'b1;
      ivs  <= ivs + 1;
    end
  end

  // ---- per-frame verdict (ce_pix domain) ---------------------------------
  logic [FB_ADDR_W-1:0] active_q='0;
  logic armed_q=0, rb_q=1;
  int frame=-1, tick=0;
  int f_arms=0, f_commits=0, f_busy=0, f_ticks=0;
  int f_commit_vc=-1, f_commit_tick=-1, f_first_idle=-1;
  int total_commits=0, frames_with_commit=0, frames_done=0, min_commits=1<<30;
  logic [FB_ADDR_W-1:0] f_base_at_start='0;

  always @(posedge clk) if (!rst && ce_pix) begin
    if (vbs) begin
      if (frame >= 0) begin
        $display("frame %0d: commits=%0d arms=%0d commit_tick=%0d commit_vc=%0d base_row=%05h first_idle_tick=%0d (deadline %0d) busy_ce=%0d/%0d",
                 frame, f_commits, f_arms, f_commit_tick, f_commit_vc,
                 active_row0, f_first_idle, DEADLINE_TICKS, f_busy, f_ticks);
        total_commits      = total_commits + f_commits;
        frames_done        = frames_done + 1;
        if (f_commits > 0) frames_with_commit = frames_with_commit + 1;
        if (f_commits < min_commits) min_commits = f_commits;
      end
      frame        <= frame + 1;
      tick         <= 0;
      f_arms       <= 0; f_commits <= 0; f_busy <= 0; f_ticks <= 0;
      f_commit_vc   = -1; f_commit_tick = -1; f_first_idle = -1;
      f_base_at_start <= active_row0;
    end else begin
      tick    <= tick + 1;
      f_ticks <= f_ticks + 1;
      if (rb) f_busy <= f_busy + 1;
    end
    if (!rb && f_first_idle < 0 && frame >= 0) f_first_idle = vbs ? 0 : tick + 1;
    active_q <= active_row0;
    armed_q  <= dut.flip_armed;
    if (dut.flip_armed && !armed_q) f_arms <= f_arms + 1;
    if (active_row0 !== active_q) begin
      f_commits    <= f_commits + 1;
      f_commit_vc   = dut.vc;
      f_commit_tick = vbs ? 0 : tick + 1;
    end
  end

  string tag;
  initial begin
    if (!$value$plusargs("dir=%s", dir))          dir = "sim/build/flipreplay";
    if (!$value$plusargs("frames=%d", nframes_run)) nframes_run = 9;
    if (!$value$plusargs("mut=%d", mut_stretch))  mut_stretch = 0;
    if (!$value$plusargs("tag=%s", tag))          tag = "anchored";

    for (int i=0;i<MAXVS;i++)  vs_mem[i]  = 64'hffff_ffff_ffff_ffff;
    for (int i=0;i<MAXRB;i++)  rb_mem[i]  = 64'hffff_ffff_ffff_ffff;
    for (int i=0;i<MAXDPY;i++) dpy_mem[i] = 64'hffff_ffff_ffff_ffff;
    $readmemh({dir,"/fp_vs.hex"},  vs_mem);
    $readmemh({dir,"/fp_rb.hex"},  rb_mem);
    $readmemh({dir,"/fp_dpy.hex"}, dpy_mem);
    nvs=0;  while (nvs  < MAXVS  && vs_mem [nvs ] !== 64'hffff_ffff_ffff_ffff) nvs++;
    nrb=0;  while (nrb  < MAXRB  && rb_mem [nrb ] !== 64'hffff_ffff_ffff_ffff) nrb++;
    ndpy=0; while (ndpy < MAXDPY && dpy_mem[ndpy] !== 64'hffff_ffff_ffff_ffff) ndpy++;

    $display("=== FLIP REPLAY %0s : nvs=%0d nrb=%0d ndpy=%0d frames=%0d mut_stretch=%0d ===",
             tag, nvs, nrb, ndpy, nframes_run, mut_stretch);
    $display("=== DUT: 400x254 USE_TMS_RASTER_SYNC=1 FLIP_SETTLE=%0d PREFETCH=%0d COMMIT_LIMIT=%0d DEADLINE=%0d ce ticks ===",
             SETTLE, PREFETCH_LINES, COMMIT_LIMIT, DEADLINE_TICKS);
    if (nvs < nframes_run+1) begin
      $display("VERDICT %0s: INVALID -- only %0d VSBLNK edges for %0d frames", tag, nvs, nframes_run);
      $finish_and_return(2);
    end

    repeat (20) @(posedge clk);
    rst <= 1'b0;
    wait (frames_done >= nframes_run);
    $display("SUMMARY %0s: frames=%0d total_commits=%0d frames_with_commit=%0d min_commits_per_frame=%0d final_base_row=%05h",
             tag, frames_done, total_commits, frames_with_commit, min_commits, active_row0);
    if (frames_with_commit == 0)
      $display("VERDICT %0s: STARVED -- base_row PINNED at %05h for all %0d frames (flip starvation CONFIRMED)",
               tag, active_row0, frames_done);
    else if (frames_done - frames_with_commit >= 7)
      $display("VERDICT %0s: STARVED -- %0d/%0d frames missed the commit (>=7 => pinning)",
               tag, frames_done-frames_with_commit, frames_done);
    else if (frames_with_commit < frames_done)
      $display("VERDICT %0s: PARTIAL -- %0d/%0d frames missed the commit (stutter, NOT a pinned page)",
               tag, frames_done-frames_with_commit, frames_done);
    else
      $display("VERDICT %0s: HEALTHY -- every one of %0d frames committed", tag, frames_done);
    $finish;
  end

  initial begin
    #400000000;
    $display("VERDICT %0s: FAIL -- timeout (frames_done=%0d)", tag, frames_done);
    $finish_and_return(1);
  end
endmodule
`default_nettype wire
