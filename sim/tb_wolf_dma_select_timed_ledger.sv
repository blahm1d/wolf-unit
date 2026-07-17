// Timed character-select replay. This intentionally does not wait for busy
// between blits: the MAME capture shows many adjacent component GOs arriving
// while the previous modeled DMA timer is still active.
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_dma_select_timed_ledger;
  import wolf_pkg::*;

  logic clk = 0; always #5 clk = ~clk;
  logic rst = 1;
  logic reg_we = 0;
  logic [3:0] reg_addr = 0;
  logic [15:0] reg_wdata = 0;
  logic [15:0] reg_rdata;
  logic src_req, src_ack;
  logic [31:0] src_addr;
  logic [7:0] src_data;
  logic fb_we, fb_ack;
  logic [FB_ADDR_W-1:0] fb_addr;
  logic [15:0] fb_wdata;
  logic busy, blit_irq, wr_busy = 0;
  logic [15:0] dma_palette;

  assign src_data = 8'h01;

  // Approximate the measured production path without preloading graphics:
  // source bytes take two cycles and framebuffer writes take four cycles.
  logic src_pending = 0, fb_pending = 0;
  logic [2:0] src_wait = 0, fb_wait = 0;
  always @(posedge clk) begin
    src_ack <= 1'b0;
    fb_ack <= 1'b0;
    if (src_pending) begin
      if (src_wait == 0) begin src_ack <= 1'b1; src_pending <= 1'b0; end
      else src_wait <= src_wait - 1'b1;
    end else if (src_req) begin src_pending <= 1'b1; src_wait <= 3'd1; end
    if (fb_pending) begin
      if (fb_wait == 0) begin fb_ack <= 1'b1; fb_pending <= 1'b0; end
      else fb_wait <= fb_wait - 1'b1;
    end else if (fb_we) begin fb_pending <= 1'b1; fb_wait <= 3'd3; end
  end

  wolf_dma u_dma (
    .clk(clk), .rst(rst),
    .reg_we(reg_we), .reg_addr(reg_addr), .reg_wdata(reg_wdata), .reg_rdata(reg_rdata),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack),
    .wr_busy(wr_busy), .busy(busy), .blit_irq(blit_irq), .dma_palette(dma_palette));

  integer fh, code, sim_cycles = 0, lines = 0, go_sent = 0;
  integer mcyc, mframe, mindex, first_mcyc = -1;
  integer target_cycle, max_blits = 351;
  reg [8*32-1:0] fighter;
  reg [15:0] v0,v1,v2,v3,v4,v5,v6,v7,v8,v9,v10,v11,v12,v13,v14,v15,v16,v17;
  integer prev_state = -1, trig_entries = 0, setup_entries = 0, fb_writes = 0;
  integer src_requests = 0, fb_strobes = 0, done_edges = 0, trigger_pulses = 0;
  integer target_cycles [0:1023];
  integer setup_lag, max_setup_lag = 0, max_normal_q_count = 0;

  always @(posedge clk) begin
    sim_cycles = sim_cycles + 1;
    if (!rst) begin
      if (u_dma.state != prev_state) begin
        if (u_dma.state == 1) trig_entries = trig_entries + 1; // S_TRIG
        if (u_dma.state == 2) begin // S_SETUP
          if (setup_entries < 1024) begin
            setup_lag = sim_cycles - target_cycles[setup_entries];
            if (setup_lag > max_setup_lag) max_setup_lag = setup_lag;
          end
          setup_entries = setup_entries + 1;
        end
        prev_state = u_dma.state;
      end
      if (u_dma.normal_q_count > max_normal_q_count)
        max_normal_q_count = u_dma.normal_q_count;
      if (fb_ack) fb_writes = fb_writes + 1;
      if (src_req) src_requests = src_requests + 1;
      if (fb_we) fb_strobes = fb_strobes + 1;
      if (blit_irq) done_edges = done_edges + 1;
      if (u_dma.trig_w) trigger_pulses = trigger_pulses + 1;
    end
  end

  task automatic dma_write(input [3:0] aw, input [15:0] dw);
    begin
      reg_we <= 1'b1; reg_addr <= aw; reg_wdata <= dw;
      @(posedge clk);
      reg_we <= 1'b0;
      @(posedge clk);
    end
  endtask

  task automatic replay_blit;
    begin
      // Same bank-0/bank-1 register sequence as the production replay, but
      // deliberately no busy wait. Each GO is one source command in MAME.
      dma_write(4'hF, v15 & 16'hFFDF);
      dma_write(4'hC, v16); dma_write(4'hD, v17);
      dma_write(4'hF, v15 | 16'h0020);
      dma_write(4'hC, v12); dma_write(4'hD, v13);
      dma_write(4'h0, v0); dma_write(4'h2, v2); dma_write(4'h3, v3);
      dma_write(4'h4, v4); dma_write(4'h5, v5); dma_write(4'h6, v6);
      dma_write(4'h7, v7); dma_write(4'h8, v8); dma_write(4'h9, v9);
      dma_write(4'hA, v10); dma_write(4'hB, v11); dma_write(4'hE, v14);
      dma_write(4'hF, v15 | 16'h0020); dma_write(4'h1, v1);
      go_sent = go_sent + 1;
    end
  endtask

  initial begin
    if (!$value$plusargs("MAX_BLITS=%d", max_blits)) max_blits = 50;
    repeat (5) @(posedge clk);
    rst <= 0;
    @(posedge clk);
    fh = $fopen("sim/build/umk3_select_timed.txt", "r");
    if (!fh) begin $display("FAIL: missing timed select capture"); $finish; end
    while (!$feof(fh) && lines < max_blits) begin
      code = $fscanf(fh,
        "TBLIT %d %d %d %s %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h\n",
        mcyc, mframe, mindex, fighter,
        v0,v1,v2,v3,v4,v5,v6,v7,v8,v9,v10,v11,v12,v13,v14,v15,v16,v17);
      if (code == 22) begin
        if (first_mcyc < 0) first_mcyc = mcyc;
        target_cycle = 100 + ((mcyc - first_mcyc) * 8) / 5;
        while (sim_cycles < target_cycle) @(posedge clk);
        if (go_sent < 1024) target_cycles[go_sent] = target_cycle;
        replay_blit();
        lines = lines + 1;
      end else begin
        code = $fgets(fighter, fh);
      end
    end
    $fclose(fh);
    while ((setup_entries < go_sent || u_dma.normal_q_count != 0 || busy) && sim_cycles < 3000000)
      @(posedge clk);
    repeat (1000) @(posedge clk);
    $display("LEDGER: requested=%0d trigger_pulses=%0d trig_entries=%0d setup_entries=%0d qcount=%0d maxq=%0d max_setup_lag=%0d src_requests=%0d fb_strobes=%0d fb_writes=%0d irq_samples=%0d", go_sent, trigger_pulses, trig_entries, setup_entries, u_dma.normal_q_count, max_normal_q_count, max_setup_lag, src_requests, fb_strobes, fb_writes, done_edges);
    if (go_sent == 0) $display("FAIL: no timed blits replayed");
    else if (trig_entries >= go_sent) $display("PASS: every timed GO reached S_TRIG");
    else $display("FAIL: %0d timed GOs did not reach S_TRIG", go_sent - trig_entries);
    $finish;
  end

  initial begin
    repeat (3000000) @(posedge clk);
    $display("FAIL: timed ledger timeout requested=%0d trigger_pulses=%0d accepted=%0d setup=%0d qcount=%0d maxq=%0d max_setup_lag=%0d", go_sent, trigger_pulses, trig_entries, setup_entries, u_dma.normal_q_count, max_normal_q_count, max_setup_lag);
    $finish;
  end
endmodule
`default_nettype wire
