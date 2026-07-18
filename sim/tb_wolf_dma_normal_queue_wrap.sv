// Prove that the block-RAM normal-command FIFO preserves command images across
// repeated bursts. Occupancy stays well below the depth while the total
// push/pop count crosses the physical entry 255 -> 0 boundary.
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_dma_normal_queue_wrap;
  import wolf_pkg::*;

  localparam integer QUEUE_DEPTH = 256;

  logic clk = 0;
  always #5 clk = ~clk;

  logic rst = 1;
  logic reg_we = 0;
  logic [3:0] reg_addr = 0;
  logic [15:0] reg_wdata = 0;
  wire [15:0] reg_rdata;
  wire src_req;
  wire [31:0] src_addr;
  logic [7:0] src_data = 8'h01;
  wire src_ack = src_req;
  wire fb_we;
  wire [FB_ADDR_W-1:0] fb_addr;
  wire [15:0] fb_wdata;
  wire fb_ack = fb_we;
  logic wr_busy = 0;
  wire busy, blit_irq;
  wire [15:0] dma_palette;

  wolf_dma #(.NORMAL_Q_DEPTH(QUEUE_DEPTH)) u_dma (
    .clk(clk), .rst(rst),
    .reg_we(reg_we), .reg_addr(reg_addr), .reg_wdata(reg_wdata), .reg_rdata(reg_rdata),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack),
    .wr_busy(wr_busy), .busy(busy), .blit_irq(blit_irq), .dma_palette(dma_palette));

  localparam integer QUEUED_COMMANDS = 272;
  localparam integer COMMANDS = QUEUED_COMMANDS + 8;

  logic [15:0] expected_x [0:COMMANDS-1];
  logic [15:0] expected_y [0:COMMANDS-1];
  logic [15:0] expected_w [0:COMMANDS-1];
  logic [15:0] expected_h [0:COMMANDS-1];
  logic [15:0] expected_color [0:COMMANDS-1];
  integer issued = 0;
  integer setup_count = 0;
  integer mismatches = 0;
  integer first_mismatch = -1;
  integer max_q_count = 0;
  integer max_wptr = 0;
  integer max_rptr = 0;

  task automatic dma_write(input [3:0] addr, input [15:0] data);
    begin
      reg_we <= 1'b1;
      reg_addr <= addr;
      reg_wdata <= data;
      @(posedge clk);
      reg_we <= 1'b0;
      @(posedge clk);
    end
  endtask

  task automatic issue_fill(
    input [15:0] x,
    input [15:0] y,
    input [15:0] width,
    input [15:0] height,
    input [15:0] color
  );
    begin
      expected_x[issued] = x;
      expected_y[issued] = y;
      expected_w[issued] = width;
      expected_h[issued] = height;
      expected_color[issued] = color;
      dma_write(4'h4, x);
      dma_write(4'h5, y);
      dma_write(4'h6, width);
      dma_write(4'h7, height);
      dma_write(4'h9, color);
      dma_write(4'h1, 16'h800c); // opaque COLOR/COLOR fill, no source traffic
      issued = issued + 1;
    end
  endtask

  task automatic issue_tiny_fill(
    input [15:0] x,
    input [15:0] color
  );
    begin
      expected_x[issued] = x;
      expected_y[issued] = 16'h0080;
      expected_w[issued] = 16'd1;
      expected_h[issued] = 16'd1;
      expected_color[issued] = color;
      dma_write(4'h4, x);
      dma_write(4'h9, color);
      dma_write(4'h1, 16'h800c);
      issued = issued + 1;
    end
  endtask

  always @(posedge clk) begin
    if (!rst) begin
      if (u_dma.normal_q_count > max_q_count) max_q_count = u_dma.normal_q_count;
      if (u_dma.normal_q_wptr > max_wptr) max_wptr = u_dma.normal_q_wptr;
      if (u_dma.normal_q_rptr > max_rptr) max_rptr = u_dma.normal_q_rptr;
      if (u_dma.state == 2) begin // S_SETUP
        if (setup_count >= issued + 1) begin
          $display("MISMATCH unexpected setup index=%0d issued=%0d", setup_count, issued);
          mismatches = mismatches + 1;
        end else if ((u_dma.s_cmd !== 16'h800c) ||
                     (u_dma.s_xstart !== expected_x[setup_count]) ||
                     (u_dma.s_ystart !== expected_y[setup_count]) ||
                     (u_dma.s_width !== expected_w[setup_count]) ||
                     (u_dma.s_height !== expected_h[setup_count]) ||
                     (u_dma.s_color !== expected_color[setup_count])) begin
          if (first_mismatch < 0) first_mismatch = setup_count;
          mismatches = mismatches + 1;
          $display("MISMATCH setup=%0d q=%0d wptr=%0d rptr=%0d expected x/y/w/h/c=%04h/%04h/%04h/%04h/%04h got=%04h/%04h/%04h/%04h/%04h cmd=%04h",
                   setup_count, u_dma.normal_q_count,
                   u_dma.normal_q_wptr, u_dma.normal_q_rptr,
                   expected_x[setup_count], expected_y[setup_count],
                   expected_w[setup_count], expected_h[setup_count],
                   expected_color[setup_count],
                   u_dma.s_xstart, u_dma.s_ystart, u_dma.s_width,
                   u_dma.s_height, u_dma.s_color, u_dma.s_cmd);
        end
        setup_count = setup_count + 1;
      end
    end
  end

  initial begin : run
    integer item, guard;
    integer held_q_count, held_rptr, held_setup_count;
    repeat (5) @(posedge clk);
    rst <= 1'b0;
    repeat (2) @(posedge clk);

    // Stable non-command registers and full-screen clipping bounds.
    dma_write(4'hf, 16'h0000);
    dma_write(4'hc, 16'h0000);
    dma_write(4'hd, 16'h01ff);
    dma_write(4'hf, 16'h0020);
    dma_write(4'hc, 16'h0000);
    dma_write(4'hd, 16'h01ff);
    dma_write(4'h8, 16'h1200);
    dma_write(4'ha, 16'h0100);
    dma_write(4'hb, 16'h0100);

    // One long immediate command gives the producer time to establish a queue.
    // The remaining commands are throttled between occupancies 8 and 16: the
    // queue never empties or fills while more than 256 total pushes cross its
    // physical boundary.
    issue_fill(16'd0, 16'd0, 16'd64, 16'd64, 16'h0040);
    dma_write(4'h5, 16'h0080);
    dma_write(4'h6, 16'd1);
    dma_write(4'h7, 16'd1);
    for (item = 0; item < QUEUED_COMMANDS; item = item + 1) begin
      if (u_dma.normal_q_count >= 16) begin
        guard = 0;
        while (u_dma.normal_q_count > 8 && guard < 500000) begin
          @(posedge clk);
          guard = guard + 1;
        end
        if (guard >= 500000) begin
          $display("FAIL: timeout throttling before queued command %0d", item);
          $finish;
        end
      end
      issue_tiny_fill(16'(item + 1), 16'(16'h0100 + item));
    end

    guard = 0;
    while ((busy || u_dma.normal_q_count != 0) && guard < 500000) begin
      @(posedge clk);
      guard = guard + 1;
    end
    if (guard >= 500000) begin
      $display("FAIL: timeout draining final queue");
      $finish;
    end

    // A GO arriving in S_DONE while downstream writes are still draining must
    // be queued. S_DONE cannot launch it directly until wr_busy falls.
    issue_fill(16'h0120, 16'h0090, 16'd1, 16'd1, 16'h0220);
    wr_busy = 1'b1;
    guard = 0;
    while (u_dma.state != 26 && guard < 10000) begin
      @(posedge clk);
      guard = guard + 1;
    end
    if (guard >= 10000) begin
      $display("FAIL: did not reach held S_DONE collision window");
      $finish;
    end
    dma_write(4'h5, 16'h0080);
    issue_tiny_fill(16'h0121, 16'h0221);
    if (u_dma.normal_q_count != 1)
      $display("FAIL: S_DONE/drain collision GO was not queued (q=%0d)",
               u_dma.normal_q_count);
    wr_busy = 1'b0;
    guard = 0;
    while ((busy || u_dma.normal_q_count != 0) && guard < 10000) begin
      @(posedge clk);
      guard = guard + 1;
    end
    if (guard >= 10000) begin
      $display("FAIL: S_DONE/drain collision did not retire");
      $finish;
    end

    // Exercise the other side of the same race: a GO accepted on the exact
    // edge where S_DONE is ready must also take the queue path. This avoids a
    // direct/live-register launch and must produce exactly one setup image.
    issue_fill(16'h0130, 16'h0090, 16'd1, 16'd1, 16'h0230);
    wr_busy = 1'b1;
    guard = 0;
    while (u_dma.state != 26 && guard < 10000) begin
      @(posedge clk);
      guard = guard + 1;
    end
    if (guard >= 10000) begin
      $display("FAIL: did not reach held S_DONE ready-edge window");
      $finish;
    end
    dma_write(4'h4, 16'h0131);
    dma_write(4'h5, 16'h0080);
    dma_write(4'h6, 16'd1);
    dma_write(4'h7, 16'd1);
    dma_write(4'h9, 16'h0231);
    expected_x[issued] = 16'h0131;
    expected_y[issued] = 16'h0080;
    expected_w[issued] = 16'd1;
    expected_h[issued] = 16'd1;
    expected_color[issued] = 16'h0231;
    issued = issued + 1;
    wr_busy = 1'b0;
    reg_we <= 1'b1;
    reg_addr <= 4'h1;
    reg_wdata <= 16'h800c;
    @(posedge clk);
    reg_we <= 1'b0;
    @(negedge clk);
    if ((u_dma.state != 26) || (u_dma.normal_q_count != 1))
      $display("FAIL: drained S_DONE GO bypassed queue (state=%0d q=%0d)",
               u_dma.state, u_dma.normal_q_count);
    @(posedge clk);
    guard = 0;
    while ((busy || u_dma.normal_q_count != 0) && guard < 10000) begin
      @(posedge clk);
      guard = guard + 1;
    end
    if (guard >= 10000) begin
      $display("FAIL: S_DONE ready-edge queued GO did not retire");
      $finish;
    end

    // STOP while queued work waits in S_DONE must freeze the queue. Resume is
    // control-only: it may not enqueue itself, and each stored command must
    // launch once while COMMAND[15] remains set until the final retirement.
    issue_fill(16'h0140, 16'h0090, 16'd1, 16'd1, 16'h0240);
    wr_busy = 1'b1;
    guard = 0;
    while (u_dma.state != 26 && guard < 10000) begin
      @(posedge clk);
      guard = guard + 1;
    end
    if (guard >= 10000) begin
      $display("FAIL: did not reach held S_DONE stop window");
      $finish;
    end
    dma_write(4'h5, 16'h0080);
    issue_tiny_fill(16'h0141, 16'h0241);
    issue_tiny_fill(16'h0142, 16'h0242);
    held_q_count = u_dma.normal_q_count;
    held_rptr = u_dma.normal_q_rptr;
    held_setup_count = setup_count;
    if (held_q_count != 2)
      $display("FAIL: queued STOP setup expected q=2, got q=%0d", held_q_count);
    dma_write(4'h1, 16'h0000);
    if (!u_dma.paused_r || (u_dma.state != 26) ||
        (u_dma.normal_q_count != held_q_count) ||
        (u_dma.normal_q_rptr != held_rptr) || (setup_count != held_setup_count))
      $display("FAIL: STOP consumed queued work paused=%0d state=%0d q=%0d rptr=%0d setup=%0d",
               u_dma.paused_r, u_dma.state, u_dma.normal_q_count,
               u_dma.normal_q_rptr, setup_count);
    if (reg_rdata[15] !== 1'b0)
      $display("FAIL: stopped DGO readback did not clear immediately (%04h)", reg_rdata);
    repeat (8) @(posedge clk);
    if ((u_dma.normal_q_count != held_q_count) ||
        (u_dma.normal_q_rptr != held_rptr) || (setup_count != held_setup_count))
      $display("FAIL: paused S_DONE queue moved q=%0d rptr=%0d setup=%0d",
               u_dma.normal_q_count, u_dma.normal_q_rptr, setup_count);
    wr_busy = 1'b0;
    dma_write(4'h1, 16'h800c);
    @(negedge clk);
    if ((u_dma.normal_q_count != held_q_count - 1) ||
        (reg_rdata[15] !== 1'b1) || blit_irq)
      $display("FAIL: resume handoff status q=%0d dgo=%0d irq=%0d",
               u_dma.normal_q_count, reg_rdata[15], blit_irq);
    guard = 0;
    while ((busy || u_dma.normal_q_count != 0) && guard < 10000) begin
      @(posedge clk);
      guard = guard + 1;
    end
    if (guard >= 10000) begin
      $display("FAIL: resumed queued S_DONE work did not retire");
      $finish;
    end
    if (reg_rdata[15] !== 1'b0 || busy || !blit_irq)
      $display("FAIL: final queued completion status dgo=%0d busy=%0d irq=%0d",
               reg_rdata[15], busy, blit_irq);

    repeat (10) @(posedge clk);
    $display("QUEUE_WRAP: issued=%0d setup=%0d mismatches=%0d first=%0d maxq=%0d max_wptr=%0d max_rptr=%0d",
             issued, setup_count, mismatches, first_mismatch,
             max_q_count, max_wptr, max_rptr);
    if (issued != COMMANDS || setup_count != COMMANDS)
      $display("FAIL: command count mismatch");
    else if (mismatches != 0)
      $display("FAIL: queued command image corrupted across FIFO pointer wrap");
    else if (max_q_count >= 32)
      $display("FAIL: test accidentally exercised queue pressure instead of pointer wrap");
    else if ((max_wptr != QUEUE_DEPTH-1) || (max_rptr != QUEUE_DEPTH-1))
      $display("FAIL: queue pointers never crossed the physical wrap boundary");
    else
      $display("PASS: 256-entry block-RAM normal queue wraps without corruption");
    $finish;
  end

  initial begin
    repeat (4_000_000) @(posedge clk);
    $display("FAIL: global timeout issued=%0d setup=%0d q=%0d", issued, setup_count,
             u_dma.normal_q_count);
    $finish;
  end
endmodule

`default_nettype wire
