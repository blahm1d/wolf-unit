`timescale 1ns/1ps
`default_nettype none

// Wolf-specific boundary regression for the core-side CRT Adjust stage.
//
// The native raster has only five pixels between active video and HSync.  The
// CRT Adjust line-reference pipeline consumes one of those pixels, so -4 is
// the most-negative coherent SYNCSHIFT setting.  This bench proves both safe
// position extremes across every universally safe non-expanding H-size
// setting. Invalid menu codes are also proved to fall back to neutral.
module tb_wolf_crt_adjust;
  localparam int HTOTAL = 506;
  localparam int VTOTAL = 289;
  localparam int HACT   = 400;
  localparam int VACT   = 254;
  localparam int HS_BEG = 405;
  localparam int HS_END = 448;
  localparam int VS_BEG = 269;
  localparam int VS_END = 272;
  localparam int SYS_PER_PIXEL = 10;
  localparam int SYS_PER_LINE  = HTOTAL * SYS_PER_PIXEL;

  logic clk = 1'b0;
  always #1 clk = ~clk;

  integer div = 0;
  integer sx = 0;
  integer sy = 0;
  wire ce_pix = (div == SYS_PER_PIXEL-1);

  wire hs_in = (sx >= HS_BEG) && (sx < HS_END);
  wire vs_in = (sy >= VS_BEG) && (sy < VS_END);
  wire hb_in = (sx >= HACT);
  wire vb_in = (sy >= VACT);

  always @(posedge clk) begin
    if (ce_pix) begin
      div <= 0;
      if (sx == HTOTAL-1) begin
        sx <= 0;
        sy <= (sy == VTOTAL-1) ? 0 : sy + 1;
      end else begin
        sx <= sx + 1;
      end
    end else begin
      div <= div + 1;
    end
  end

  logic [4:0] hsize_code = 5'd0;
  logic [6:0] hpos_code = 7'd0;
  logic [4:0] vshift_code = 5'd0;

  wire [7:0] r_out;
  wire [7:0] g_out;
  wire [7:0] b_out;
  wire hs_out;
  wire vs_out;
  wire hb_out;
  wire vb_out;
  wire ce_pix_out;

  wolf_crt_adjust dut (
    .clk(clk),
    .ce_pix(ce_pix),
    .active_in(1'b1),
    .hsize_code(hsize_code),
    .hpos_code(hpos_code),
    .vshift_code(vshift_code),
    .r_in(sy[7:0]),
    .g_in(sx[7:0]),
    .b_in(8'h5a),
    .hs_in(hs_in),
    .vs_in(vs_in),
    .hb_in(hb_in),
    .vb_in(vb_in),
    .ce_pix_out(ce_pix_out),
    .r_out(r_out),
    .g_out(g_out),
    .b_out(b_out),
    .hs_out(hs_out),
    .vs_out(vs_out),
    .hb_out(hb_out),
    .vb_out(vb_out)
  );

  longint cycle = 0;
  logic measure = 1'b0;
  longint last_ref_cycle = -1;
  integer ref_edges = 0;
  integer bad_ref_period = 0;
  integer active_ref_hits = 0;
  integer sync_active_overlap = 0;
  longint last_vs_cycle = -1;
  integer frame_edges = 0;
  integer bad_frame_period = 0;
  integer vs_active_overlap = 0;

  logic ce_pix_out_q = 1'b0;
  logic hs_out_q = 1'b0;
  logic vs_out_q = 1'b0;
  logic out_line_started = 1'b0;
  integer active_ticks = 0;
  integer completed_lines = 0;
  integer bad_active_counts = 0;
  integer row_changes = 0;
  logic row_seen = 1'b0;
  logic [7:0] active_row = 8'd0;

  always @(posedge clk) begin
    cycle <= cycle + 1;
    ce_pix_out_q <= ce_pix_out;

    if (measure && dut.u_crt_adjust.hs_rise_in) begin
      ref_edges <= ref_edges + 1;
      if (!dut.u_crt_adjust.hb_in_q)
        active_ref_hits <= active_ref_hits + 1;
      if ((last_ref_cycle >= 0) &&
          ((cycle - last_ref_cycle) != SYS_PER_LINE))
        bad_ref_period <= bad_ref_period + 1;
      last_ref_cycle <= cycle;
    end
  end

  // Observe registered module outputs after their nonblocking updates.
  always @(negedge clk) begin
    if (measure) begin
      if (hs_out && !hb_out)
        sync_active_overlap <= sync_active_overlap + 1;
      if (vs_out && !vb_out)
        vs_active_overlap <= vs_active_overlap + 1;
      if (vs_out && !vs_out_q) begin
        frame_edges <= frame_edges + 1;
        if ((last_vs_cycle >= 0) &&
            ((cycle - last_vs_cycle) != (SYS_PER_LINE * VTOTAL)))
          bad_frame_period <= bad_frame_period + 1;
        last_vs_cycle <= cycle;
      end

      if (hs_out && !hs_out_q) begin
        if (out_line_started) begin
          completed_lines <= completed_lines + 1;
          if (active_ticks != HACT)
            bad_active_counts <= bad_active_counts + 1;
        end
        out_line_started <= 1'b1;
        active_ticks <= 0;
        row_seen <= 1'b0;
      end

      if (ce_pix_out_q && !hb_out && !vb_out) begin
        active_ticks <= active_ticks + 1;
        if (!row_seen) begin
          row_seen <= 1'b1;
          active_row <= r_out;
        end else if (r_out != active_row) begin
          row_changes <= row_changes + 1;
        end
      end
      hs_out_q <= hs_out;
      vs_out_q <= vs_out;
    end
  end

  task automatic reset_metrics;
    begin
      measure = 1'b0;
      last_ref_cycle = -1;
      ref_edges = 0;
      bad_ref_period = 0;
      active_ref_hits = 0;
      sync_active_overlap = 0;
      last_vs_cycle = -1;
      frame_edges = 0;
      bad_frame_period = 0;
      vs_active_overlap = 0;
      ce_pix_out_q = 1'b0;
      hs_out_q = 1'b0;
      vs_out_q = 1'b0;
      out_line_started = 1'b0;
      active_ticks = 0;
      completed_lines = 0;
      bad_active_counts = 0;
      row_changes = 0;
      row_seen = 1'b0;
      active_row = 8'd0;
    end
  endtask

  function automatic [6:0] encode_hpos(input integer value);
    encode_hpos = (value >= 0) ? value[6:0] : (value + 53);
  endfunction

  function automatic [4:0] encode_vshift(input integer value);
    encode_vshift = (value >= 0) ? value[4:0] : (value + 29);
  endfunction

  task automatic run_safe_vshift(input integer vshift_value);
    begin
      measure = 1'b0;
      hpos_code = 0;
      hsize_code = 0;
      vshift_code = encode_vshift(vshift_value);
      repeat (SYS_PER_LINE * VTOTAL * 2) @(posedge clk);
      reset_metrics();
      measure = 1'b1;
      repeat (SYS_PER_LINE * VTOTAL * 3) @(posedge clk);
      measure = 1'b0;

      if (frame_edges < 2)
        $fatal(1, "too few VSync edges vshift=%0d", vshift_value);
      if (bad_frame_period != 0)
        $fatal(1, "frame cadence changed vshift=%0d bad=%0d",
               vshift_value, bad_frame_period);
      if (vs_active_overlap != 0)
        $fatal(1, "VSync overlapped active output vshift=%0d hits=%0d",
               vshift_value, vs_active_overlap);
    end
  endtask

  task automatic run_safe_case(
    input integer hpos_value,
    input integer hsize_value
  );
    begin
      measure = 1'b0;
      hpos_code = encode_hpos(hpos_value);
      hsize_code = -hsize_value;
      vshift_code = 0;
      repeat (SYS_PER_LINE * 4) @(posedge clk);
      reset_metrics();
      measure = 1'b1;
      repeat (SYS_PER_LINE * 5) @(posedge clk);
      measure = 1'b0;

      if (ref_edges < 4)
        $fatal(1, "too few HSync reference edges hpos=%0d hsize=%0d", hpos_value, hsize_value);
      if (bad_ref_period != 0)
        $fatal(1, "line cadence changed hpos=%0d hsize=%0d bad=%0d",
               hpos_value, hsize_value, bad_ref_period);
      if (active_ref_hits != 0)
        $fatal(1, "line buffer flipped during active capture hpos=%0d hsize=%0d hits=%0d",
               hpos_value, hsize_value, active_ref_hits);
      if (sync_active_overlap != 0)
        $fatal(1, "HSync overlapped active output hpos=%0d hsize=%0d hits=%0d",
               hpos_value, hsize_value, sync_active_overlap);
      if (completed_lines < 3)
        $fatal(1, "too few complete output lines hpos=%0d hsize=%0d", hpos_value, hsize_value);
      if (bad_active_counts != 0)
        $fatal(1, "active width changed hpos=%0d hsize=%0d bad_lines=%0d",
               hpos_value, hsize_value, bad_active_counts);
      if (row_changes != 0)
        $fatal(1, "output line crossed source rows hpos=%0d hsize=%0d changes=%0d",
               hpos_value, hsize_value, row_changes);
    end
  endtask

  initial begin
    integer v_only;
    repeat (SYS_PER_LINE * 4) @(posedge clk);

    if ($value$plusargs("VONLY=%d", v_only)) begin
      run_safe_vshift(v_only);
      $display("PASS: isolated Wolf CRT V-shift %0d", v_only);
      $finish;
    end

    for (integer hs = 0; hs >= -8; hs = hs - 1) begin
      run_safe_case(-4, hs);
      run_safe_case(48, hs);
    end

    run_safe_vshift(-13);
    run_safe_vshift(15);

    // Invalid persisted menu values must fail to a neutral geometry.
    measure = 1'b0;
    hpos_code = 53;
    hsize_code = 9;
    vshift_code = 29;
    repeat (SYS_PER_LINE * VTOTAL * 2) @(posedge clk);
    if (dut.hpos_phase_q != 0 || dut.hsize_q != 0 ||
        dut.vshift_phase_q != 0)
      $fatal(1, "invalid CRT status did not fall back to neutral");

    $display("PASS: tb_wolf_crt_adjust -- all exposed Wolf CRT combinations coherent; invalid status neutral");
    $finish;
  end
endmodule

`default_nettype wire
