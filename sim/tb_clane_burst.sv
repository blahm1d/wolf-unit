// tb_clane_burst.sv — TARGETED reproduction of the C-lane multi-beat burst bug.
//
// Drives fb writes to stv_vram_ddr_top forming CONSECUTIVE full beats (a blit row), so
// the W-BURST staging path (stg[]) accumulates a run and flushes it as ONE Avalon burst.
// Then reads the DDR3 model's mem[] back per beat. The handoff bug: beat1 of a 2-beat
// burst commits 0000. This TB reproduces it in isolation + logs stg_rptr / ddram_din /
// model ms/wbeat so the off-by-one is visible.
`timescale 1ns/1ps
`default_nettype none

module tb_clane_burst;
  localparam int    VRAMW     = 32'h80000;
  localparam [28:0] VRAM_DDRB = 29'h6400000;

  logic clk = 0;  always #5 clk = ~clk;
  logic rst = 1, sdram_por = 1;

  logic        fb_we = 0;
  logic [18:0] fb_addr = '0;
  logic [15:0] fb_wdata = '0;
  wire         fb_ack;
  logic        scan_req = 0;
  logic [18:0] scan_addr = '0;
  wire  [15:0] scan_data;  wire scan_ack;
  wire [31:0] rdata_nc;  wire done_nc, erase_busy_nc;

  wire [28:0] va_addr; wire [7:0] va_bc; wire va_rd, va_we;
  wire [63:0] va_din;  wire [7:0] va_be;
  wire        va_busy; wire [63:0] va_dout; wire va_drdy;
  stv_vram_ddr_top #(.VRAMW(VRAMW), .VRAM_DDR_BASE(VRAM_DDRB)) u_vram (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .req(1'b0), .we(1'b0), .widx(28'd0), .boff(4'd0), .sz(6'd0), .wd(32'd0),
    .videobank(1'b0), .dma_palette(16'd0), .rdata(rdata_nc), .done(done_nc),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack),
    .erase_start(1'b0), .erase_row0(9'd0), .erase_lines(10'd0), .erase_busy(erase_busy_nc),
    .scan_req(scan_req), .scan_addr(scan_addr), .scan_data(scan_data), .scan_ack(scan_ack),
    .ddram_addr(va_addr), .ddram_burstcnt(va_bc), .ddram_rd(va_rd), .ddram_we(va_we),
    .ddram_din(va_din), .ddram_be(va_be),
    .ddram_busy(va_busy), .ddram_dout(va_dout), .ddram_dout_ready(va_drdy));

  wire [31:0] derr;
  // cfg_write_lat is the untested variable: the replay/hirow oracles run POSTED writes.
  reg [7:0] cfg_wlat = 8'd0;   // +wlat=N overrides
  ddr3_avalon_model #(.BASE(VRAM_DDRB), .SW(22)) u_mdl (
    .clk(clk), .rst(sdram_por), .addr(va_addr), .burstcnt(va_bc), .rd(va_rd), .we(va_we),
    .din(va_din), .be(va_be), .busy(va_busy), .dout(va_dout), .dout_ready(va_drdy),
    .cfg_busy(8'd2), .cfg_rlat(8'd3), .cfg_maxburst(8'd32), .cfg_gapevery(8'd0),
    .cfg_ignore_be(1'b1), .cfg_write_lat(cfg_wlat), .err_count(derr));

  // fb write: raise on edge, hold until ack (the wolf_dma contract)
  task automatic fbw(input [18:0] a, input [15:0] d);
    begin
      @(posedge clk); fb_addr <= a; fb_wdata <= d; fb_we <= 1'b1;
      @(posedge clk);
      while (!fb_ack) @(posedge clk);
      fb_we <= 1'b0;
      @(posedge clk);
    end
  endtask

  // expected beat value: 4 lanes of data(entry)
  function automatic [15:0] pat(input [18:0] e); pat = 16'hC000 | e[11:0]; endfunction
  function automatic [63:0] beatpat(input [16:0] beat);
    beatpat = {pat({beat,2'd3}), pat({beat,2'd2}), pat({beat,2'd1}), pat({beat,2'd0})};
  endfunction

  // ---- per-cycle burst logger (fires while the C-lane burst is active) ----
  integer logn = 0;
  always @(posedge clk) if (!rst && u_vram.c_is_burst && logn < 40) begin
    $display("[cyc] ls=%0d gnt=%0d cst=%0d stg_rptr=%0d c_blen=%0d wnext=%b cbn=%b | va_we=%b va_din=%h | ms=%0d wbeat=%0d wa=%0h",
             u_vram.ls, u_vram.l_gnt, u_vram.cst, u_vram.stg_rptr, u_vram.c_blen,
             u_vram.tst_wnext, u_vram.c_burst_next, va_we, va_din, u_mdl.ms, u_mdl.wbeat, u_mdl.wa);
    logn = logn + 1;
  end

  localparam [16:0] B = 17'h100;    // base beat (entry base 0x400)
  integer errors = 0;
  logic [63:0] got;
  initial begin
    if (!$value$plusargs("wlat=%d", cfg_wlat)) cfg_wlat = 8'd0;
    repeat (5) @(posedge clk); sdram_por <= 0;
    repeat (50) @(posedge clk); rst <= 0;
    repeat (5) @(posedge clk);

    // Build a 2-beat consecutive run: beat B (entries 4B+0..3), beat B+1 (4(B+1)+0..3)
    for (int e = 0; e < 8; e++)
      fbw(19'({B, 2'd0}) + e[18:0], pat(19'({B, 2'd0}) + e[18:0]));

    // stop writing -> idle-timeout (~64) flushes the 2-beat run as one burst, then the burst
    // streams (~15). Drain long enough for the model's posted-write backstop too: with wlat=255
    // the last burst beat stays posted (no following write to flush it in an isolated 1-burst
    // test) and commits only via the ~255-cycle backstop -> need >64+15+255 cycles.
    repeat (700) @(posedge clk);

    got = u_mdl.mem[B];
    if (got !== beatpat(B)) begin
      $display("FAIL beat0 @%0h: got %h exp %h", B, got, beatpat(B)); errors++;
    end else $display("ok  beat0 @%0h = %h", B, got);

    got = u_mdl.mem[B+1];
    if (got !== beatpat(B+1)) begin
      $display("FAIL beat1 @%0h: got %h exp %h  %s", B+1, got, beatpat(B+1),
               (got === 64'd0) ? "[ZERO — the handoff's beat1=0000 bug]" : "");
      errors++;
    end else $display("ok  beat1 @%0h = %h", B+1, got);

    if (derr != 0) begin $display("FAIL: ddr protocol errs=%0d", derr); errors++; end
    if (errors == 0) $display("PASS: tb_clane_burst (2-beat C-lane burst commits both beats)");
    else             $display("RESULT: %0d error(s)", errors);
    $finish;
  end
  initial begin repeat (200000) @(posedge clk); $display("RESULT: FAIL timeout"); $finish; end
endmodule
`default_nettype wire
