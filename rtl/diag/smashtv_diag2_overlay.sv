// smashtv_diag2_overlay.sv — BOOT INSTRUMENT overlay (paired with +define+DIAG_BOOT).
//
// The SDRAM loopback diagnostic proved SDRAM read/write works on silicon, yet the REAL
// core still boots black + coin-dead. So the failure is in the core's USE of SDRAM (the
// arbiter/adapter/CDC/CPU path), not the SDRAM I/O. This overlay runs the REAL yunit_top
// but replaces its video with a boot-state readout, driven from a raster on the raw reset
// (NOT core_rst) so it shows even when the core is wedged. One flash bisects the boot:
//
//   band 0 : color bars                (video/clock sanity — independent of the core)
//   band 1 : sdram_ready               green = SDRAM power-up init completed
//   band 2 : ~ioctl_download           green = ROM download finished (not stuck)
//   band 3 : unp_done                  green = gfx unpack finished (core-release gate)
//   band 4 : ~core_rst                 green = THE CORE LEFT RESET  <-- key
//   band 5 : cpu_req live              green = the CPU is asserting mem_req (it's alive)
//   band 6 : mem_ack live              green = memsys/arbiter is ACKing the CPU
//   band 7 : pc live                   green = the program counter is advancing (executing)
//
// Reading the column tells us exactly where it dies:
//   b4 red                         -> held in reset; b1-b3 say which gate is stuck
//   b4 green, b5 red               -> released but CPU not requesting -> clk_cpu / CPU wedge
//   b5 green, b6 red               -> CPU requests but memory never acks -> arbiter/adapter path
//   b6 green, b7 red               -> memory serves but PC stuck -> bad fetch data / loop
//   all green                      -> CPU running; black is video/palette (different bug)
// A moving white column = raster live. "live" = signal active within ~175 ms.
`default_nettype none
module smashtv_diag2_overlay
#(
  parameter int H_ACT=410, H_FP=6,  H_SYNC=40, H_BP=50,
  parameter int V_ACT=256, V_FP=13, V_SYNC=8,  V_BP=12
)(
  input  logic        clk,          // clk_sys
  input  logic        ce_pix,
  input  logic        rst,          // raw reset (PLL-lock / OSD reset) — NOT core_rst
  // boot-state taps from the real core
  input  logic        core_rst,
  input  logic        sdram_ready,
  input  logic        unp_done,
  input  logic        ioctl_download,
  input  logic        cpu_req,
  input  logic        mem_ack,
  input  logic [31:0] pc,
  input  logic        illegal,
  // video out (feeds arcade_video in place of the core)
  output logic [7:0]  vid_r, vid_g, vid_b,
  output logic        hsync, vsync, hblank, vblank, de
);
  localparam int H_TOTAL = H_ACT + H_FP + H_SYNC + H_BP;
  localparam int V_TOTAL = V_ACT + V_FP + V_SYNC + V_BP;
  localparam [23:0] LIVE = 24'hFFFFFF;   // ~175 ms activity window @96 MHz

  // ---- liveness detectors (activity resets a decrementing timer) --------------
  logic [31:0] pc_q, pc_qq;
  logic [23:0] pc_t, req_t, ack_t;
  logic        req_q, ack_q;
  always_ff @(posedge clk) begin
    if (rst) begin
      pc_t<=0; req_t<=0; ack_t<=0; pc_q<=0; pc_qq<=0; req_q<=0; ack_q<=0;
    end else begin
      pc_q <= pc; pc_qq <= pc_q;        // 2-FF sample of the clk_cpu-domain PC
      req_q <= cpu_req; ack_q <= mem_ack;
      pc_t  <= (pc_qq != pc_q) ? LIVE : (pc_t  ? pc_t  - 24'd1 : 24'd0);
      req_t <= cpu_req         ? LIVE : (req_t ? req_t - 24'd1 : 24'd0);
      ack_t <= mem_ack         ? LIVE : (ack_t ? ack_t - 24'd1 : 24'd0);
    end
  end
  wire pc_live  = (pc_t  != 0);
  wire req_live = (req_t != 0);
  wire ack_live = (ack_t != 0);

  // ---- raster (raw reset, so it runs even if the core is wedged) --------------
  logic [11:0] hc, vc; logic [23:0] frame;
  always_ff @(posedge clk) begin
    if (rst) begin hc<=0; vc<=0; frame<=0; end
    else if (ce_pix) begin
      if (hc==H_TOTAL-1) begin
        hc<=0;
        if (vc==V_TOTAL-1) begin vc<=0; frame<=frame+24'd1; end else vc<=vc+12'd1;
      end else hc<=hc+12'd1;
    end
  end
  wire s0_de = (hc<H_ACT) && (vc<V_ACT);
  wire s0_hb = (hc>=H_ACT);
  wire s0_vb = (vc>=V_ACT);
  wire s0_hs = (hc>=H_ACT+H_FP) && (hc<H_ACT+H_FP+H_SYNC);
  wire s0_vs = (vc>=V_ACT+V_FP) && (vc<V_ACT+V_FP+V_SYNC);

  // band index 0..7 by vertical eighths
  localparam int VE = V_ACT/8;
  wire [2:0] band = (vc <   VE) ? 3'd0 : (vc < 2*VE) ? 3'd1 : (vc < 3*VE) ? 3'd2 :
                    (vc < 4*VE) ? 3'd3 : (vc < 5*VE) ? 3'd4 : (vc < 6*VE) ? 3'd5 :
                    (vc < 7*VE) ? 3'd6 : 3'd7;

  // per-band "good" (green) condition; band 0 is color bars (handled separately)
  logic good;
  always_comb begin
    case (band)
      3'd1: good = sdram_ready;
      3'd2: good = ~ioctl_download;
      3'd3: good = unp_done;
      3'd4: good = ~core_rst;
      3'd5: good = req_live;
      3'd6: good = ack_live;
      default: good = pc_live;      // band 7
    endcase
  end

  // color bars for band 0
  localparam int HE = H_ACT/8;
  logic [7:0] cbr,cbg,cbb;
  wire [2:0] barx = (hc <   HE) ? 3'd0 : (hc < 2*HE) ? 3'd1 : (hc < 3*HE) ? 3'd2 :
                    (hc < 4*HE) ? 3'd3 : (hc < 5*HE) ? 3'd4 : (hc < 6*HE) ? 3'd5 :
                    (hc < 7*HE) ? 3'd6 : 3'd7;
  always_comb case (barx)
    3'd0: {cbr,cbg,cbb}={8'hFF,8'hFF,8'hFF};
    3'd1: {cbr,cbg,cbb}={8'hFF,8'hFF,8'h00};
    3'd2: {cbr,cbg,cbb}={8'h00,8'hFF,8'hFF};
    3'd3: {cbr,cbg,cbb}={8'h00,8'hFF,8'h00};
    3'd4: {cbr,cbg,cbb}={8'hFF,8'h00,8'hFF};
    3'd5: {cbr,cbg,cbb}={8'hFF,8'h00,8'h00};
    3'd6: {cbr,cbg,cbb}={8'h00,8'h00,8'hFF};
    default:{cbr,cbg,cbb}={8'h20,8'h20,8'h20};
  endcase

  wire live_col = (hc == frame[8:0]);   // moving liveness column
  wire illmark  = illegal && (vc[2:0]==3'd0);  // faint red dither if illegal-opcode ever

  always_ff @(posedge clk) if (ce_pix) begin
    de<=s0_de; hsync<=s0_hs; vsync<=s0_vs; hblank<=s0_hb; vblank<=s0_vb;
    if (!s0_de)          begin vid_r<=0; vid_g<=0; vid_b<=0; end
    else if (band==3'd0) begin vid_r<=cbr; vid_g<=cbg; vid_b<=cbb; end
    else if (live_col)   begin vid_r<=8'hFF; vid_g<=8'hFF; vid_b<=8'hFF; end
    else begin
      // green = good, red = bad; a thin bright line at each band top for readability
      vid_r <= good ? 8'h00 : 8'hC0;
      vid_g <= good ? 8'hC0 : 8'h00;
      vid_b <= 8'h00;
    end
  end
endmodule
`default_nettype wire
