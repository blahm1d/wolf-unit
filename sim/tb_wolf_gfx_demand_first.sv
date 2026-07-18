`timescale 1ns/1ps
`default_nettype none

module tb_wolf_gfx_demand_first;
  localparam [28:0] GFX_DDR_BASE = 29'h6800000;
  localparam [31:0] FAR_BYTE = 32'h00000800;
  localparam [21:0] FAR_LINE = FAR_BYTE[24:3];

  logic clk = 0;
  always #5 clk = ~clk;
  logic rst = 1, sdram_por = 1;
  logic src_req = 0;
  logic [31:0] src_addr = 0;
  wire [7:0] src_data;
  wire src_ack;
  wire [28:0] ddram_addr;
  wire [7:0] ddram_burstcnt;
  wire ddram_rd, ddram_we;
  wire [63:0] ddram_din;
  wire [7:0] ddram_be;
  wire ddram_busy;
  wire [63:0] ddram_dout;
  wire ddram_dout_ready;
  wire [31:0] model_errors;
  logic armed = 0;
  logic captured = 0;
  logic [28:0] first_addr = 0;

  wolf_gfx_ddr_top #(.GFX_DDR_BASE(GFX_DDR_BASE)) dut (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .cg_req(1'b0), .cg_addr(26'd0), .cg_data(), .cg_ack(),
    .dl_wr(1'b0), .dl_addr(25'd0), .dl_data(8'd0), .dl_ack(), .dl_idle(),
    .dbg_wbeats(), .dbg_srd(), .dbg_cgrd(),
    .ddram_addr(ddram_addr), .ddram_burstcnt(ddram_burstcnt),
    .ddram_rd(ddram_rd), .ddram_we(ddram_we), .ddram_din(ddram_din), .ddram_be(ddram_be),
    .ddram_busy(ddram_busy), .ddram_dout(ddram_dout), .ddram_dout_ready(ddram_dout_ready));

  ddr3_avalon_model #(.BASE(GFX_DDR_BASE), .SW(12)) mem (
    .clk(clk), .rst(sdram_por), .addr(ddram_addr), .burstcnt(ddram_burstcnt),
    .rd(ddram_rd), .we(ddram_we), .din(ddram_din), .be(ddram_be),
    .busy(ddram_busy), .dout(ddram_dout), .dout_ready(ddram_dout_ready),
    .cfg_busy(8'd2), .cfg_rlat(8'd12), .cfg_maxburst(8'd1), .cfg_gapevery(8'd0),
    .cfg_ignore_be(1'b0), .cfg_write_lat(8'd0), .err_count(model_errors));

  always @(posedge clk)
    if (armed && !captured && ddram_rd) begin
      captured <= 1'b1;
      first_addr <= ddram_addr;
    end

  initial begin
    integer guard;
    mem.mem[0] = 64'h0807060504030201;
    mem.mem[FAR_LINE] = 64'h8877665544332211;
    repeat (5) @(posedge clk);
    rst <= 1'b0;
    sdram_por <= 1'b0;
    repeat (3) @(posedge clk);

    // Fill line zero, which makes the owner want speculative line one.
    src_addr <= 32'd0;
    src_req <= 1'b1;
    guard = 0;
    while (!src_ack && guard < 1000) begin @(negedge clk); guard = guard + 1; end
    if (guard >= 1000) begin $display("FAIL: seed read timeout"); $finish; end

    // Keep req asserted but jump to a distant line immediately after ACK. The
    // fresh miss is visible before src_pend; it must beat line-one prefetch.
    src_addr <= FAR_BYTE;
    armed <= 1'b1;
    guard = 0;
    while (src_ack && guard < 1000) begin @(negedge clk); guard = guard + 1; end
    while (!src_ack && guard < 1000) begin @(negedge clk); guard = guard + 1; end
    @(negedge clk);
    if (guard >= 1000)
      $display("FAIL: demand read timeout");
    else if (!captured)
      $display("FAIL: no DDR demand transaction captured");
    else if (first_addr != (GFX_DDR_BASE + FAR_LINE))
      $display("FAIL: prefetch issued before demand first=%08h expected=%08h",
               first_addr, GFX_DDR_BASE + FAR_LINE);
    else if (src_data !== 8'h11)
      $display("FAIL: demand data=%02h expected=11", src_data);
    else if (model_errors != 0)
      $display("FAIL: DDR model errors=%0d", model_errors);
    else
      $display("PASS: fresh graphics demand preempts speculative prefetch");
    $finish;
  end

  initial begin
    repeat (10000) @(posedge clk);
    $display("FAIL: graphics demand-first timeout");
    $finish;
  end
endmodule

`default_nettype wire
