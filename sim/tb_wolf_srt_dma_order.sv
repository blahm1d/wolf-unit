// Prove the production Wolf memory stack preserves the game's ordering between
// a DMA command and the following TMS34010 shift-register-transfer (SRT) page
// erase.
//
// MAME executes a DMA command synchronously at the COMMAND write. The real game
// waits for the modeled completion, then begins the DIRQ SRT erase. The FPGA
// renderer is serialized and can still be physically painting after software
// sees that completion. Therefore an SRT request must not enter the VRAM D lane
// until the private DMA renderer and its write path are fully drained.
//
// This test starts a large solid DMA fill at rows 0..15, then immediately:
//   1. latches zero rows 510/511 into the SRT buffer;
//   2. transfers that buffer over rows 0/1.
// Correct logical order leaves every entry in rows 0/1 zero. Without the
// memsys SRT-vs-DMA barrier, the D-lane erase overtakes the active blit and the
// resumed blit repaints an orphaned tail after the erase.
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_srt_dma_order;
  import wolf_pkg::*;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic rst = 1'b1;
  logic sdram_por = 1'b1;

  logic        mem_req = 1'b0;
  logic        mem_we = 1'b0;
  logic        mem_srt = 1'b0;
  logic [31:0] mem_addr = 32'd0;
  logic  [5:0] mem_size = 6'd16;
  logic [31:0] mem_wdata = 32'd0;
  logic [31:0] mem_rdata;
  logic        mem_ack;

  logic        src_req, src_active, src_stream, src_ack;
  logic [31:0] src_addr;
  logic  [7:0] src_data;
  assign src_ack = src_req;
  assign src_data = 8'h55;

  logic        int1, blit_busy, vram_wr_busy;
  logic  [2:0] dbg_vram_cst;
  logic        dbg_q_overflow;
  logic  [8:0] dbg_q_highwater;

  logic [28:0] ddram_addr;
  logic  [7:0] ddram_burstcnt;
  logic        ddram_rd, ddram_we;
  logic [63:0] ddram_din;
  logic  [7:0] ddram_be;
  logic        ddram_busy;
  logic [63:0] ddram_dout;
  logic        ddram_dout_ready;
  logic [31:0] ddr_err;
  logic [15:0] scan_data;
  logic        scan_ack;

  wolf_memsys #(
    .ROM_WORDS(32'h1000),
    .ROM_PROG_OFF(28'h7F000),
    .ROM_HEX("build/srt2_empty_rom.hex")
  ) dut (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack), .mem_srt(mem_srt),
    .src_req(src_req), .src_addr(src_addr), .src_active(src_active),
    .src_stream(src_stream), .src_data(src_data), .src_ack(src_ack),
    .inputs(64'hFFFF_FFFF_FFFF_FFFF), .game_profile(3'd3),
    .int1(int1),
    .snd_data_wr(), .snd_data_o(), .snd_data_rd(), .snd_reset(),
    .snd_rdata(8'hFF), .snd_stat(16'h0C00),
    .pic_wr(), .pic_wdata(), .pic_reset(),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(), .gfxbank_o(),
    .erase_start(1'b0), .erase_row0(9'd0), .erase_lines(10'd0),
    .erase_busy(),
    .nvram_ext_en(1'b0), .nvram_ext_wr(1'b0),
    .nvram_ext_addr(16'd0), .nvram_ext_wdata(8'd0),
    .nvram_ext_rdata(), .nvram_cpu_write(),
    .vram_wr_busy(vram_wr_busy), .dbg_vram_cst(dbg_vram_cst),
    .blit_busy(blit_busy),
    .dbg_dma_q_overflow(dbg_q_overflow),
    .dbg_dma_q_highwater(dbg_q_highwater),
    .scan_req(1'b0), .scan_addr(19'd0),
    .scan_data(scan_data), .scan_ack(scan_ack),
    .sdram_por(sdram_por),
    .ddram_addr(ddram_addr), .ddram_burstcnt(ddram_burstcnt),
    .ddram_rd(ddram_rd), .ddram_we(ddram_we),
    .ddram_din(ddram_din), .ddram_be(ddram_be),
    .ddram_busy(ddram_busy), .ddram_dout(ddram_dout),
    .ddram_dout_ready(ddram_dout_ready)
  );

  ddr3_avalon_model #(
    .BASE(29'h6400000), .SW(18), .INIT_MEM(1)
  ) u_ddr (
    .clk(clk), .rst(sdram_por),
    .addr(ddram_addr), .burstcnt(ddram_burstcnt),
    .rd(ddram_rd), .we(ddram_we),
    .din(ddram_din), .be(ddram_be),
    .busy(ddram_busy), .dout(ddram_dout),
    .dout_ready(ddram_dout_ready),
    .cfg_busy(8'd2), .cfg_rlat(8'd3),
    .cfg_maxburst(8'd32), .cfg_gapevery(8'd0),
    .cfg_ignore_be(1'b0), .cfg_write_lat(12'd0),
    .err_count(ddr_err)
  );

  function automatic logic [31:0] dma_reg(input logic [3:0] idx);
    dma_reg = WMAP_DMA_BASE + (32'(idx) << 4);
  endfunction

  task automatic bus_write(input logic [31:0] a,
                           input logic [31:0] d);
    int guard;
    begin
      @(posedge clk);
      mem_req <= 1'b1;
      mem_we <= 1'b1;
      mem_srt <= 1'b0;
      mem_addr <= a;
      mem_wdata <= d;
      mem_size <= 6'd16;
      guard = 0;
      @(posedge clk);
      while (!mem_ack && guard < 100_000) begin
        @(posedge clk);
        guard++;
      end
      if (guard >= 100_000)
        $fatal(1, "ordinary bus write timed out at %08h", a);
      mem_req <= 1'b0;
      mem_we <= 1'b0;
      @(posedge clk);
    end
  endtask

  task automatic bus_srt(input logic we,
                         input logic [31:0] a,
                         output int wait_cycles);
    begin
      @(posedge clk);
      mem_req <= 1'b1;
      mem_we <= we;
      mem_srt <= 1'b1;
      mem_addr <= a;
      mem_wdata <= 32'd0;
      mem_size <= 6'd16;
      wait_cycles = 0;
      @(posedge clk);
      while (!mem_ack && wait_cycles < 2_000_000) begin
        @(posedge clk);
        wait_cycles++;
      end
      if (wait_cycles >= 2_000_000)
        $fatal(1, "SRT %s timed out at %08h", we ? "write" : "read", a);
      mem_req <= 1'b0;
      mem_we <= 1'b0;
      mem_srt <= 1'b0;
      @(posedge clk);
    end
  endtask

  task automatic open_clips();
    begin
      bus_write(dma_reg(4'd15), 32'h0000_0020);
      bus_write(dma_reg(4'd12), 32'h0000_0000);
      bus_write(dma_reg(4'd13), 32'h0000_01FF);
      bus_write(dma_reg(4'd15), 32'h0000_0000);
      bus_write(dma_reg(4'd12), 32'h0000_0000);
      bus_write(dma_reg(4'd13), 32'h0000_03FF);
    end
  endtask

  task automatic start_fill();
    begin
      open_clips();
      bus_write(dma_reg(DMA_LRSKIP[3:0]),   32'h0000_0000);
      bus_write(dma_reg(DMA_OFFSETLO[3:0]), 32'h0000_0000);
      bus_write(dma_reg(DMA_OFFSETHI[3:0]), 32'h0000_0000);
      bus_write(dma_reg(DMA_XSTART[3:0]),   32'h0000_0000);
      bus_write(dma_reg(DMA_YSTART[3:0]),   32'h0000_0000);
      bus_write(dma_reg(DMA_WIDTH[3:0]),    32'd400);
      bus_write(dma_reg(DMA_HEIGHT[3:0]),   32'd16);
      bus_write(dma_reg(DMA_PALETTE[3:0]),  32'h0000_1200);
      bus_write(dma_reg(DMA_COLOR[3:0]),    32'h0000_0055);
      bus_write(dma_reg(DMA_SCALE_X[3:0]),  32'h0000_0100);
      bus_write(dma_reg(DMA_SCALE_Y[3:0]),  32'h0000_0100);
      // Mode C is a source-free solid fill. MAME completes the entire write
      // synchronously on this COMMAND store.
      bus_write(dma_reg(DMA_COMMAND[3:0]),  32'h0000_800C);
    end
  endtask

  function automatic logic [15:0] bd_get_entry(input int unsigned e);
    bd_get_entry = u_ddr.mem[e >> 2][16*(e & 3) +: 16];
  endfunction

  logic srt_ack_while_busy = 1'b0;
  always @(posedge clk)
    if (!rst && mem_req && mem_srt && mem_ack && blit_busy)
      srt_ack_while_busy <= 1'b1;

  initial begin : main
    int latch_wait, transfer_wait;
    int guard, nonzero, first_bad;

    repeat (6) @(posedge clk);
    sdram_por = 1'b0;
    repeat (4) @(posedge clk);
    rst = 1'b0;
    repeat (4) @(posedge clk);

    start_fill();
    if (!blit_busy)
      $fatal(1, "setup failure: fill COMMAND did not start private DMA");

    // Latch the game's blank pair, then erase page rows 0/1 in program order.
    bus_srt(1'b0, 32'h001F_E000, latch_wait);
    bus_srt(1'b1, 32'h0000_0000, transfer_wait);

    guard = 0;
    while ((blit_busy || vram_wr_busy) && guard < 2_000_000) begin
      @(posedge clk);
      guard++;
    end
    if (guard >= 2_000_000)
      $fatal(1, "DMA/write path did not drain");
    repeat (512) @(posedge clk);

    nonzero = 0;
    first_bad = -1;
    for (int e = 0; e < 1024; e++) begin
      if (bd_get_entry(e) !== 16'h0000) begin
        if (first_bad < 0) first_bad = e;
        nonzero++;
      end
    end

    $display("SRT_DMA_ORDER: latch_wait=%0d transfer_wait=%0d busy_ack=%0b nonzero=%0d first_bad=%0d",
             latch_wait, transfer_wait, srt_ack_while_busy, nonzero, first_bad);

    if (srt_ack_while_busy)
      $fatal(1, "SRT acknowledged while the private DMA renderer was still busy");
    if (nonzero != 0)
      $fatal(1, "DMA repainted %0d entries after the logically later SRT erase", nonzero);
    if (ddr_err != 0)
      $fatal(1, "DDR protocol errors=%0d", ddr_err);
    if (dbg_q_overflow)
      $fatal(1, "unexpected DMA queue overflow");

    $display("PASS: SRT page erase stays ordered after private DMA retirement");
    $finish;
  end

  initial begin
    #30_000_000;
    $fatal(1, "hard timeout");
  end
endmodule

`default_nettype wire
