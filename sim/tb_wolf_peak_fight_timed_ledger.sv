// Timed fight/attract replay ledger. Unlike tb_wolf_peak_fight_budget, this
// does not wait for the RTL blitter to become idle between captured commands.
// It schedules commands by MAME's modeled DMA completion cadence, which exposes
// queue pressure from large mirrored background/component pairs.
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_peak_fight_timed_ledger;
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

  logic src_pending = 0, fb_pending = 0;
  logic [2:0] src_wait = 0, fb_wait = 0;
  always @(posedge clk) begin
    src_ack <= 1'b0;
    fb_ack <= 1'b0;
    if (src_pending) begin
      if (src_wait == 0) begin src_ack <= 1'b1; src_pending <= 1'b0; end
      else src_wait <= src_wait - 1'b1;
    end else if (src_req) begin
      src_pending <= 1'b1; src_wait <= 3'd1;
    end
    if (fb_pending) begin
      if (fb_wait == 0) begin fb_ack <= 1'b1; fb_pending <= 1'b0; end
      else fb_wait <= fb_wait - 1'b1;
    end else if (fb_we) begin
      fb_pending <= 1'b1; fb_wait <= 3'd3;
    end
  end

  wolf_dma u_dma (
    .clk(clk), .rst(rst),
    .reg_we(reg_we), .reg_addr(reg_addr), .reg_wdata(reg_wdata), .reg_rdata(reg_rdata),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack),
    .wr_busy(wr_busy), .busy(busy), .blit_irq(blit_irq), .dma_palette(dma_palette));

  integer fh, code, sim_cycles = 0, go_sent = 0;
  integer target_rank = 1, max_blits = 256;
  reg [8*512-1:0] trace_path = "sim/traces/umk3_peak_fight_regs.txt";
  reg [8*512-1:0] line;
  integer rank, screen, blit_index;
  reg [31:0] v0,v1,v2,v3,v4,v5,v6,v7,v8,v9,v10,v11,v12,v13,v14,v15,v16,v17;
  integer target_cycle = 100, command_pixels, xstep_value, ystep_value;
  integer prev_state = -1, trig_entries = 0, setup_entries = 0;
  integer trigger_pulses = 0, fb_writes = 0, src_requests = 0, fb_strobes = 0;
  integer xflip_sent = 0, max_normal_q_count = 0;
  integer target_cycles [0:1023];
  integer setup_lag, max_setup_lag = 0;

  always @(posedge clk) begin
    sim_cycles = sim_cycles + 1;
    if (!rst) begin
      if (u_dma.state != prev_state) begin
        if (u_dma.state == 1) trig_entries = trig_entries + 1;
        if (u_dma.state == 2) begin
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
      dma_write(4'hF, v15[15:0] & 16'hFFDF);
      dma_write(4'hC, v16[15:0]); dma_write(4'hD, v17[15:0]);
      dma_write(4'hF, v15[15:0] | 16'h0020);
      dma_write(4'hC, v12[15:0]); dma_write(4'hD, v13[15:0]);
      dma_write(4'h0, v0[15:0]); dma_write(4'h2, v2[15:0]); dma_write(4'h3, v3[15:0]);
      dma_write(4'h4, v4[15:0]); dma_write(4'h5, v5[15:0]); dma_write(4'h6, v6[15:0]);
      dma_write(4'h7, v7[15:0]); dma_write(4'h8, v8[15:0]); dma_write(4'h9, v9[15:0]);
      dma_write(4'hA, v10[15:0]); dma_write(4'hB, v11[15:0]); dma_write(4'hE, v14[15:0]);
      dma_write(4'hF, v15[15:0] | 16'h0020); dma_write(4'h1, v1[15:0]);
      if (go_sent < 1024) target_cycles[go_sent] = target_cycle;
      go_sent = go_sent + 1;
      if (v1[4]) xflip_sent = xflip_sent + 1;
    end
  endtask

  initial begin
    if (!$value$plusargs("TRACE=%s", trace_path))
      trace_path = "sim/traces/umk3_peak_fight_regs.txt";
    if (!$value$plusargs("RANK=%d", target_rank)) target_rank = 1;
    if (!$value$plusargs("MAX_BLITS=%d", max_blits)) max_blits = 256;
    repeat (5) @(posedge clk);
    rst <= 0;
    @(posedge clk);
    fh = $fopen(trace_path, "r");
    if (!fh) begin $display("FAIL: missing trace %0s", trace_path); $finish; end
    while (!$feof(fh) && go_sent < max_blits) begin
      code = $fgets(line, fh);
      code = $sscanf(line,
        "BLIT %d %d %d %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h",
        rank, screen, blit_index,
        v0,v1,v2,v3,v4,v5,v6,v7,v8,v9,v10,v11,v12,v13,v14,v15,v16,v17);
      if (code == 21 && rank == target_rank) begin
        while (sim_cycles < target_cycle) @(posedge clk);
        replay_blit();
        xstep_value = (v10[15:0] == 0) ? 256 : v10[15:0];
        ystep_value = (v11[15:0] == 0) ? 256 : v11[15:0];
        if (xstep_value == 256 && ystep_value == 256)
          command_pixels = v6[9:0] * v7[9:0];
        else
          command_pixels = ((v6[9:0] << 8) / xstep_value) *
                           ((v7[9:0] << 8) / ystep_value);
        target_cycle = target_cycle + ((command_pixels * 328 + 99) / 100);
      end
    end
    $fclose(fh);
    while ((setup_entries < go_sent || u_dma.normal_q_count != 0 || busy) && sim_cycles < 12000000)
      @(posedge clk);
    repeat (1000) @(posedge clk);
    $display("FIGHT_LEDGER: rank=%0d requested=%0d xflip=%0d trigger_pulses=%0d trig_entries=%0d setup_entries=%0d qcount=%0d maxq=%0d max_setup_lag=%0d src_requests=%0d fb_strobes=%0d fb_writes=%0d",
      target_rank, go_sent, xflip_sent, trigger_pulses, trig_entries, setup_entries,
      u_dma.normal_q_count, max_normal_q_count, max_setup_lag, src_requests, fb_strobes, fb_writes);
    if (go_sent == 0) $display("FAIL: no blits replayed");
    else if (setup_entries >= go_sent) $display("PASS: every timed fight GO reached S_SETUP");
    else $display("FAIL: %0d timed fight GOs did not reach S_SETUP", go_sent - setup_entries);
    $finish;
  end

  initial begin
    repeat (12000000) @(posedge clk);
    $display("FAIL: fight ledger timeout requested=%0d xflip=%0d trigger_pulses=%0d setup=%0d qcount=%0d maxq=%0d max_setup_lag=%0d",
      go_sent, xflip_sent, trigger_pulses, setup_entries, u_dma.normal_q_count,
      max_normal_q_count, max_setup_lag);
    $finish;
  end
endmodule
`default_nettype wire
