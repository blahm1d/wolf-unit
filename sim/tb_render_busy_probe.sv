// tb_render_busy_probe.sv -- LENS D instrumentation.
//
// PASSIVE observer. Compiled as a SECOND top-level alongside
// tb_wolf_peak_fight_budget (real wolf_dma + real stv_vram_ddr_top + real
// wolf_gfx_ddr_top + real wolf_ddr3_arb + real DDR3 model + raster-cadence
// scanout contention), and reads that bench's REAL signals hierarchically.
//
// It changes NOTHING in the DUT. It reconstructs exactly the predicate the
// production consumer uses:
//     wolf_video_top.sv:58  wire render_busy = (wr_busy===1) || (blit_busy===1);
// from the bench's OWN DUT-sourced signals:
//     tb.vram_wr_busy  <- stv_vram_ddr_top .wr_busy  (the real write path)
//     tb.busy          <- wolf_dma .busy             (the real blitter)
// i.e. NOT a home-grown quiescence predicate (see the NARC self-correction).
//
// Output: a run-length encoding of render_busy to +RBLOG=<path>, one line per
// transition:  <edge> <start_clk> <len_clk>
// plus a summary. All raster/ce_pix analysis is done offline in Python so the
// (unknown) raster phase can be swept rather than assumed.
`timescale 1ns/1ps
`default_nettype none
module tb_render_busy_probe;

  wire wr_b  = (tb_wolf_peak_fight_budget.vram_wr_busy === 1'b1);
  wire bl_b  = (tb_wolf_peak_fight_budget.busy         === 1'b1);
  wire render_busy = wr_b || bl_b;

  integer cyc = 0;
  integer fh = 0;
  reg [8*512-1:0] rblog = "";
  reg prev = 1'bx;
  integer run_start = 0;
  integer busy_cyc = 0, idle_cyc = 0;
  integer busy_runs = 0, idle_runs = 0;
  integer max_busy_run = 0, max_idle_run = 0;
  integer started = 0;

  initial begin
    if (!$value$plusargs("RBLOG=%s", rblog)) rblog = "sim/build/render_busy_rle.txt";
    fh = $fopen(rblog, "w");
    if (fh == 0) begin
      $display("RBPROBE: FAIL -- cannot open %0s", rblog);
      $finish;
    end
    $display("RBPROBE: logging render_busy RLE to %0s", rblog);
  end

  always @(posedge tb_wolf_peak_fight_budget.clk) begin
    if (tb_wolf_peak_fight_budget.rst) begin
      cyc <= 0;
      prev <= 1'bx;
      run_start <= 0;
      started <= 0;
    end else begin
      cyc <= cyc + 1;
      if (!started) begin
        started <= 1;
        prev <= render_busy;
        run_start <= cyc;
      end else begin
        if (render_busy) busy_cyc <= busy_cyc + 1; else idle_cyc <= idle_cyc + 1;
        if (render_busy !== prev) begin
          // the run that just ENDED had value `prev`, length cyc-run_start
          if (prev === 1'b1) begin
            busy_runs = busy_runs + 1;
            if ((cyc - run_start) > max_busy_run) max_busy_run = cyc - run_start;
            $fwrite(fh, "B %0d %0d\n", run_start, cyc - run_start);
          end else begin
            idle_runs = idle_runs + 1;
            if ((cyc - run_start) > max_idle_run) max_idle_run = cyc - run_start;
            $fwrite(fh, "I %0d %0d\n", run_start, cyc - run_start);
          end
          run_start <= cyc;
          prev <= render_busy;
        end
      end
    end
  end

  // Align the bench's frame markers (kept in ITS sim_cycles base) to MY cyc base.
  integer f_marked = 0, f_cyc = -1, fin_marked = 0, fin_cyc = -1;
  always @(posedge tb_wolf_peak_fight_budget.clk) begin
    if (!f_marked && tb_wolf_peak_fight_budget.frame_start != 0) begin
      f_marked = 1; f_cyc = cyc;
      $fwrite(fh, "F %0d 0\n", cyc);
    end
    if (!fin_marked && tb_wolf_peak_fight_budget.frame_finish != 0) begin
      fin_marked = 1; fin_cyc = cyc;
      $fwrite(fh, "E %0d 0\n", cyc);
    end
  end

  // Mirror the bench's own frame markers so the offline pass can align.
  final begin
    if (prev === 1'b1)
      $fwrite(fh, "B %0d %0d\n", run_start, cyc - run_start);
    else if (prev === 1'b0)
      $fwrite(fh, "I %0d %0d\n", run_start, cyc - run_start);
    $fwrite(fh, "# frame_start=%0d frame_finish=%0d render_cycles=%0d last_cyc=%0d\n",
            tb_wolf_peak_fight_budget.frame_start,
            tb_wolf_peak_fight_budget.frame_finish,
            tb_wolf_peak_fight_budget.render_cycles, cyc);
    $fclose(fh);
    $display("RBPROBE: total=%0d busy=%0d idle=%0d busy_runs=%0d idle_runs=%0d max_busy_run=%0d max_idle_run=%0d",
             cyc, busy_cyc, idle_cyc, busy_runs, idle_runs, max_busy_run, max_idle_run);
  end
endmodule
`default_nettype wire
