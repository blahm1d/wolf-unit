// tb_wolf_gfx_cg_starve.sv — is the CPU gfx-window read (cg) LIVE while a source run is
// active but momentarily not requesting?
//
// wolf_gfx_ddr_top.sv:434-441 (USE_STREAM_HINT=1, as wolf_top.sv:719 instantiates it):
//   dcs_safe  = !src_active || ((pf_left==0) && (pf_valid_count >= (src_stream?3:2)))
//   cg_safe_w = !src_active || dcs_safe
//   O_IDLE only grants cg when (cg_pend && !cg_done && cg_safe_w)   [:527]
// After a NON-SEQUENTIAL source demand the runway is reset to pf_goal=1, pf_left=1
// (:574-577), so the runway settles at pf_valid_count==1. 1 < 3 => cg_safe_w is FALSE,
// and pf_goal only grows on a further SEQUENTIAL src promotion (:418-419). With no src
// request in flight there is nothing to grow it.
//
// This probe holds src_active/src_stream HIGH (exactly what wolf_dma.sv:846-847 does for
// the whole of a busy 8-bpp unscaled command) with src_req LOW, and asks whether cg ever
// completes. PASS = cg is served. FAIL = cg is starved (no forward-progress guarantee).
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_gfx_cg_starve;
  localparam [28:0] GFX_DDR_BASE = 29'h6800000;

  logic clk = 0;
  always #5 clk = ~clk;
  logic rst = 1, sdram_por = 1;

  logic        src_req = 0;
  logic [31:0] src_addr = 0;
  logic        src_active = 0, src_stream = 0;
  wire  [7:0]  src_data;
  wire         src_ack;
  logic        cg_req = 0;
  logic [25:0] cg_addr = 0;
  wire  [7:0]  cg_data;
  wire         cg_ack;

  wire [28:0] ddram_addr;
  wire [7:0]  ddram_burstcnt;
  wire        ddram_rd, ddram_we;
  wire [63:0] ddram_din;
  wire [7:0]  ddram_be;
  wire        ddram_busy;
  wire [63:0] ddram_dout;
  wire        ddram_dout_ready;
  wire [31:0] model_errors;

  wolf_gfx_ddr_top #(.GFX_DDR_BASE(GFX_DDR_BASE), .USE_STREAM_HINT(1'b1)) dut (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .src_req(src_req), .src_addr(src_addr),
    .src_active(src_active), .src_stream(src_stream),
    .src_data(src_data), .src_ack(src_ack), .dcs_safe(),
    .cg_req(cg_req), .cg_addr(cg_addr), .cg_data(cg_data), .cg_ack(cg_ack),
    .dl_wr(1'b0), .dl_addr(25'd0), .dl_data(8'd0), .dl_ack(), .dl_idle(),
    .dbg_wbeats(), .dbg_srd(), .dbg_cgrd(),
    .ddram_addr(ddram_addr), .ddram_burstcnt(ddram_burstcnt),
    .ddram_rd(ddram_rd), .ddram_we(ddram_we), .ddram_din(ddram_din), .ddram_be(ddram_be),
    .ddram_busy(ddram_busy), .ddram_dout(ddram_dout), .ddram_dout_ready(ddram_dout_ready));

  ddr3_avalon_model #(.BASE(GFX_DDR_BASE), .SW(14), .INIT_MEM(0)) mem (
    .clk(clk), .rst(sdram_por), .addr(ddram_addr), .burstcnt(ddram_burstcnt),
    .rd(ddram_rd), .we(ddram_we), .din(ddram_din), .be(ddram_be),
    .busy(ddram_busy), .dout(ddram_dout), .dout_ready(ddram_dout_ready),
    .cfg_busy(8'd2), .cfg_rlat(8'd12), .cfg_maxburst(8'd1), .cfg_gapevery(8'd0),
    .cfg_ignore_be(1'b0), .cfg_write_lat(8'd0), .err_count(model_errors));

  integer g, b;
  integer cg_lat_active, cg_lat_idle;
  initial begin
    for (b = 0; b < (1<<14); b = b + 1) mem.mem[b] = {8{b[7:0]}} | 64'h0101010101010101;

    repeat (6) @(posedge clk);
    rst <= 1'b0; sdram_por <= 1'b0;
    repeat (4) @(posedge clk);

    // --- establish a source run, ending on a NON-SEQUENTIAL demand so the
    //     runway is re-based to pf_goal=1 (wolf_gfx_ddr_top.sv:574-577) ---
    src_active = 1'b1; src_stream = 1'b1;
    src_addr = 32'h00000100; src_req = 1'b1;
    g = 0; @(posedge clk); #1;
    while (!src_ack && g < 3000) begin @(posedge clk); #1; g = g + 1; end
    @(negedge clk); src_req = 1'b0;
    repeat (60) @(posedge clk);           // let the runway settle (pf_left -> 0)

    $display("STATE after settle: pf_valid=%b pf_left=%0d pf_goal=%0d cg_safe=%b",
             dut.pf_valid, dut.pf_left, dut.pf_goal, dut.cg_safe_w);

    // --- CPU gfx-window read while src_active is still HIGH, src_req LOW ---
    cg_addr = 26'h000200; cg_req = 1'b1;
    g = 0; @(posedge clk); #1;
    while (!cg_ack && g < 5000) begin @(posedge clk); #1; g = g + 1; end
    cg_lat_active = g;
    @(negedge clk); cg_req = 1'b0; repeat (4) @(posedge clk);

    // --- control: identical read with src_active LOW (blit finished) ---
    src_active = 1'b0; src_stream = 1'b0;
    cg_addr = 26'h000400; cg_req = 1'b1;
    g = 0; @(posedge clk); #1;
    while (!cg_ack && g < 5000) begin @(posedge clk); #1; g = g + 1; end
    cg_lat_idle = g;
    @(negedge clk); cg_req = 1'b0;

    $display("MEASURED cg latency: src_active=1 -> %0d cycles%0s | src_active=0 (control) -> %0d cycles%0s",
             cg_lat_active, (cg_lat_active >= 5000) ? " (NEVER ACKED)" : "",
             cg_lat_idle,   (cg_lat_idle   >= 5000) ? " (NEVER ACKED)" : "");

    if (cg_lat_idle >= 5000)
      $display("FAIL: control case never acked — probe is invalid, not a starvation result");
    else if (cg_lat_active >= 5000)
      $display("FAIL: cg STARVED while src_active held high with no src_req (liveness defect)");
    else
      $display("PASS: cg served in both cases");
    $finish;
  end

  initial begin #2_000_000; $display("FAIL: global timeout"); $finish; end
endmodule
`default_nettype wire
