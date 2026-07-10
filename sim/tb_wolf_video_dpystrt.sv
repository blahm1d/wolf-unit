// tb_wolf_video_dpystrt.sv — discriminating gate for the DPYSTRT double-buffer swap
// (P0024 consumer). The cab symptom it closes: attract demo-fight shows the arena but
// NO FIGHTERS — the game draws sprites into the back page and flips DPYSTRT
// 0xFFFC<->0xEFFC per frame (base row 0<->256, wolf_video.sv:30), while wolf_top
// hardwired disp_row0=0, so scanout showed one page forever.
//
// GATE: drive wolf_video with the game's exact cadence — dpystrt flipped once per
// frame (mid-frame, like a CPU write) — through the SAME conversion wolf_top now
// uses: disp_row0 = (dpystrt ^ 0xfffc) >> 4. Assert per frame:
//   (1) mid-frame vram_raddr row-base == the base LATCHED at this frame's vblank
//       entry (not the live mid-frame value — latch semantics),
//   (2) the base ALTERNATES 0 <-> 0x20000 ((256<<9) & 0x3fe00) across frames.
// MUTATE=1 (runner) reverts the consumer to the shipped bug (disp_row0 tied 0 by
// forcing dpystrt constant) — the TB MUST FAIL (base never alternates).
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_video_dpystrt;
  import wolf_pkg::*;
  localparam int H_ACT=400, H_FP=5, H_SYNC=43, H_BP=58;
  localparam int V_ACT=254, V_FP=15, V_SYNC=3, V_BP=17;
  localparam int H_TOTAL = H_ACT+H_FP+H_SYNC+H_BP;   // 506
  localparam int V_TOTAL = V_ACT+V_FP+V_SYNC+V_BP;   // 289

  logic clk = 0;  always #5 clk = ~clk;
  logic ce_cnt2 = 0;  always @(posedge clk) ce_cnt2 <= ~ce_cnt2;   // ce_pix = /2 (ratio-free TB)
  wire  ce_pix = ce_cnt2;
  logic rst = 1;

  logic [15:0] dpystrt;
`ifdef DPYSTRT_MUTANT
  wire  [18:0] disp_row0 = 19'd0;                          // the shipped bug (hardwired page 0)
`else
  wire  [18:0] disp_row0 = 19'((dpystrt ^ 16'hfffc) >> 4); // wolf_top's exact conversion
`endif

  wire [18:0] vram_raddr;
  wire [14:0] pal_raddr;
  wire [7:0]  r,g,b;  wire hs,vs,hb,vb,de,virq;
  wolf_video #(.H_ACT(H_ACT),.H_FP(H_FP),.H_SYNC(H_SYNC),.H_BP(H_BP),
               .V_ACT(V_ACT),.V_FP(V_FP),.V_SYNC(V_SYNC),.V_BP(V_BP)) dut (
    .clk(clk), .rst(rst), .ce_pix(ce_pix), .disp_row0(disp_row0),
    .vram_raddr(vram_raddr), .vram_rdata(16'h0000),
    .pal_raddr(pal_raddr), .pal_rdata(16'h0000),
    .vid_r(r), .vid_g(g), .vid_b(b),
    .hsync(hs), .vsync(vs), .hblank(hb), .vblank(vb), .de(de), .vblank_irq(virq));

  int errors = 0;
  logic [18:0] expect_base;
  logic [18:0] seen_base;
  logic        vb_q = 1;
  int          frame = 0;
  logic        checked;

  initial begin
    dpystrt = 16'hFFFC;                       // page A first (base row 0)
    repeat (8) @(posedge clk);
    rst <= 0;

    // run 6 frames; flip DPYSTRT mid-frame (like the game's CPU write timing)
    for (frame = 0; frame < 6; frame++) begin
      // wait for vblank ENTRY (vblank_irq pulse) = the latch instant
      do @(posedge clk); while (!virq);
      expect_base = disp_row0;                // what the latch must have captured
      checked = 0;
      // flip DPYSTRT mid-vblank (the game writes it during blank for the NEXT frame);
      // the latch already fired, so THIS frame must keep expect_base
      repeat (2000) @(posedge clk);
      dpystrt = (dpystrt == 16'hFFFC) ? 16'hEFFC : 16'hFFFC;
      // sample mid-frame: wait for the VISIBLE period (vblank is ~35k clks and
      // vram_raddr still shows the previous frame's prefetch during blank), then
      // ~20 lines in, at an active-display pixel (latch semantics: must still use
      // expect_base even though the live dpystrt already flipped)
      do @(posedge clk); while (vb);          // vblank end -> visible frame start
      repeat (20*H_TOTAL*2) @(posedge clk);   // ~20 visible lines (ce=/2: 2 clk/px)
      do @(posedge clk); while (!de);         // sample at an active pixel
      seen_base = vram_raddr & 19'h60000;     // rows>=256 -> bit 17 set ((256+y)<<9)
      if (seen_base !== ((expect_base << 9) & 19'h60000)) begin
        $display("FAIL frame %0d: vram_raddr base %05X, latched disp_row0 %05X (expect base %05X)",
                 frame, seen_base, expect_base, (expect_base<<9)&19'h60000);
        errors++;
      end else begin
        $display("ok: frame %0d base=%05X (dpystrt live=%04X)", frame, seen_base, dpystrt);
      end
    end

    // (2) alternation: BOTH pages must have been scanned within the 6 flipped frames.
    // The per-frame check alone is self-consistent under a tied-off consumer (expect
    // and seen both stuck at 0), so this is the mutation-killing condition.
    if (!(seen0 && seen256)) begin
      $display("RESULT: FAIL — only one display page ever scanned (seen0=%b seen256=%b): the shipped single-buffer bug", seen0, seen256);
      errors++;
    end
    if (errors == 0)
      $display("PASS: tb_wolf_video_dpystrt (latch timing + double-buffer alternation)");
    else
      $display("RESULT: %0d error(s)", errors);
    $finish;
  end

  // alternation tracker (consumed by the verdict above): which pages ever got scanned
  logic seen0 = 0, seen256 = 0;
  always @(posedge clk) if (!rst && de) begin
    if ((vram_raddr & 19'h60000) == 19'h00000) seen0   <= 1'b1;
    if ((vram_raddr & 19'h60000) == 19'h20000) seen256 <= 1'b1;
  end

  initial begin repeat (12_000_000) @(posedge clk); $display("RESULT: FAIL timeout"); $finish; end
endmodule
`default_nettype wire
