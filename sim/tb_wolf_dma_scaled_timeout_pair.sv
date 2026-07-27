// Production-parameter regression for a scaled Wolf DMA command followed by
// the software timeout's adjacent DGO=0 pair.
//
// MAME draws the command synchronously, then schedules dma_done from the
// scaled output geometry:
//   ((width << 8) / xstep) * ((height << 8) / ystep)
// (midtunit_v.cpp:820-835).  A later timeout pair therefore cannot erase a
// partially drawn image.  The serialized RTL must preserve the same visible
// result even when physical rendering has not caught up yet.
//
// The scaled command must arm cadence_valid_r even with an empty normal queue,
// so the timeout pair is recognized as a compatibility halt/resume instead of
// a literal kill.
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_dma_scaled_timeout_pair;
  import wolf_pkg::*;

  localparam logic [15:0] CMD_GO   = 16'hc003; // 4-bpp, copy zero/nonzero
  localparam logic [15:0] CMD_STOP = 16'h0003;
  localparam integer WIDTH         = 64;
  localparam integer HEIGHT        = 32;
  localparam integer XSTEP         = 16'h0080; // 2x output width
  localparam integer YSTEP         = 16'h0080; // 2x output height
  localparam integer EXPECT_PIXELS =
      ((WIDTH << 8) / XSTEP) * ((HEIGHT << 8) / YSTEP);

  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic rst = 1'b1;
  logic reg_we = 1'b0;
  logic [3:0] reg_addr = 4'd0;
  logic [15:0] reg_wdata = 16'd0;
  logic [15:0] reg_rdata;

  logic src_req;
  logic [31:0] src_addr;
  logic [7:0] src_data;
  logic src_ack;

  logic fb_we;
  logic [FB_ADDR_W-1:0] fb_addr;
  logic [15:0] fb_wdata;
  logic busy;
  logic blit_irq;
  logic [15:0] dma_palette;
  logic dbg_q_overflow;
  logic [8:0] dbg_q_highwater;

  // Constant non-zero source data makes every mode-3 output pixel observable.
  assign src_data = 8'h11;
  assign src_ack = src_req;

  wolf_dma #(
    .TIMED_IRQ_PUMP(1'b1),
    .DRAIN_QUEUED_ON_STOP(1'b1),
    .NORMAL_Q_DEPTH(256)
  ) dut (
    .clk(clk), .rst(rst),
    .reg_we(reg_we), .reg_addr(reg_addr), .reg_wdata(reg_wdata),
    .reg_rdata(reg_rdata),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data),
    .src_ack(src_ack),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata),
    .fb_ack(1'b1), .wr_busy(1'b0),
    .busy(busy), .blit_irq(blit_irq), .dma_palette(dma_palette),
    .dbg_q_overflow(dbg_q_overflow),
    .dbg_q_highwater(dbg_q_highwater)
  );

  integer writes = 0;
  integer writes_before_pair = 0;
  integer cycles = 0;
  integer deferred_stops = 0;
  logic kill_seen = 1'b0;

  always @(posedge clk) begin
    if (rst) begin
      writes = 0;
      deferred_stops = 0;
      kill_seen = 1'b0;
    end else begin
      if (fb_we)
        writes = writes + 1;
      if (dut.queued_stop_defer_w)
        deferred_stops = deferred_stops + 1;
      if (dut.kill_enter_w)
        kill_seen = 1'b1;
    end
  end

  task automatic write_reg(input logic [3:0] addr,
                           input logic [15:0] data);
    begin
      @(negedge clk);
      reg_addr = addr;
      reg_wdata = data;
      reg_we = 1'b1;
      @(negedge clk);
      reg_we = 1'b0;
    end
  endtask

  task automatic program_window;
    begin
      write_reg(4'hf, 16'h0020); // alternate bank: top/bottom
      write_reg(4'hc, 16'h0000);
      write_reg(4'hd, 16'h01ff);
      write_reg(4'hf, 16'h0000); // normal bank: left/right
      write_reg(4'hc, 16'h0000);
      write_reg(4'hd, 16'h03ff);
      write_reg(4'he, 16'h0000);
      write_reg(4'hf, 16'h0030);
    end
  endtask

  task automatic program_scaled_command;
    begin
      write_reg(4'h0, 16'h0000);
      write_reg(4'h2, 16'h0000);
      write_reg(4'h3, 16'h0000);
      write_reg(4'h4, 16'd16);
      write_reg(4'h5, 16'd16);
      write_reg(4'h6, WIDTH[15:0]);
      write_reg(4'h7, HEIGHT[15:0]);
      write_reg(4'h8, 16'h2300);
      write_reg(4'h9, 16'h0000);
      write_reg(4'ha, XSTEP[15:0]);
      write_reg(4'hb, YSTEP[15:0]);
    end
  endtask

  initial begin
    repeat (6) @(posedge clk);
    @(negedge clk);
    rst = 1'b0;

    program_window();
    program_scaled_command();
    write_reg(4'h1, CMD_GO);

    // Enter the scaled pixel loop with visible work already committed.  The
    // command must still be the only physical command, with its scaled modeled
    // cadence active so the timeout-pair compatibility path remains available.
    begin : wait_for_active_scaled_draw
      for (cycles = 0; cycles < 20000; cycles = cycles + 1) begin
        @(posedge clk);
        #1;
        if ((writes >= 32) && busy && dut.scale_c &&
            (dut.normal_q_count == 0)) begin
          if (!dut.cadence_valid_r)
            $fatal(1, "setup error: scaled command did not arm cadence");
          disable wait_for_active_scaled_draw;
        end
      end
      $fatal(1, "setup timeout: scaled command never reached the active draw corner");
    end

    writes_before_pair = writes;
    $display("SCALED_TIMEOUT_ARM: writes=%0d expected=%0d qcount=%0d cadence=%0b busy=%0b",
             writes_before_pair, EXPECT_PIXELS, dut.normal_q_count,
             dut.cadence_valid_r, busy);

    // MAIN.ASM's timeout path emits two nearby zero-DGO stores.  No queued GO
    // exists here, so the scaled cadence itself must preserve the transfer.
    write_reg(4'h1, CMD_STOP);
    write_reg(4'h1, CMD_STOP);

    begin : wait_for_completion_or_kill
      for (cycles = 0; cycles < 250000; cycles = cycles + 1) begin
        @(posedge clk);
        #1;
        if ((!busy && (writes < EXPECT_PIXELS)) ||
            (blit_irq && (writes == EXPECT_PIXELS)))
          disable wait_for_completion_or_kill;
      end
      $fatal(1, "timeout: scaled transfer neither completed nor reached the known kill");
    end

    // Allow any already-accepted framebuffer entry to retire before measuring
    // the final visible truncation.
    repeat (16) @(posedge clk);

    if (writes != EXPECT_PIXELS) begin
      $display("FAIL[scaled-timeout-pair]: visible writes=%0d/%0d before_pair=%0d busy=%0b irq=%0b qcount=%0d deferred=%0d kill_seen=%0b",
               writes, EXPECT_PIXELS, writes_before_pair, busy, blit_irq,
               dut.normal_q_count, deferred_stops, kill_seen);
      $fatal(1, "scaled timeout pair truncated a MAME-complete blit");
    end
    if (!blit_irq)
      $fatal(1, "scaled command completed visibly but did not assert dma_done");
    if (dbg_q_overflow)
      $fatal(1, "scaled timeout test unexpectedly overflowed the normal queue");

    $display("PASS: scaled timeout pair preserves all %0d MAME-equivalent pixels",
             EXPECT_PIXELS);
    $finish;
  end
endmodule

`default_nettype wire
