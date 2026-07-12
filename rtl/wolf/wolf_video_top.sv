// wolf_video_top.sv — Wolf-unit (UMK3) video subsystem. FORK of yunit_video_top.sv.
//
// Combines wolf_video (VRAM word -> 15-bit palette index -> RGB, 34010-programmed
// raster) with yunit_scanline (double-buffered VRAM line fetch over the SDRAM scan_*
// channel; REUSED verbatim). yunit_scanline transparently serves wolf_video's
// per-pixel 1-clk vram_raddr from the scan channel — this wrapper is the SEAM the
// EMU-TOP plan flags as the primary integration risk (Gate 2).
//
// Deltas vs Y-unit (yunit_video_top):
//   - wolf_video (not yunit_video): 15-bit pal_raddr (NO pen_map6 fold), 400x254 timing.
//   - disp_row0 is a live INPUT (the 34010 DPYSTRT double-buffer base, 0 or 256),
//     passed straight to wolf_video which latches it per-frame.
//   - scan_addr stays [17:0] for the first flash (SDRAM VRAM path); the display reads
//     rows 0..509 which fit 18 bits. (Widens to [18:0] only in the DDR3 VRAM phase.)
//
// FIRST-FLASH NOTE: the emu ties disp_row0=0 (single buffer), so the scanline's
// static FIRST_ROW=0 matches wolf_video's base 0. When the DPYSTRT double-buffer is
// wired (disp_row0=256), yunit_scanline needs a DYNAMIC first_row = disp_row0 (cf. the
// STV DPYSTRT fix) or the top line of buffer-B frames reloads a line late — deferred
// with the double-buffer per EMU-TOP-REALIZATION-PLAN.md.
`timescale 1ns/1ps
`default_nettype none
module wolf_video_top
  import wolf_pkg::*;
#(
  parameter int H_ACT=400, H_FP=5, H_SYNC=43, H_BP=58,
  parameter int V_ACT=254, V_FP=15, V_SYNC=3, V_BP=17,
  parameter logic [11:0] COL_TAP=56,   // DPYTAP<<1 (wolf_video.sv); NCOL must cover [COL_TAP,COL_TAP+H_ACT)
  parameter int NCOL=400        // entries to prefetch per row (>= visible cols H_ACT)
)(
  input  logic        clk,
  input  logic        rst,
  input  logic        ce_pix,
  input  logic [FB_ADDR_W-1:0] disp_row0,   // 34010 DPYSTRT-derived display base row (0 for first flash)
  input  logic        wr_busy,              // VRAM write path draining -> gate the double-buffer flip
  // palette read (15-bit index -> xRGB1555, to the emu's palette BRAM; 1-clk registered)
  output logic [14:0] pal_raddr,
  input  logic [15:0] pal_rdata,
  // SDRAM scanout read channel (to the arbiter / vram backend)
  output logic        scan_req,
  output logic [18:0] scan_addr,
  input  logic [15:0] scan_data,
  input  logic        scan_ack,
  // video output
  output logic [7:0]  vid_r, vid_g, vid_b,
  output logic        hsync, vsync, hblank, vblank, de,
  output logic        vblank_irq
);
  // wolf_video <-> yunit_scanline per-pixel VRAM read
  logic [FB_ADDR_W-1:0] vram_raddr; logic [15:0] vram_rdata;
  logic vblank_i;

  wolf_video #(
    .H_ACT(H_ACT), .H_FP(H_FP), .H_SYNC(H_SYNC), .H_BP(H_BP),
    .V_ACT(V_ACT), .V_FP(V_FP), .V_SYNC(V_SYNC), .V_BP(V_BP),
    .COL_TAP(COL_TAP)
  ) u_video (
    .clk(clk), .rst(rst), .ce_pix(ce_pix), .disp_row0(disp_row0), .wr_busy(wr_busy),
    .vram_raddr(vram_raddr), .vram_rdata(vram_rdata),
    .pal_raddr(pal_raddr), .pal_rdata(pal_rdata),
    .vid_r(vid_r), .vid_g(vid_g), .vid_b(vid_b),
    .hsync(hsync), .vsync(vsync), .hblank(hblank), .vblank(vblank_i), .de(de),
    .vblank_irq(vblank_irq));
  assign vblank = vblank_i;

  yunit_scanline #(.FB_ADDR_W(FB_ADDR_W), .NCOL(NCOL), .FIRST_ROW(0)) u_scan (
    .clk(clk), .rst(rst), .ce_pix(ce_pix), .vblank(vblank_i),
    .vram_raddr(vram_raddr), .vram_rdata(vram_rdata),
    .scan_req(scan_req), .scan_addr(scan_addr), .scan_data(scan_data), .scan_ack(scan_ack));
endmodule
`default_nettype wire
