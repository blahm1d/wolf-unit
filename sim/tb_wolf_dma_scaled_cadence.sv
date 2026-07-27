`timescale 1ns/1ps
`default_nettype none

// Exact MAME scaled dma_done geometry. The physical source path is held so
// only the software-visible cadence can complete these commands.
module tb_wolf_dma_scaled_cadence;
  import wolf_pkg::*;

  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic rst = 1'b1;
  logic reg_we = 1'b0;
  logic [3:0] reg_addr = 4'd0;
  logic [15:0] reg_wdata = 16'd0;
  logic [15:0] reg_rdata;
  logic src_req;
  logic [31:0] src_addr;
  logic fb_we;
  logic [FB_ADDR_W-1:0] fb_addr;
  logic [15:0] fb_wdata;
  logic busy;
  logic blit_irq;
  logic [15:0] dma_palette;
  logic dbg_q_overflow;
  logic [8:0] dbg_q_highwater;

  wolf_dma #(
    .TIMED_IRQ_PUMP(1'b1),
    .DRAIN_QUEUED_ON_STOP(1'b1),
    .NORMAL_Q_DEPTH(256)
  ) dut (
    .clk(clk), .rst(rst),
    .reg_we(reg_we), .reg_addr(reg_addr), .reg_wdata(reg_wdata),
    .reg_rdata(reg_rdata),
    .src_req(src_req), .src_addr(src_addr),
    .src_data(8'h11), .src_ack(1'b0),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata),
    .fb_ack(1'b1), .wr_busy(1'b0),
    .busy(busy), .blit_irq(blit_irq), .dma_palette(dma_palette),
    .dbg_q_overflow(dbg_q_overflow),
    .dbg_q_highwater(dbg_q_highwater)
  );

  integer fails = 0;
  integer cadence_ticks = 0;
  integer guard;

  always @(posedge clk)
    if (!rst && dut.cadence_valid_r && dut.cadence_pixel_tick_w)
      cadence_ticks = cadence_ticks + 1;

  task automatic fail(input string detail);
    begin
      $display("FAIL[scaled-cadence]: %0s", detail);
      fails = fails + 1;
    end
  endtask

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

  task automatic apply_reset;
    begin
      rst = 1'b1;
      reg_we = 1'b0;
      repeat (4) @(posedge clk);
      @(negedge clk);
      rst = 1'b0;
      cadence_ticks = 0;
    end
  endtask

  task automatic program_command(input integer width,
                                 input integer height,
                                 input integer xstep,
                                 input integer ystep);
    begin
      write_reg(4'hf, 16'h0020);
      write_reg(4'hc, 16'h0000);
      write_reg(4'hd, 16'h01ff);
      write_reg(4'hf, 16'h0000);
      write_reg(4'hc, 16'h0000);
      write_reg(4'hd, 16'h03ff);
      write_reg(4'he, 16'h0000);
      write_reg(4'hf, 16'h0030);
      write_reg(4'h0, 16'h0000);
      write_reg(4'h2, 16'h0000);
      write_reg(4'h3, 16'h0000);
      write_reg(4'h4, 16'd16);
      write_reg(4'h5, 16'd16);
      write_reg(4'h6, width[15:0]);
      write_reg(4'h7, height[15:0]);
      write_reg(4'h8, 16'h2300);
      write_reg(4'h9, 16'h0000);
      write_reg(4'ha, xstep[15:0]);
      write_reg(4'hb, ystep[15:0]);
      write_reg(4'h1, 16'hc003);
    end
  endtask

  task automatic expect_timed_ticks(input integer width,
                                    input integer height,
                                    input integer xstep,
                                    input integer ystep,
                                    input integer expected);
    begin
      apply_reset();
      program_command(width, height, xstep, ystep);
      guard = 0;
      while (!blit_irq && guard < 10000) begin
        @(posedge clk);
        #1;
        guard = guard + 1;
      end
      if (!blit_irq)
        fail($sformatf("%0dx%0d step %04x/%04x never asserted dma_done",
                       width, height, xstep, ystep));
      if (cadence_ticks != expected)
        fail($sformatf("%0dx%0d step %04x/%04x retired %0d ticks, expected %0d",
                       width, height, xstep, ystep,
                       cadence_ticks, expected));
      if (!busy || !src_req)
        fail("physical walker did not remain stalled behind modeled completion");
      reg_addr = 4'h1;
      #1;
      if (reg_rdata[15])
        fail("modeled dma_done left CPU-visible DMA_COMMAND busy set");
      $display("CADENCE: %0dx%0d step %04x/%04x ticks=%0d",
               width, height, xstep, ystep, cadence_ticks);
    end
  endtask

  initial begin
    // Both cases have a MAME floor product of 18. A ceil implementation would
    // incorrectly retire 21 and 28 ticks respectively.
    expect_timed_ticks(10, 3, 16'h0180, 16'h0100, 18);
    expect_timed_ticks(10, 5, 16'h0180, 16'h0180, 18);

    // MAME schedules a zero-delay dma_done when either scaled quotient is
    // zero, even though its synchronous draw loop has already rendered.
    apply_reset();
    program_command(1, 32, 16'h0200, 16'h0100);
    #1;
    if (!blit_irq)
      fail("zero-quotient command did not assert immediate dma_done");
    if (dut.cadence_valid_r || cadence_ticks != 0)
      fail("zero-quotient command incorrectly armed a positive cadence");
    if (!busy)
      fail("zero-quotient physical walker did not remain active");
    reg_addr = 4'h1;
    #1;
    if (reg_rdata[15])
      fail("zero-quotient dma_done left CPU-visible DMA_COMMAND busy set");
    $display("CADENCE: zero quotient asserted immediate dma_done");

    if (fails == 0) $display("PASS wolf_dma_scaled_cadence");
    else $fatal(1, "wolf_dma_scaled_cadence failed with %0d error(s)", fails);
    $finish;
  end
endmodule

`default_nettype wire
