`timescale 1ns/1ps
`default_nettype none

module tb_wolf_dma_queue_overflow;
  import wolf_pkg::*;

  localparam integer DEPTH = 8;
  logic clk = 0;
  always #5 clk = ~clk;

  logic rst = 1;
  logic reg_we = 0;
  logic [3:0] reg_addr = 0;
  logic [15:0] reg_wdata = 0;
  wire [15:0] reg_rdata;
  wire src_req;
  wire [31:0] src_addr;
  wire fb_we;
  wire [FB_ADDR_W-1:0] fb_addr;
  wire [15:0] fb_wdata;
  wire busy, blit_irq;
  wire [15:0] dma_palette;

  wolf_dma #(.NORMAL_Q_DEPTH(DEPTH)) dut (
    .clk(clk), .rst(rst),
    .reg_we(reg_we), .reg_addr(reg_addr), .reg_wdata(reg_wdata), .reg_rdata(reg_rdata),
    .src_req(src_req), .src_addr(src_addr), .src_data(8'h01), .src_ack(src_req),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_we),
    .wr_busy(1'b0), .busy(busy), .blit_irq(blit_irq), .dma_palette(dma_palette));

  task automatic wr(input [3:0] a, input [15:0] d);
    begin
      reg_we <= 1'b1; reg_addr <= a; reg_wdata <= d;
      @(posedge clk);
      reg_we <= 1'b0;
      @(posedge clk);
    end
  endtask

  initial begin
    integer i;
    repeat (5) @(posedge clk);
    rst <= 1'b0;
    repeat (2) @(posedge clk);

    // Keep one command active long enough to fill the deliberately tiny queue.
    wr(4'h4, 16'd0); wr(4'h5, 16'd0);
    wr(4'h6, 16'd128); wr(4'h7, 16'd128);
    wr(4'h9, 16'h0040); wr(4'h1, 16'h800c);
    for (i = 0; i < DEPTH + 1; i = i + 1) begin
      wr(4'h4, 16'(i + 1));
      wr(4'h1, 16'h800c);
    end

    @(negedge clk);
    if (dut.normal_q_count != DEPTH)
      $display("FAIL: queue did not fill count=%0d", dut.normal_q_count);
    else if (dut.normal_q_highwater_r != DEPTH)
      $display("FAIL: high-water=%0d expected=%0d", dut.normal_q_highwater_r, DEPTH);
    else if (!dut.normal_q_overflow_r)
      $display("FAIL: overflow was not recorded");
    else begin
      rst <= 1'b1;
      @(posedge clk); @(negedge clk);
      if (dut.normal_q_overflow_r || dut.normal_q_highwater_r != 0)
        $display("FAIL: reset did not clear queue telemetry");
      else
        $display("PASS: queue overflow and high-water telemetry are sticky and resettable");
    end
    $finish;
  end

  initial begin
    repeat (200000) @(posedge clk);
    $display("FAIL: queue overflow test timeout");
    $finish;
  end
endmodule

`default_nettype wire
