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

`ifdef REAL_GFX
  // Optional full source path: exact UMK3 graphics bytes through the same
  // DDR3 wrapper/cache used by the hardware core. The framebuffer remains a
  // fixed-latency sink here so this run isolates source-fetch pressure.
  logic sdram_por = 1;
  wire [28:0] ddram_addr;
  wire [7:0] ddram_burstcnt;
  wire ddram_rd, ddram_we;
  wire [63:0] ddram_din;
  wire [7:0] ddram_be;
  wire ddram_busy;
  wire [63:0] ddram_dout;
  wire ddram_dout_ready;
  wire [7:0] cg_data_nc;
  wire cg_ack_nc, dl_ack_nc;
  localparam [28:0] GFX_DDR_BASE = 29'h6800000;
  localparam integer GFX_BYTES = 32'h2000000;
  logic [7:0] gfx_bytes [0:GFX_BYTES-1];

  wolf_gfx_ddr_top #(.GFX_DDR_BASE(GFX_DDR_BASE)) u_gfxddr (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .cg_req(1'b0), .cg_addr(26'd0), .cg_data(cg_data_nc), .cg_ack(cg_ack_nc),
    .dl_wr(1'b0), .dl_addr(25'd0), .dl_data(8'd0), .dl_ack(dl_ack_nc), .dl_idle(),
    .dbg_wbeats(), .dbg_srd(), .dbg_cgrd(),
    .ddram_addr(ddram_addr), .ddram_burstcnt(ddram_burstcnt),
    .ddram_rd(ddram_rd), .ddram_we(ddram_we), .ddram_din(ddram_din), .ddram_be(ddram_be),
    .ddram_busy(ddram_busy), .ddram_dout(ddram_dout), .ddram_dout_ready(ddram_dout_ready));

  ddr3_avalon_model #(.BASE(GFX_DDR_BASE), .SW(22)) u_ddrm (
    .clk(clk), .rst(sdram_por), .addr(ddram_addr), .burstcnt(ddram_burstcnt),
    .rd(ddram_rd), .we(ddram_we), .din(ddram_din), .be(ddram_be),
    .busy(ddram_busy), .dout(ddram_dout), .dout_ready(ddram_dout_ready),
    .cfg_busy(8'd2), .cfg_rlat(8'd3), .cfg_maxburst(8'd0), .cfg_gapevery(8'd0),
    .cfg_ignore_be(1'b0), .cfg_write_lat(8'd0), .err_count());

  integer gfx_byte;
  initial begin
    $readmemh("sim/build/umk3_gfx.hex", gfx_bytes);
    #1;
    for (gfx_byte = 0; gfx_byte < GFX_BYTES; gfx_byte = gfx_byte + 8)
      u_ddrm.mem[gfx_byte >> 3] = {gfx_bytes[gfx_byte+7], gfx_bytes[gfx_byte+6],
                                   gfx_bytes[gfx_byte+5], gfx_bytes[gfx_byte+4],
                                   gfx_bytes[gfx_byte+3], gfx_bytes[gfx_byte+2],
                                   gfx_bytes[gfx_byte+1], gfx_bytes[gfx_byte]};
  end
`else
  // Approximate source path for the fast queue-only ledger.
  assign src_data = 8'h01;
  logic src_pending = 0;
  logic [2:0] src_wait = 0;
  always @(posedge clk) begin
    src_ack <= 1'b0;
    if (src_pending) begin
      if (src_wait == 0) begin src_ack <= 1'b1; src_pending <= 1'b0; end
      else src_wait <= src_wait - 1'b1;
    end else if (src_req) begin
      src_pending <= 1'b1; src_wait <= 3'd1;
    end
  end
`endif

  // Fixed-latency framebuffer acceptance keeps this ledger focused on source
  // fetch and DMA ordering. The full fight-budget harness covers real VRAM.
  logic fb_pending = 0;
  logic [2:0] fb_wait = 0;
  always @(posedge clk) begin
    fb_ack <= 1'b0;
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

  integer fh, ledger_fh, code, sim_cycles = 0, lines = 0, go_sent = 0;
  integer mcyc, mframe, mindex, first_mcyc = -1;
  integer target_cycle, replay_origin = 0, max_blits = 351;
  reg [8*32-1:0] fighter;
  reg [15:0] v0,v1,v2,v3,v4,v5,v6,v7,v8,v9,v10,v11,v12,v13,v14,v15,v16,v17;
  integer prev_state = -1, trig_entries = 0, setup_entries = 0, fb_writes = 0;
  integer src_requests = 0, fb_strobes = 0, done_edges = 0, trigger_pulses = 0;
  integer target_cycles [0:1023];
  integer go_cycles [0:1023];
  integer setup_cycles [0:1023];
  integer first_src_cycles [0:1023];
  integer first_fbq_cycles [0:1023];
  integer done_cycles [0:1023];
  integer setup_qdepth [0:1023];
  integer src_acks_per_blit [0:1023];
  integer fbq_pushes_per_blit [0:1023];
  integer fb_acks_per_blit [0:1023];
  integer fbq_stall_cycles [0:1023];
  reg [8*32-1:0] fighter_tag [0:1023];
  reg [15:0] cmd_at_go [0:1023];
  reg [15:0] x_at_go [0:1023];
  reg [15:0] y_at_go [0:1023];
  reg [15:0] w_at_go [0:1023];
  reg [15:0] h_at_go [0:1023];
  reg [31:0] src_at_go [0:1023];
  reg [15:0] lrskip_at_go [0:1023];
  reg [15:0] palette_at_go [0:1023];
  reg [15:0] color_at_go [0:1023];
  reg [15:0] xstep_at_go [0:1023];
  reg [15:0] ystep_at_go [0:1023];
  reg [15:0] top_at_go [0:1023];
  reg [15:0] bottom_at_go [0:1023];
  reg [15:0] left_at_go [0:1023];
  reg [15:0] right_at_go [0:1023];
  integer active_blit = -1;
  integer setup_lag, max_setup_lag = 0, max_normal_q_count = 0;
  integer setup_mismatches = 0, first_setup_mismatch = -1;
  integer max_normal_q_wptr = 0, max_normal_q_rptr = 0;
  integer timeout_cycles = 12000000;
  integer max_go_to_setup = 0, max_go_to_src = 0, max_go_to_fbq = 0, max_go_to_done = 0;
  integer max_fbq_stall = 0;
  integer k, go_to_setup, go_to_src, go_to_fbq, go_to_done;

  always @(posedge clk) begin
    sim_cycles = sim_cycles + 1;
    if (!rst) begin
      if (u_dma.trig_w) begin
        if (trigger_pulses < 1024)
          go_cycles[trigger_pulses] = sim_cycles;
        trigger_pulses = trigger_pulses + 1;
      end
      if (u_dma.state != prev_state) begin
        if (u_dma.state == 1) trig_entries = trig_entries + 1; // S_TRIG
        if (u_dma.state == 2) begin // S_SETUP
          if (setup_entries < 1024) begin
            setup_lag = sim_cycles - target_cycles[setup_entries];
            if (setup_lag > max_setup_lag) max_setup_lag = setup_lag;
            setup_cycles[setup_entries] = sim_cycles;
            setup_qdepth[setup_entries] = u_dma.normal_q_count;
            active_blit = setup_entries;
            if ((u_dma.s_cmd !== cmd_at_go[setup_entries]) ||
                ({u_dma.s_offhi, u_dma.s_offlo} !== src_at_go[setup_entries]) ||
                (u_dma.s_lrskip !== lrskip_at_go[setup_entries]) ||
                (u_dma.s_xstart !== x_at_go[setup_entries]) ||
                (u_dma.s_ystart !== y_at_go[setup_entries]) ||
                (u_dma.s_width !== w_at_go[setup_entries]) ||
                (u_dma.s_height !== h_at_go[setup_entries]) ||
                (u_dma.s_pal !== palette_at_go[setup_entries]) ||
                (u_dma.s_color !== color_at_go[setup_entries]) ||
                (u_dma.s_scalex !== xstep_at_go[setup_entries]) ||
                (u_dma.s_scaley !== ystep_at_go[setup_entries]) ||
                (u_dma.s_top !== top_at_go[setup_entries]) ||
                (u_dma.s_bot !== bottom_at_go[setup_entries]) ||
                (u_dma.s_left !== left_at_go[setup_entries]) ||
                (u_dma.s_right !== right_at_go[setup_entries])) begin
              if (first_setup_mismatch < 0) first_setup_mismatch = setup_entries;
              setup_mismatches = setup_mismatches + 1;
              $display("SETUP_MISMATCH index=%0d qdepth=%0d wptr=%0d rptr=%0d expected=%04h/%08h x=%04h y=%04h got=%04h/%08h x=%04h y=%04h",
                       setup_entries, u_dma.normal_q_count,
                       u_dma.normal_q_wptr, u_dma.normal_q_rptr,
                       cmd_at_go[setup_entries], src_at_go[setup_entries],
                       x_at_go[setup_entries], y_at_go[setup_entries],
                       u_dma.s_cmd, {u_dma.s_offhi, u_dma.s_offlo},
                       u_dma.s_xstart, u_dma.s_ystart);
            end
          end
          setup_entries = setup_entries + 1;
        end
        prev_state = u_dma.state;
      end
      if (u_dma.normal_q_count > max_normal_q_count)
        max_normal_q_count = u_dma.normal_q_count;
      if (u_dma.normal_q_wptr > max_normal_q_wptr)
        max_normal_q_wptr = u_dma.normal_q_wptr;
      if (u_dma.normal_q_rptr > max_normal_q_rptr)
        max_normal_q_rptr = u_dma.normal_q_rptr;
      if (fb_ack) fb_writes = fb_writes + 1;
      if (src_req) src_requests = src_requests + 1;
      if (fb_we) fb_strobes = fb_strobes + 1;
      if ((active_blit >= 0) && (active_blit < 1024)) begin
        if (src_req && src_ack) begin
          src_acks_per_blit[active_blit] = src_acks_per_blit[active_blit] + 1;
          if (first_src_cycles[active_blit] < 0)
            first_src_cycles[active_blit] = sim_cycles;
        end
        if (u_dma.fbq_push_w) begin
          fbq_pushes_per_blit[active_blit] = fbq_pushes_per_blit[active_blit] + 1;
          if (first_fbq_cycles[active_blit] < 0)
            first_fbq_cycles[active_blit] = sim_cycles;
        end
        if (fb_ack)
          fb_acks_per_blit[active_blit] = fb_acks_per_blit[active_blit] + 1;
        if (u_dma.fbq_backpressure_w)
          fbq_stall_cycles[active_blit] = fbq_stall_cycles[active_blit] + 1;
      end
      // blit_irq is a visible, level-style status signal and can be cleared
      // while a queued command is being launched.  Stamp retirement from the
      // DMA's internal done condition instead, while active_blit still names
      // the command that entered S_SETUP.
      if (u_dma.blit_retire_w && (active_blit >= 0) && (active_blit < 1024) &&
          (done_cycles[active_blit] < 0)) begin
        done_cycles[active_blit] = sim_cycles;
        done_edges = done_edges + 1;
      end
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
    if (!$value$plusargs("TIMEOUT_CYCLES=%d", timeout_cycles)) timeout_cycles = 12000000;
    for (k = 0; k < 1024; k = k + 1) begin
      go_cycles[k] = -1;
      setup_cycles[k] = -1;
      first_src_cycles[k] = -1;
      first_fbq_cycles[k] = -1;
      done_cycles[k] = -1;
      setup_qdepth[k] = -1;
      src_acks_per_blit[k] = 0;
      fbq_pushes_per_blit[k] = 0;
      fb_acks_per_blit[k] = 0;
      fbq_stall_cycles[k] = 0;
      fighter_tag[k] = "";
      cmd_at_go[k] = 16'd0;
      x_at_go[k] = 16'd0;
      y_at_go[k] = 16'd0;
      w_at_go[k] = 16'd0;
      h_at_go[k] = 16'd0;
      src_at_go[k] = 32'd0;
      lrskip_at_go[k] = 16'd0;
      palette_at_go[k] = 16'd0;
      color_at_go[k] = 16'd0;
      xstep_at_go[k] = 16'd0;
      ystep_at_go[k] = 16'd0;
      top_at_go[k] = 16'd0;
      bottom_at_go[k] = 16'd0;
      left_at_go[k] = 16'd0;
      right_at_go[k] = 16'd0;
    end
    repeat (5) @(posedge clk);
`ifdef REAL_GFX
    sdram_por <= 1'b0;
    repeat (20000) @(posedge clk);
`endif
    rst <= 0;
    @(posedge clk);
    replay_origin = sim_cycles;
    fh = $fopen("sim/build/umk3_select_timed.txt", "r");
    if (!fh) begin $display("FAIL: missing timed select capture"); $finish; end
    while (!$feof(fh) && lines < max_blits) begin
      code = $fscanf(fh,
        "TBLIT %d %d %d %s %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h\n",
        mcyc, mframe, mindex, fighter,
        v0,v1,v2,v3,v4,v5,v6,v7,v8,v9,v10,v11,v12,v13,v14,v15,v16,v17);
      if (code == 22) begin
        if (first_mcyc < 0) first_mcyc = mcyc;
        target_cycle = replay_origin + 100 + ((mcyc - first_mcyc) * 8) / 5;
        while (sim_cycles < target_cycle) @(posedge clk);
        if (go_sent < 1024) begin
          target_cycles[go_sent] = target_cycle;
          fighter_tag[go_sent] = fighter;
          cmd_at_go[go_sent] = v1;
          x_at_go[go_sent] = v4;
          y_at_go[go_sent] = v5;
          w_at_go[go_sent] = v6;
          h_at_go[go_sent] = v7;
          src_at_go[go_sent] = {v3, v2};
          lrskip_at_go[go_sent] = v0;
          palette_at_go[go_sent] = v8;
          color_at_go[go_sent] = v9;
          xstep_at_go[go_sent] = v10;
          ystep_at_go[go_sent] = v11;
          top_at_go[go_sent] = v12;
          bottom_at_go[go_sent] = v13;
          left_at_go[go_sent] = v16;
          right_at_go[go_sent] = v17;
        end
        replay_blit();
        lines = lines + 1;
      end else begin
        code = $fgets(fighter, fh);
      end
    end
    $fclose(fh);
    while ((setup_entries < go_sent || u_dma.normal_q_count != 0 || busy) && sim_cycles < timeout_cycles)
      @(posedge clk);
    repeat (1000) @(posedge clk);
    $display("LEDGER: requested=%0d trigger_pulses=%0d trig_entries=%0d setup_entries=%0d qcount=%0d maxq=%0d max_wptr=%0d max_rptr=%0d setup_mismatches=%0d first_mismatch=%0d max_setup_lag=%0d src_requests=%0d fb_strobes=%0d fb_writes=%0d irq_samples=%0d", go_sent, trigger_pulses, trig_entries, setup_entries, u_dma.normal_q_count, max_normal_q_count, max_normal_q_wptr, max_normal_q_rptr, setup_mismatches, first_setup_mismatch, max_setup_lag, src_requests, fb_strobes, fb_writes, done_edges);
`ifdef REAL_GFX
    ledger_fh = $fopen("sim/build/umk3_select_realgfx_timed_ledger.csv", "w");
`else
    ledger_fh = $fopen("sim/build/umk3_select_timed_ledger.csv", "w");
`endif
    $fdisplay(ledger_fh, "index,fighter,command,x,y,width,height,target,go,setup,first_src,first_fbq,done,queue_at_setup,src_acks,fbq_pushes,fb_acks,fbq_stall,go_to_setup,go_to_src,go_to_fbq,go_to_done");
    for (k = 0; (k < go_sent) && (k < 1024); k = k + 1) begin
      go_to_setup = (go_cycles[k] >= 0 && setup_cycles[k] >= 0) ? setup_cycles[k] - go_cycles[k] : -1;
      go_to_src = (go_cycles[k] >= 0 && first_src_cycles[k] >= 0) ? first_src_cycles[k] - go_cycles[k] : -1;
      go_to_fbq = (go_cycles[k] >= 0 && first_fbq_cycles[k] >= 0) ? first_fbq_cycles[k] - go_cycles[k] : -1;
      go_to_done = (go_cycles[k] >= 0 && done_cycles[k] >= 0) ? done_cycles[k] - go_cycles[k] : -1;
      if (go_to_setup > max_go_to_setup) max_go_to_setup = go_to_setup;
      if (go_to_src > max_go_to_src) max_go_to_src = go_to_src;
      if (go_to_fbq > max_go_to_fbq) max_go_to_fbq = go_to_fbq;
      if (go_to_done > max_go_to_done) max_go_to_done = go_to_done;
      if (fbq_stall_cycles[k] > max_fbq_stall) max_fbq_stall = fbq_stall_cycles[k];
      $fdisplay(ledger_fh, "%0d,%0s,%04h,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
        k, fighter_tag[k], cmd_at_go[k], x_at_go[k], y_at_go[k], w_at_go[k], h_at_go[k],
        target_cycles[k], go_cycles[k], setup_cycles[k], first_src_cycles[k], first_fbq_cycles[k],
        done_cycles[k], setup_qdepth[k], src_acks_per_blit[k], fbq_pushes_per_blit[k],
        fb_acks_per_blit[k], fbq_stall_cycles[k], go_to_setup, go_to_src, go_to_fbq, go_to_done);
    end
    $fclose(ledger_fh);
`ifdef REAL_GFX
    $display("LATENCY: max_go_to_setup=%0d max_go_to_src=%0d max_go_to_fbq=%0d max_go_to_done=%0d max_fbq_stall=%0d csv=sim/build/umk3_select_realgfx_timed_ledger.csv", max_go_to_setup, max_go_to_src, max_go_to_fbq, max_go_to_done, max_fbq_stall);
`else
    $display("LATENCY: max_go_to_setup=%0d max_go_to_src=%0d max_go_to_fbq=%0d max_go_to_done=%0d max_fbq_stall=%0d csv=sim/build/umk3_select_timed_ledger.csv", max_go_to_setup, max_go_to_src, max_go_to_fbq, max_go_to_done, max_fbq_stall);
`endif
    if (go_sent == 0) $display("FAIL: no timed blits replayed");
    else if (setup_mismatches != 0)
      $display("FAIL: %0d queued command images diverged at setup (first index %0d)",
               setup_mismatches, first_setup_mismatch);
    else if (trig_entries >= go_sent) $display("PASS: every timed GO reached S_TRIG");
    else $display("FAIL: %0d timed GOs did not reach S_TRIG", go_sent - trig_entries);
    $finish;
  end

  initial begin
    repeat (12000000) @(posedge clk);
    $display("FAIL: timed ledger timeout requested=%0d trigger_pulses=%0d accepted=%0d setup=%0d qcount=%0d maxq=%0d max_setup_lag=%0d", go_sent, trigger_pulses, trig_entries, setup_entries, u_dma.normal_q_count, max_normal_q_count, max_setup_lag);
    $finish;
  end
endmodule
`default_nettype wire
