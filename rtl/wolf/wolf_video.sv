// wolf_video.sv — Midway Wolf-unit (UMK3 / T-unit) video scanout: frame buffer
// -> palette -> RGB888. FORK of yunit/yunit_video.sv.
//
// Gospel (vendored MAME, cited file:line):
//   Pixel/scanout — midway/midtunit_v.cpp scanline_update :846-855
//     src = &m_local_videoram[(params->rowaddr << 9) & 0x3fe00];
//     int coladdr = params->coladdr << 1;
//     for (x = heblnk; x < hsblnk; x++) dest[x] = src[coladdr++ & 0x1ff] & 0x7fff;
//   The IND16 dest holds the 15-bit PALETTE INDEX (& 0x7fff). palette->RGB is
//   done by the palette device at output.
//   Palette — midway/midwunit.cpp:643 : PALETTE(... xRGB_555 ...) 32768 entries;
//     :122-ish palette_device::write16, standard MAME xRGB-1555. Conversion =
//     pal5bit replicate (R={c[14:10],c[14:12]} etc.), done here by
//     wolf_pkg::rgb555_to_888.
//
// *** THE WOLF DELTA vs Y-unit *** (measured 2026-07-06, see wolf_video header
// in project notes): the framebuffer 16-bit word DIRECTLY indexes the 32768-entry
// palette as a 15-bit index — there is NO 6-bit pen fold (Y-unit's pen_map6 is
// DROPPED). So pal_raddr = vram_rdata[14:0] (widened 12->15 bits). Everything
// else in the scanout pixel/palette pipeline is IDENTICAL to Y-unit:
//   vram_raddr = (rowaddr<<9)&0x3fe00 + (x & 0x1ff)   (512-col wrap)
//   with rowaddr = base_row + scanline (the 34010's +1/line DPYADR progression).
//
// Raster ownership: on the Wolf unit the TMS34010 OWNS the display timing (MAME
// registers TMS340X0_SCANLINE_IND16_CB with the 34010; midwunit.cpp:647
// set_raw(8_MHz, 506,101,501,289,20,274) "from TMS340 registers"). Unlike Smash
// T.V. (external timing), the geometry here is the programmed 34010 regs. This
// block owns the free-running raster (H/V counters) to that geometry and takes
// the per-frame display base as an INPUT so the game's DOUBLE-BUFFER swap
// (DPYSTRT 0xFFFC<->0xEFFC => base row 0<->256, ~54 swaps/s) drives it.
//
// Two external-register read stages (vram_rdata, pal_rdata) + one output reg =
// 3 pipeline stages; de/sync are delayed by 3 to stay aligned with the color.

`default_nettype none

module wolf_video
  import wolf_pkg::*;
#(
  // Timing = MAME 0.280 midwunit set_raw (midwunit.cpp:647), which the comment
  // there notes is literally the programmed TMS340 regs (readback-confirmed):
  //   pixclock 8 MHz, htotal 506, hbend(heblnk) 101, hbstart(hsblnk) 501,
  //   vtotal 289, vbend(veblnk) 20, vbstart(vsblnk) 274.
  //   => active 400x254; refresh 8e6/(506*289) = 54.707 Hz.
  // FP/SYNC/BP are the faithful split from the 34010 H/VESYNC regs (HESYNC=43,
  // VESYNC=3); H_BP/V_BP fall out as 0 because sync wraps to exactly active-start.
  // The exact FP/SYNC/BP split is COSMETIC for the pixel path (only active/DE
  // pixels carry palette color); active window + col wrap are what matter.
  parameter int H_ACT  = 400,   // visible pixels (HSBLNK-HEBLNK = 501-101); VRAM 512 cols, 0..399 shown
  parameter int H_FP   = 48,    // 506 - 400 active = 106 blank; FP=HESYNC_remap-H_ACT
  parameter int H_SYNC = 58,
  parameter int H_BP   = 0,
  parameter int V_ACT  = 254,   // visible lines (VSBLNK-VEBLNK = 274-20)
  parameter int V_FP   = 18,    // 289 - 254 active = 35 blank
  parameter int V_SYNC = 17,
  parameter int V_BP   = 0
)(
  input  logic        clk,
  input  logic        rst,
  input  logic        ce_pix,       // pixel-clock enable

  // Per-frame display base row (the 34010 DPYSTRT-derived rowaddr base). The
  // integration point computes base = (DPYSTRT ^ 0xfffc) >> 4 (get_display_params,
  // tms34010.cpp:1150-1152; DPYCTL bit10=0 so the XOR is active). Measured to be
  // only 0 (buffer A) or 256 (buffer B) — the double-buffer swap. Latched at the
  // start of each vertical blank so it is stable for the whole frame.
  input  logic [FB_ADDR_W-1:0] disp_row0,

  // Frame-buffer read (registered, 1-clk latency): word address -> videoram word.
  output logic [FB_ADDR_W-1:0] vram_raddr,
  input  logic [15:0]          vram_rdata,
  // Palette read (registered, 1-clk latency): 15-bit index -> xRGB1555.
  output logic [14:0]          pal_raddr,
  input  logic [15:0]          pal_rdata,

  // Video output (aligned with the 3-stage pipeline).
  output logic [7:0]  vid_r, vid_g, vid_b,
  output logic        hsync, vsync,
  output logic        hblank, vblank,
  output logic        de,
  output logic        vblank_irq    // 1-clk pulse at start of vertical blank
);

  localparam int H_TOTAL = H_ACT + H_FP + H_SYNC + H_BP;
  localparam int V_TOTAL = V_ACT + V_FP + V_SYNC + V_BP;

  // ---- raster counters (stage 0) ---------------------------------------
  logic [11:0] hc, vc;
  logic        s0_de, s0_hs, s0_vs, s0_hb, s0_vb;
  logic [11:0] s0_x, s0_y;

  // per-frame latched display base (double-buffer). Latch at the entry to vblank
  // (same instant vblank_irq pulses) so the whole visible frame uses one base,
  // exactly as the 34010 loads DPYADR<-DPYSTRT at VSBLNK (tms34010.cpp:1030-1035).
  logic [FB_ADDR_W-1:0] base_row;

  always_ff @(posedge clk) begin
    if (rst) begin
      hc <= '0; vc <= '0; vblank_irq <= 1'b0; base_row <= '0;
    end else if (ce_pix) begin
      vblank_irq <= 1'b0;
      if (hc == H_TOTAL-1) begin
        hc <= '0;
        if (vc == V_TOTAL-1) vc <= '0;
        else begin
          vc <= vc + 12'd1;
          if (vc == V_ACT-1) begin
            vblank_irq <= 1'b1;         // entering vblank
            base_row   <= disp_row0;    // latch the frame's display base here
          end
        end
      end else hc <= hc + 12'd1;
    end
  end

  // active-region flags + pixel (x,y) at stage 0
  always_comb begin
    s0_x  = hc;
    s0_y  = vc;
    s0_de = (hc < H_ACT) && (vc < V_ACT);
    s0_hb = (hc >= H_ACT);
    s0_vb = (vc >= V_ACT);
    // sync sits after the front porch
    s0_hs = (hc >= H_ACT + H_FP) && (hc < H_ACT + H_FP + H_SYNC);
    s0_vs = (vc >= V_ACT + V_FP) && (vc < V_ACT + V_FP + V_SYNC);
  end

  // frame-buffer address: ((rowaddr<<9) & 0x3fe00) + (x & 0x1ff).
  // This is exactly midtunit_v.cpp:848 src = &videoram[(rowaddr<<9)&0x3fe00] with
  // rowaddr = base_row + scanline (the measured +1-per-line DPYADR progression)
  // and the src[coladdr++ & 0x1ff] 512-col wrap (:854). FB_ROWSHIFT=9.
  // The & 0x3fe00 mask is transcribed VERBATIM from :848 — it drops rowaddr bits
  // >= 9 (rowaddr >= 0x200), so the row base wraps within the first 0x3fe00 words
  // of videoram. On UMK3 the game only programs base 0 / 256 (both < 0x200) so the
  // mask is a no-op in normal play, but MAME masks unconditionally and we match it
  // (cross-validated against the Python golden model, mask-truncation vectors).
  assign vram_raddr = FB_ADDR_W'((((base_row + s0_y) << FB_ROWSHIFT) & 32'h3fe00)
                                 + (s0_x & 12'h1ff));

  // Three register stages from s0: vram_rdata (external BRAM), pal_rdata
  // (external BRAM), and the vid_* output register. Delay control signals by 3.
  logic s1_de,s1_hs,s1_vs,s1_hb,s1_vb;
  logic s2_de,s2_hs,s2_vs,s2_hb,s2_vb;
  always_ff @(posedge clk) begin
    if (rst) begin
      s1_de<=0;s1_hs<=0;s1_vs<=0;s1_hb<=0;s1_vb<=0;
      s2_de<=0;s2_hs<=0;s2_vs<=0;s2_hb<=0;s2_vb<=0;
    end else if (ce_pix) begin
      s1_de<=s0_de; s1_hs<=s0_hs; s1_vs<=s0_vs; s1_hb<=s0_hb; s1_vb<=s0_vb;
      s2_de<=s1_de; s2_hs<=s1_hs; s2_vs<=s1_vs; s2_hb<=s1_hb; s2_vb<=s1_vb;
    end
  end

  // WOLF DELTA: the VRAM word IS the 15-bit palette index (midtunit_v.cpp:854
  // dest = src[...] & 0x7fff). No pen_map6 fold. Widened pal_raddr 12 -> 15 bits.
  assign pal_raddr = vram_rdata[14:0];              // stage: direct index (comb)

  logic [23:0] rgb;
  assign rgb = rgb555_to_888(pal_rdata);            // stage: xRGB1555 -> 888 (comb)

  // ---- final output register (aligned with s2_*) -----------------------
  always_ff @(posedge clk) begin
    if (rst) begin
      de<=0; hsync<=0; vsync<=0; hblank<=0; vblank<=0;
      vid_r<=0; vid_g<=0; vid_b<=0;
    end else if (ce_pix) begin
      de<=s2_de; hsync<=s2_hs; vsync<=s2_vs; hblank<=s2_hb; vblank<=s2_vb;
      vid_r <= s2_de ? rgb[23:16] : 8'h00;
      vid_g <= s2_de ? rgb[15:8]  : 8'h00;
      vid_b <= s2_de ? rgb[7:0]   : 8'h00;
    end
  end

endmodule

`default_nettype wire
