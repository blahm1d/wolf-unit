// Documented Wolf DMA2 DGO halt/resume/kill semantics oracle.
//
// NBA Hangtime DOC/DMA2.DOC, "DMA #2 - GENERAL INFORMATION", item 2:
//   - the first control-register write with DGO=0 halts an active transfer;
//   - a later DGO=1 resumes that same transfer;
//   - two consecutive DGO=0 writes kill the transfer.
//
// This test measures one uninterrupted blit as its external write-trace
// reference. It then proves that a halted blit makes no internal or external
// progress, resumes to the exact reference trace, dies without a completion
// IRQ after the second stop, and leaves the DMA clean for a fresh command.
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_dma_dgo_semantics;
  import wolf_pkg::*;

  localparam logic [15:0] CMD_GO   = 16'hc002;
  localparam logic [15:0] CMD_STOP = 16'h4002;
  localparam logic [15:0] CMD_GO_8BPP   = 16'h8002;
  localparam logic [15:0] CMD_STOP_8BPP = 16'h0002;
  localparam logic [4:0]  STATE_IDLE   = 5'd0;
  localparam logic [4:0]  STATE_ROWCHK = 5'd3;
  localparam logic [4:0]  STATE_WR     = 5'd16;

  localparam int SRC_LATENCY      = 12;
  localparam int HALT_CYCLES      = 64;
  localparam int KILL_BOUND_CYCLES = 16;
  localparam int LOADED_KILL_BOUND_CYCLES = SRC_LATENCY + 16;
  localparam int MAX_RUN_CYCLES   = 60_000;
  localparam int MAX_WRITES       = 2_048;

  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic        rst = 1'b1;
  logic        reg_we = 1'b0;
  logic [3:0]  reg_addr = 4'd0;
  logic [15:0] reg_wdata = 16'd0;
  logic [15:0] reg_rdata;

  logic        src_req;
  logic [31:0] src_addr;
  logic [7:0]  src_data = 8'd0;
  logic        src_ack = 1'b0;

  logic                 fb_we;
  logic [FB_ADDR_W-1:0] fb_addr;
  logic [15:0]          fb_wdata;
  logic                 fb_ack = 1'b1;
  logic                 busy;
  logic                 blit_irq;
  logic [15:0]          dma_palette;

  wolf_dma dut (
    .clk(clk),
    .rst(rst),
    .reg_we(reg_we),
    .reg_addr(reg_addr),
    .reg_wdata(reg_wdata),
    .reg_rdata(reg_rdata),
    .src_req(src_req),
    .src_addr(src_addr),
    .src_data(src_data),
    .src_ack(src_ack),
    .fb_we(fb_we),
    .fb_addr(fb_addr),
    .fb_wdata(fb_wdata),
    .fb_ack(fb_ack),
    .wr_busy(1'b0),
    .busy(busy),
    .blit_irq(blit_irq),
    .dma_palette(dma_palette)
  );

  // Slow source model from tb_wolf_dma_stopw2.sv. A request must remain
  // asserted and at one address until the delayed acknowledgement arrives.
  integer src_wait = 0;
  integer protocol_errors = 0;
  logic   src_pending = 1'b0;
  logic   src_cooldown = 1'b0;
  logic   src_hold_ack = 1'b0;
  logic [31:0] pending_addr = 32'd0;

  always @(posedge clk) begin
    if (rst) begin
      src_data     <= 8'd0;
      src_ack      <= 1'b0;
      src_wait     <= 0;
      src_pending  <= 1'b0;
      src_cooldown <= 1'b0;
      pending_addr <= 32'd0;
    end else begin
      src_ack      <= 1'b0;
      src_cooldown <= 1'b0;

      if (!src_pending && !src_cooldown && src_req) begin
        src_pending <= 1'b1;
        pending_addr <= src_addr;
        src_wait <= 0;
      end else if (src_pending) begin
        if (!src_req) begin
          $display("FAIL[protocol]: src_req dropped before ack at t=%0t", $time);
          protocol_errors = protocol_errors + 1;
          src_pending <= 1'b0;
        end else if (src_addr !== pending_addr) begin
          $display("FAIL[protocol]: src_addr changed before ack %08x -> %08x at t=%0t",
                   pending_addr, src_addr, $time);
          protocol_errors = protocol_errors + 1;
          src_pending <= 1'b0;
        end else if ((src_wait >= SRC_LATENCY) && !src_hold_ack) begin
          // Always nonzero, so CMD_GO's copy-nonzero operation writes every pixel.
          src_data <= 8'h40 | pending_addr[5:0];
          src_ack <= 1'b1;
          src_pending <= 1'b0;
          src_cooldown <= 1'b1;
        end else begin
          src_wait <= src_wait + 1;
        end
      end
    end
  end

  logic [FB_ADDR_W-1:0] trace_addr [0:MAX_WRITES-1];
  logic [15:0]          trace_data [0:MAX_WRITES-1];
  logic [FB_ADDR_W-1:0] ref_addr   [0:MAX_WRITES-1];
  logic [15:0]          ref_data   [0:MAX_WRITES-1];
  integer trace_count = 0;
  integer ref_count = 0;
  integer irq_count = 0;
  integer ack_count = 0;
  logic   irq_q = 1'b0;
  logic   trace_overflow = 1'b0;

  always @(posedge clk) begin
    if (rst) begin
      trace_count = 0;
      irq_count = 0;
      ack_count = 0;
      irq_q = 1'b0;
      trace_overflow = 1'b0;
    end else begin
      if (fb_we && fb_ack) begin
        if (trace_count < MAX_WRITES) begin
          trace_addr[trace_count] = fb_addr;
          trace_data[trace_count] = fb_wdata;
          trace_count = trace_count + 1;
        end else begin
          trace_overflow = 1'b1;
        end
      end
      if (src_ack) ack_count = ack_count + 1;
      if (blit_irq && !irq_q) irq_count = irq_count + 1;
      irq_q = blit_irq;
    end
  end

  integer errors = 0;

  task automatic fail(input string phase, input string detail);
    begin
      $display("FAIL[%0s]: %0s", phase, detail);
      errors = errors + 1;
    end
  endtask

  task automatic drive_write(input logic [3:0] addr,
                             input logic [15:0] data);
    begin
      reg_addr = addr;
      reg_wdata = data;
      reg_we = 1'b1;
      @(negedge clk);
      reg_we = 1'b0;
    end
  endtask

  task automatic write_reg(input logic [3:0] addr,
                           input logic [15:0] data);
    begin
      @(negedge clk);
      drive_write(addr, data);
    end
  endtask

  task automatic apply_reset;
    begin
      @(negedge clk);
      rst = 1'b1;
      reg_we = 1'b0;
      fb_ack = 1'b1;
      src_hold_ack = 1'b0;
      repeat (6) @(posedge clk);
      @(negedge clk);
      rst = 1'b0;
    end
  endtask

  task automatic clear_observers;
    begin
      trace_count = 0;
      irq_count = 0;
      ack_count = 0;
      irq_q = blit_irq;
      trace_overflow = 1'b0;
    end
  endtask

  // Captured UMK3 10x12 command used by tb_wolf_dma_stopw2.sv, with a full
  // clip window. The final COMMAND write is separate so a fresh-run trace can
  // be armed immediately before DGO=1.
  task automatic program_blit;
    begin
      write_reg(4'hF, 16'h0020);
      write_reg(4'hC, 16'h0000);
      write_reg(4'hD, 16'h00fd);
      write_reg(4'hF, 16'h0000);
      write_reg(4'hC, 16'h0000);
      write_reg(4'hD, 16'h01ff);
      write_reg(4'h0, 16'h0000);
      write_reg(4'h2, 16'hafe6);
      write_reg(4'h3, 16'h0bd9);
      write_reg(4'h4, 16'h015a);
      write_reg(4'h5, 16'h0050);
      write_reg(4'h6, 16'h000a);
      write_reg(4'h7, 16'h000c);
      write_reg(4'h8, 16'h0303);
      write_reg(4'h9, 16'h0000);
      write_reg(4'hA, 16'h0100);
      write_reg(4'hB, 16'h0100);
      write_reg(4'hE, 16'h0000);
      write_reg(4'hF, 16'h0030);
    end
  endtask

  task automatic start_blit;
    begin
      @(negedge clk);
      drive_write(4'h1, CMD_GO);
    end
  endtask

  task automatic start_loaded_blit;
    begin
      @(negedge clk);
      drive_write(4'h1, CMD_GO_8BPP);
    end
  endtask

  task automatic wait_for_completion(output logic completed,
                                     output integer elapsed);
    integer k;
    begin : wait_block
      completed = 1'b0;
      elapsed = MAX_RUN_CYCLES;
      for (k = 1; k <= MAX_RUN_CYCLES; k = k + 1) begin
        @(posedge clk);
        #1;
        if (blit_irq === 1'b1) begin
          completed = 1'b1;
          elapsed = k;
          disable wait_block;
        end
      end
    end
  endtask

  task automatic wait_for_stop_point(output logic found);
    integer k;
    begin : stop_wait
      found = 1'b0;
      for (k = 0; k < MAX_RUN_CYCLES; k = k + 1) begin
        @(negedge clk);
        // S_ROWCHK is a handshake-free cycle between rows. Stopping here
        // avoids assigning an in-flight source or framebuffer transaction
        // any semantics beyond those stated in DMA2.DOC.
        if ((dut.state == STATE_ROWCHK) && (trace_count >= 10) &&
            !src_req && !fb_we) begin
          found = 1'b1;
          disable stop_wait;
        end
      end
    end
  endtask

  task automatic wait_for_source_stop_point(output logic found);
    integer k;
    begin : source_stop_wait
      found = 1'b0;
      for (k = 0; k < MAX_RUN_CYCLES; k = k + 1) begin
        @(negedge clk);
        if (busy && src_pending && src_req && (trace_count >= 10) &&
            (src_wait >= 2) && (src_wait <= (SRC_LATENCY - 4))) begin
          found = 1'b1;
          disable source_stop_wait;
        end
      end
    end
  endtask

  task automatic wait_for_paused(output logic found);
    integer k;
    begin : pause_wait
      found = 1'b0;
      for (k = 0; k < (SRC_LATENCY + 16); k = k + 1) begin
        @(posedge clk);
        #1;
        if (dut.paused_r) begin
          found = 1'b1;
          disable pause_wait;
        end
      end
    end
  endtask

  task automatic wait_for_fb_stall(output logic found);
    integer k;
    logic armed;
    begin : fb_stall_wait
      found = 1'b0;
      armed = 1'b0;
      for (k = 0; k < MAX_RUN_CYCLES; k = k + 1) begin
        @(negedge clk);
        if (!armed && (trace_count >= 10) && (dut.state == STATE_WR)) begin
          fb_ack = 1'b0;
          armed = 1'b1;
        end else if (armed && (dut.state == STATE_WR) && fb_we) begin
          found = 1'b1;
          disable fb_stall_wait;
        end
      end
    end
  endtask

  // Build the loaded-kill corner deliberately. With an 8-bpp copy every new
  // pixel needs a new source byte. Holding one active framebuffer request
  // therefore lets four later writes fill the local FIFO, then leaves the
  // walker blocked on the fifth pixel's source request.
  task automatic wait_for_loaded_kill_point(output logic found);
    integer k;
    logic writer_stalled;
    begin : loaded_kill_wait
      found = 1'b0;
      writer_stalled = 1'b0;
      loaded_active_writer_seen = 1'b0;
      loaded_fifo_full_seen = 1'b0;
      loaded_source_stall_seen = 1'b0;
      loaded_double_stop_seen = 1'b0;
      loaded_discard_seen = 1'b0;
      loaded_active_ack_seen = 1'b0;
      loaded_source_ack_seen = 1'b0;

      for (k = 0; k < MAX_RUN_CYCLES; k = k + 1) begin
        @(negedge clk);
        if (!writer_stalled && (trace_count >= 10) && fb_we &&
            dut.fb_writer_active_r) begin
          fb_ack = 1'b0;
          writer_stalled = 1'b1;
          loaded_active_writer_seen = 1'b1;
        end

        if (writer_stalled && (dut.fbq_count_r == 3'd4))
          loaded_fifo_full_seen = 1'b1;

        if (writer_stalled && loaded_fifo_full_seen && fb_we &&
            dut.fb_writer_active_r && (dut.fbq_count_r == 3'd4) &&
            src_pending && src_req && (src_wait < SRC_LATENCY)) begin
          src_hold_ack = 1'b1;
          loaded_source_stall_seen = 1'b1;
          found = 1'b1;
          disable loaded_kill_wait;
        end
      end
    end
  endtask

  task automatic compare_to_reference(input string phase);
    integer n;
    integer limit;
    logic mismatch;
    begin
      if (trace_count != ref_count)
        fail(phase, $sformatf("write count %0d != uninterrupted reference %0d",
                              trace_count, ref_count));

      limit = (trace_count < ref_count) ? trace_count : ref_count;
      mismatch = 1'b0;
      for (n = 0; n < limit; n = n + 1) begin
        if (!mismatch && ((trace_addr[n] !== ref_addr[n]) ||
                          (trace_data[n] !== ref_data[n]))) begin
          fail(phase, $sformatf("first trace mismatch at write %0d: got %05x %04x, expected %05x %04x",
                                n, trace_addr[n], trace_data[n],
                                ref_addr[n], ref_data[n]));
          mismatch = 1'b1;
        end
      end
    end
  endtask

  logic [4:0]          held_state;
  logic [31:0]         held_src_addr;
  logic [31:0]         held_offset;
  logic [31:0]         held_work_offset;
  logic signed [31:0]  held_ix;
  logic signed [31:0]  held_iy;
  logic [9:0]          held_sx;
  logic [8:0]          held_sy;
  logic [FB_ADDR_W-1:0] held_fb_addr;
  logic                held_src_req;
  integer              held_writes;
  integer              held_acks;
  integer              held_irqs;

  task automatic snapshot_progress;
    begin
      held_state = dut.state;
      held_src_addr = src_addr;
      held_offset = dut.offset_r;
      held_work_offset = dut.o_r;
      held_ix = dut.ix;
      held_iy = dut.iy;
      held_sx = dut.sx;
      held_sy = dut.sy;
      held_fb_addr = fb_addr;
      held_src_req = src_req;
      held_writes = trace_count;
      held_acks = ack_count;
      held_irqs = irq_count;
    end
  endtask

  task automatic require_halted(input string phase, input integer cycles);
    integer k;
    logic state_reported;
    logic source_reported;
    logic destination_reported;
    logic write_reported;
    logic irq_reported;
    begin
      state_reported = 1'b0;
      source_reported = 1'b0;
      destination_reported = 1'b0;
      write_reported = 1'b0;
      irq_reported = 1'b0;

      for (k = 1; k <= cycles; k = k + 1) begin
        @(posedge clk);
        #1;
        if (!state_reported && (dut.state !== held_state)) begin
          fail(phase, $sformatf("FSM advanced on halted cycle %0d: state %0d -> %0d",
                                k, held_state, dut.state));
          state_reported = 1'b1;
        end
        if (!source_reported &&
            ((src_addr !== held_src_addr) || (src_req !== held_src_req) ||
             (dut.offset_r !== held_offset) || (dut.o_r !== held_work_offset) ||
             (dut.ix !== held_ix) || (dut.iy !== held_iy) ||
             (ack_count != held_acks))) begin
          fail(phase, $sformatf("source progress on halted cycle %0d: addr %08x->%08x offset %08x->%08x ix %0d->%0d acks %0d->%0d",
                                k, held_src_addr, src_addr, held_offset, dut.offset_r,
                                held_ix, dut.ix, held_acks, ack_count));
          source_reported = 1'b1;
        end
        if (!destination_reported &&
            ((fb_addr !== held_fb_addr) || (dut.sx !== held_sx) ||
             (dut.sy !== held_sy))) begin
          fail(phase, $sformatf("destination progress on halted cycle %0d: fb_addr %05x->%05x sx %0d->%0d sy %0d->%0d",
                                k, held_fb_addr, fb_addr, held_sx, dut.sx,
                                held_sy, dut.sy));
          destination_reported = 1'b1;
        end
        if (!write_reported && ((trace_count != held_writes) || fb_we)) begin
          fail(phase, $sformatf("framebuffer write progress on halted cycle %0d: writes %0d->%0d fb_we=%0b",
                                k, held_writes, trace_count, fb_we));
          write_reported = 1'b1;
        end
        if (!irq_reported && ((irq_count != held_irqs) || blit_irq)) begin
          fail(phase, $sformatf("completion IRQ asserted while halted on cycle %0d",
                                k));
          irq_reported = 1'b1;
        end
      end
    end
  endtask

  task automatic require_fb_stalled(input integer cycles);
    integer k;
    logic progress_reported;
    logic request_reported;
    logic irq_reported;
    begin
      progress_reported = 1'b0;
      request_reported = 1'b0;
      irq_reported = 1'b0;
      for (k = 1; k <= cycles; k = k + 1) begin
        @(posedge clk);
        #1;
        if (!progress_reported &&
            ((dut.state !== held_state) || (fb_addr !== held_fb_addr) ||
             (dut.ix !== held_ix) || (dut.iy !== held_iy) ||
             (dut.sx !== held_sx) || (dut.sy !== held_sy) ||
             (trace_count != held_writes))) begin
          fail("fb-boundary", $sformatf("stalled framebuffer transaction progressed on cycle %0d: state %0d->%0d addr %05x->%05x writes %0d->%0d",
                                        k, held_state, dut.state, held_fb_addr,
                                        fb_addr, held_writes, trace_count));
          progress_reported = 1'b1;
        end
        if (!request_reported && !fb_we) begin
          fail("fb-boundary", $sformatf("fb_we dropped before fb_ack on cycle %0d", k));
          request_reported = 1'b1;
        end
        if (!irq_reported && ((irq_count != held_irqs) || blit_irq)) begin
          fail("fb-boundary", $sformatf("completion IRQ asserted during stalled write on cycle %0d", k));
          irq_reported = 1'b1;
        end
      end
    end
  endtask

  integer ref_cycles;
  integer pause_cycles;
  integer fb_pause_cycles;
  integer fresh_cycles;
  integer n;
  integer writes_at_kill;
  integer irqs_at_kill;
  integer watch_cycles;
  integer writes_before_stop;
  integer loaded_fifo_at_stop;
  integer loaded_writes_before_ack;
  integer loaded_acks_before_release;
  integer loaded_irqs_before_kill;
  integer loaded_fresh_cycles;
  logic completed;
  logic stop_found;
  logic pause_found;
  logic killed_in_bound;
  logic loaded_active_writer_seen;
  logic loaded_fifo_full_seen;
  logic loaded_source_stall_seen;
  logic loaded_double_stop_seen;
  logic loaded_discard_seen;
  logic loaded_active_ack_seen;
  logic loaded_source_ack_seen;
  logic [FB_ADDR_W-1:0] loaded_fb_addr;
  logic [15:0] loaded_fb_data;
  logic [31:0] loaded_src_addr;

  initial begin
    // (0) Uninterrupted transfer: establish the exact external oracle.
    apply_reset();
    program_blit();
    start_blit();
    wait_for_completion(completed, ref_cycles);
    repeat (3) @(posedge clk);
    #1;
    if (!completed) begin
      fail("reference", "uninterrupted transfer timed out");
    end else if ((trace_count < 60) || (irq_count != 1)) begin
      fail("reference", $sformatf("harness produced writes=%0d irqs=%0d",
                                   trace_count, irq_count));
    end
    ref_count = trace_count;
    for (n = 0; n < ref_count; n = n + 1) begin
      ref_addr[n] = trace_addr[n];
      ref_data[n] = trace_data[n];
    end
    $display("REF: uninterrupted transfer writes=%0d cycles=%0d", ref_count, ref_cycles);

    // (1) One DGO=0 pauses; DGO=1 resumes the exact in-flight transfer.
    apply_reset();
    program_blit();
    start_blit();
    wait_for_source_stop_point(stop_found);
    if (!stop_found) begin
      fail("halt", "no active delayed-source stop point found");
    end else begin
      // Stop with src_req already outstanding. The request/address must remain
      // valid through its ack; only the successor state is allowed to pause.
      writes_before_stop = trace_count;
      drive_write(4'h1, CMD_STOP);
      wait_for_paused(pause_found);
      if (!pause_found) begin
        fail("halt", "DGO=0 did not pause after the outstanding source ack");
      end else begin
        if (trace_count != writes_before_stop)
          fail("halt-boundary", $sformatf("framebuffer advanced before source-safe pause: writes %0d->%0d",
                                          writes_before_stop, trace_count));
        snapshot_progress();
        $display("HALT: first DGO=0 drained source ack and paused at state=%0d writes=%0d src=%08x fb=%05x",
                 held_state, held_writes, held_src_addr, held_fb_addr);
        require_halted("halt", HALT_CYCLES);
      end

      write_reg(4'h1, CMD_GO);
      wait_for_completion(completed, pause_cycles);
      repeat (3) @(posedge clk);
      #1;
      if (!completed)
        fail("resume", "DGO=1 did not complete the preserved transfer");
      if (irq_count != 1)
        fail("resume", $sformatf("completion IRQ count %0d != 1", irq_count));
      compare_to_reference("resume");
    end

    // Repeat the pause/resume proof with a level-held framebuffer write. The
    // first zero must not drop or advance it; pause begins only after one ack.
    apply_reset();
    fb_ack = 1'b1;
    program_blit();
    start_blit();
    wait_for_fb_stall(stop_found);
    if (!stop_found) begin
      fail("fb-boundary", "no active stalled framebuffer write found");
    end else begin
      drive_write(4'h1, CMD_STOP);
      #1;
      snapshot_progress();
      require_fb_stalled(8);

      @(negedge clk);
      fb_ack = 1'b1;
      @(posedge clk);
      #1;
      @(negedge clk);
      fb_ack = 1'b0;
      wait_for_paused(pause_found);
      if (!pause_found) begin
        fail("fb-boundary", "DGO=0 did not pause after framebuffer ack");
      end else begin
        snapshot_progress();
        require_halted("fb-halt", 16);
      end

      @(negedge clk);
      fb_ack = 1'b1;
      write_reg(4'h1, CMD_GO);
      wait_for_completion(completed, fb_pause_cycles);
      repeat (3) @(posedge clk);
      #1;
      if (!completed)
        fail("fb-resume", "DGO=1 did not complete after framebuffer-safe pause");
      if (irq_count != 1)
        fail("fb-resume", $sformatf("completion IRQ count %0d != 1", irq_count));
      compare_to_reference("fb-resume");
    end

    // (2) A second consecutive DGO=0 kills with no completion IRQ or tail.
    // (3) Without resetting the DMA, a subsequent fresh command starts clean.
    apply_reset();
    program_blit();
    start_blit();
    wait_for_stop_point(stop_found);
    if (!stop_found) begin
      fail("kill", "no active row-boundary stop point found");
    end else begin
      drive_write(4'h1, CMD_STOP);
      #1;
      snapshot_progress();
      require_halted("kill-first-stop", 16);

      write_reg(4'h1, CMD_STOP);
      writes_at_kill = trace_count;
      irqs_at_kill = irq_count;
      killed_in_bound = 1'b0;
      for (n = 1; n <= KILL_BOUND_CYCLES; n = n + 1) begin
        @(posedge clk);
        #1;
        if ((dut.state == STATE_IDLE) && !busy)
          killed_in_bound = 1'b1;
      end
      if (!killed_in_bound)
        fail("kill", $sformatf("second DGO=0 did not reach idle within %0d cycles: state=%0d busy=%0b writes=%0d",
                                KILL_BOUND_CYCLES, dut.state, busy, trace_count));

      // One full reference latency is longer than the killed transfer's
      // remaining lifetime. Any write or IRQ in this window is stale progress.
      watch_cycles = ref_cycles + 128;
      repeat (watch_cycles) @(posedge clk);
      #1;
      if (trace_count != writes_at_kill)
        fail("kill", $sformatf("killed transfer kept writing: %0d -> %0d writes",
                                writes_at_kill, trace_count));
      if ((irq_count != irqs_at_kill) || blit_irq)
        fail("kill", $sformatf("killed transfer raised a completion IRQ: edges %0d -> %0d level=%0b",
                                irqs_at_kill, irq_count, blit_irq));

      program_blit();
      clear_observers();
      start_blit();
      wait_for_completion(completed, fresh_cycles);
      repeat (3) @(posedge clk);
      #1;
      if (!completed)
        fail("fresh", "post-kill command did not complete");
      if (irq_count != 1)
        fail("fresh", $sformatf("post-kill completion IRQ count %0d != 1", irq_count));
      compare_to_reference("fresh");
    end

    // (4) Kill while every local path is loaded. Hold an asserted framebuffer
    // request, fill all four queued entries, and stall a source request. The
    // second zero arrives before either transaction from the first stop can
    // drain. Only the already-asserted framebuffer request may complete.
    apply_reset();
    program_blit();
    start_loaded_blit();
    wait_for_loaded_kill_point(stop_found);
    if (!stop_found) begin
      fail("loaded-kill-coverage", "did not reach active writer + full FIFO + pending source request");
    end else begin
      loaded_fifo_at_stop = dut.fbq_count_r;
      loaded_writes_before_ack = trace_count;
      loaded_acks_before_release = ack_count;
      loaded_irqs_before_kill = irq_count;
      loaded_fb_addr = fb_addr;
      loaded_fb_data = fb_wdata;
      loaded_src_addr = src_addr;

      if (!loaded_active_writer_seen || !loaded_fifo_full_seen ||
          !loaded_source_stall_seen || (loaded_fifo_at_stop != 4))
        fail("loaded-kill-coverage", $sformatf("coverage flags writer=%0b full=%0b source=%0b fifo=%0d",
                                              loaded_active_writer_seen,
                                              loaded_fifo_full_seen,
                                              loaded_source_stall_seen,
                                              loaded_fifo_at_stop));
      if (!fb_we || fb_ack || !dut.fb_writer_active_r || !src_req ||
          !src_pending || !src_hold_ack)
        fail("loaded-kill-coverage", $sformatf("invalid loaded boundary fb_we=%0b fb_ack=%0b writer=%0b src_req=%0b src_pending=%0b src_hold=%0b",
                                              fb_we, fb_ack,
                                              dut.fb_writer_active_r, src_req,
                                              src_pending, src_hold_ack));
      $display("COVER[loaded-kill]: active fb=%05x/%04x held, fifo=%0d full, source=%08x pending",
               loaded_fb_addr, loaded_fb_data, loaded_fifo_at_stop,
               loaded_src_addr);

      // First zero requests a halt, but both held transactions prevent a
      // fully drained pause. Issue the second zero on the very next bus cycle.
      drive_write(4'h1, CMD_STOP_8BPP);
      #1;
      if (dut.paused_r || !dut.halt_pending_r || dut.kill_pending_r)
        fail("loaded-kill-order", $sformatf("first zero did not remain pending: pause=%0b halt=%0b kill=%0b",
                                           dut.paused_r, dut.halt_pending_r,
                                           dut.kill_pending_r));
      if (!fb_we || !dut.fb_writer_active_r || (fb_addr !== loaded_fb_addr) ||
          (fb_wdata !== loaded_fb_data) || !src_req ||
          (src_addr !== loaded_src_addr))
        fail("loaded-kill-order", "first zero disturbed a held framebuffer or source request");
      if ((trace_count != loaded_writes_before_ack) ||
          (ack_count != loaded_acks_before_release))
        fail("loaded-kill-order", "a held transaction completed before the second zero");

      loaded_double_stop_seen = !dut.paused_r && dut.halt_pending_r &&
                                fb_we && dut.fb_writer_active_r &&
                                src_req && src_pending;
      drive_write(4'h1, CMD_STOP_8BPP);
      #1;
      if (!loaded_double_stop_seen)
        fail("loaded-kill-coverage", "second zero was not issued before the first halt drained");
      if (!dut.kill_pending_r)
        fail("loaded-kill-order", "second zero did not latch a pending kill");

      loaded_discard_seen = (dut.fbq_count_r == 3'd0);
      if (!loaded_discard_seen)
        fail("loaded-kill-discard", $sformatf("queued writes survived second zero: fifo=%0d",
                                             dut.fbq_count_r));
      $display("COVER[loaded-kill]: second zero preceded drain; %0d queued writes discarded",
               loaded_fifo_at_stop);

      // Neither held request may be withdrawn while its acknowledgement is
      // blocked. The queued entries have already been discarded.
      for (n = 0; n < 6; n = n + 1) begin
        @(posedge clk);
        #1;
        if (!fb_we || !dut.fb_writer_active_r ||
            (fb_addr !== loaded_fb_addr) || (fb_wdata !== loaded_fb_data))
          fail("loaded-kill-fb-hold", $sformatf("active framebuffer request changed before ack on cycle %0d", n));
        if (!src_req || !src_pending || (src_addr !== loaded_src_addr))
          fail("loaded-kill-src-hold", $sformatf("source request changed before ack on cycle %0d", n));
        if ((trace_count != loaded_writes_before_ack) ||
            (ack_count != loaded_acks_before_release))
          fail("loaded-kill-hold", $sformatf("blocked transaction advanced on cycle %0d", n));
        if (!busy || (irq_count != loaded_irqs_before_kill) || blit_irq)
          fail("loaded-kill-hold", $sformatf("kill completed or raised IRQ before held requests drained on cycle %0d", n));
        if (dut.fbq_count_r != 3'd0)
          fail("loaded-kill-discard", $sformatf("discarded FIFO repopulated on cycle %0d: fifo=%0d",
                                               n, dut.fbq_count_r));
      end

      // Acknowledge only the request that was already asserted. Its address
      // and data must be the saved values, and no queued request may follow.
      @(negedge clk);
      fb_ack = 1'b1;
      @(posedge clk);
      #1;
      if ((trace_count != (loaded_writes_before_ack + 1)) ||
          (trace_addr[loaded_writes_before_ack] !== loaded_fb_addr) ||
          (trace_data[loaded_writes_before_ack] !== loaded_fb_data))
        fail("loaded-kill-fb-ack", $sformatf("active request did not complete exactly once: writes=%0d expected=%0d",
                                            trace_count,
                                            loaded_writes_before_ack + 1));
      if (fb_we || dut.fb_writer_active_r)
        fail("loaded-kill-fb-ack", "writer remained asserted after active request ack");
      if (!src_req || !src_pending || (src_addr !== loaded_src_addr) ||
          (ack_count != loaded_acks_before_release))
        fail("loaded-kill-src-hold", "source request changed while framebuffer request completed");
      loaded_active_ack_seen = 1'b1;
      $display("COVER[loaded-kill]: asserted framebuffer request completed once at %05x/%04x",
               loaded_fb_addr, loaded_fb_data);

      @(negedge clk);
      fb_ack = 1'b0;
      repeat (6) begin
        @(posedge clk);
        #1;
        if (fb_we || dut.fb_writer_active_r ||
            (trace_count != (loaded_writes_before_ack + 1)))
          fail("loaded-kill-tail", "queued framebuffer write escaped after the active request completed");
        if (!src_req || !src_pending || (src_addr !== loaded_src_addr) ||
            (ack_count != loaded_acks_before_release))
          fail("loaded-kill-src-hold", "source request dropped before its acknowledgement");
        if (!busy || (irq_count != loaded_irqs_before_kill) || blit_irq)
          fail("loaded-kill-tail", "kill completed or raised IRQ before source ack");
      end

      // Release the pending source request last. The request must remain valid
      // through that ack, after which the kill must reach idle in a tight bound.
      @(negedge clk);
      src_hold_ack = 1'b0;
      loaded_source_ack_seen = 1'b0;
      killed_in_bound = 1'b0;
      begin : loaded_kill_finish
        for (n = 1; n <= LOADED_KILL_BOUND_CYCLES; n = n + 1) begin
          @(posedge clk);
          #1;
          if (!loaded_source_ack_seen &&
              (ack_count == loaded_acks_before_release) &&
              (!src_req || (src_addr !== loaded_src_addr)))
            fail("loaded-kill-src-ack", $sformatf("source request dropped before ack on release cycle %0d", n));
          if (ack_count == (loaded_acks_before_release + 1))
            loaded_source_ack_seen = 1'b1;
          if ((dut.state == STATE_IDLE) && !busy)
            killed_in_bound = 1'b1;
          if (loaded_source_ack_seen && killed_in_bound)
            disable loaded_kill_finish;
        end
      end
      if (!loaded_source_ack_seen)
        fail("loaded-kill-src-ack", "held source request was never acknowledged");
      if (!killed_in_bound)
        fail("loaded-kill-bound", $sformatf("busy did not fall within %0d cycles after source release",
                                           LOADED_KILL_BOUND_CYCLES));
      if (trace_count != (loaded_writes_before_ack + 1))
        fail("loaded-kill-tail", $sformatf("queued writes escaped during kill completion: writes=%0d expected=%0d",
                                          trace_count,
                                          loaded_writes_before_ack + 1));
      if ((irq_count != loaded_irqs_before_kill) || blit_irq)
        fail("loaded-kill-irq", "loaded kill raised a completion IRQ");
      if (!loaded_double_stop_seen || !loaded_discard_seen ||
          !loaded_active_ack_seen || !loaded_source_ack_seen)
        fail("loaded-kill-coverage", $sformatf("completion flags double-stop=%0b discard=%0b fb-ack=%0b src-ack=%0b",
                                              loaded_double_stop_seen,
                                              loaded_discard_seen,
                                              loaded_active_ack_seen,
                                              loaded_source_ack_seen));
      $display("COVER[loaded-kill]: source ack preserved; busy fell with no IRQ and no queued tail");

      // Keep watching after idle: a stale FIFO entry must not emerge once the
      // pending-kill guard clears.
      repeat (32) begin
        @(posedge clk);
        #1;
        if (fb_we || dut.fb_writer_active_r ||
            (trace_count != (loaded_writes_before_ack + 1)))
          fail("loaded-kill-tail", "stale framebuffer write appeared after kill reached idle");
        if ((irq_count != loaded_irqs_before_kill) || blit_irq)
          fail("loaded-kill-irq", "completion IRQ appeared after loaded kill reached idle");
      end

      // No reset: prove the killed FIFO/walker state cannot contaminate a new
      // command by comparing its complete ordered trace to the reference.
      @(negedge clk);
      fb_ack = 1'b1;
      program_blit();
      clear_observers();
      start_blit();
      wait_for_completion(completed, loaded_fresh_cycles);
      repeat (3) @(posedge clk);
      #1;
      if (!completed)
        fail("loaded-kill-fresh", "post-loaded-kill command did not complete");
      if (irq_count != 1)
        fail("loaded-kill-fresh", $sformatf("post-loaded-kill completion IRQ count %0d != 1",
                                           irq_count));
      compare_to_reference("loaded-kill-fresh");
      $display("COVER[loaded-kill]: fresh command exact after loaded kill (%0d writes)",
               trace_count);
    end

    if (trace_overflow)
      fail("harness", $sformatf("trace exceeded MAX_WRITES=%0d", MAX_WRITES));
    if (protocol_errors != 0)
      fail("harness", $sformatf("source handshake errors=%0d", protocol_errors));

    if (errors == 0) begin
      $display("PASS: tb_wolf_dma_dgo_semantics (halt/resume exact, idle and loaded W*2 kill no IRQ, fresh starts clean)");
      $finish;
    end

    $display("RESULT: FAIL tb_wolf_dma_dgo_semantics errors=%0d", errors);
    $fatal(1, "documented DMA2 DGO semantics violated");
  end

  initial begin
    repeat (500_000) @(posedge clk);
    $fatal(1, "tb_wolf_dma_dgo_semantics global timeout");
  end

endmodule

`default_nettype wire
