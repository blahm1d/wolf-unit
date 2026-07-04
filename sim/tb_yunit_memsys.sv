// tb_yunit_memsys.sv — integration test for yunit_memsys (yunit_mem + yunit_dma).
//
// Drives the CPU-facing memory interface as a bus master (standing in for the
// 34010) to program the DMA blitter the way Smash T.V.'s draw loop does:
// write the blit registers at 0x01A0000x, trigger via DMA_COMMAND bit15, then
// poll DMA_COMMAND until bit15 clears (the game's exact done-sync). Verifies the
// blit wrote the frame buffer (VRAM) at the right coordinates.
//
// Icarus-clean (no core): fast iteration. `sim/run.sh tb_yunit_memsys`.

`timescale 1ns/1ps
module tb_yunit_memsys;
  import yunit_pkg::*;

  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;

  logic        mem_req = 1'b0, mem_we = 1'b0;
  logic [31:0] mem_addr = 32'h0, mem_wdata = 32'h0;
  logic  [5:0] mem_size = 6'd16;
  logic [31:0] mem_rdata;
  logic        mem_ack;

  // gfx source: linear byte -> pixel. Pattern = low byte of the source address,
  // 1-cycle-latency ack (models a registered ROM/SDRAM read).
  logic        src_req;
  logic [23:0] src_addr;
  logic  [7:0] src_data;
  logic        src_ack;
  logic        blit_busy;

  always_ff @(posedge clk) begin
    src_ack  <= src_req;          // 1-cycle latency
    src_data <= src_addr[7:0];    // deterministic pattern
  end

  yunit_memsys #(.ROM_HEX("build/smashtv_maindata.hex")) dut (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .inputs(64'hFFFF_FFFF_FFFF_FFFF), .blit_busy(blit_busy)
  );

  int errors = 0;

  // ---- bus master tasks -------------------------------------------------
  task automatic bus_write(input logic [31:0] a, input logic [15:0] d);
    @(posedge clk); mem_req <= 1'b1; mem_we <= 1'b1; mem_addr <= a;
                    mem_wdata <= {16'h0, d}; mem_size <= 6'd16;
    do @(posedge clk); while (!mem_ack);
    mem_req <= 1'b0; mem_we <= 1'b0;
    @(posedge clk);
  endtask

  task automatic bus_read(input logic [31:0] a, output logic [15:0] d);
    @(posedge clk); mem_req <= 1'b1; mem_we <= 1'b0; mem_addr <= a; mem_size <= 6'd16;
    do @(posedge clk); while (!mem_ack);
    d = mem_rdata[15:0];
    mem_req <= 1'b0;
    @(posedge clk);
  endtask

  function automatic logic [31:0] dma_reg(input logic [3:0] idx);
    dma_reg = YMAP_DMA_BASE + (32'(idx) << 4);   // bit-addr of DMA reg idx
  endfunction

  // program the blitter registers, trigger, and poll COMMAND bit15 to done
  task automatic do_blit(input logic [15:0] cmd, rowbytes, offlo, offhi,
                         input logic [15:0] xs, ys, w, h, pal, color);
    logic [15:0] rd; int guard;
    bus_write(dma_reg(DMA_ROWBYTES), rowbytes);
    bus_write(dma_reg(DMA_OFFSETLO), offlo);
    bus_write(dma_reg(DMA_OFFSETHI), offhi);
    bus_write(dma_reg(DMA_XSTART),   xs);
    bus_write(dma_reg(DMA_YSTART),   ys);
    bus_write(dma_reg(DMA_WIDTH),    w);
    bus_write(dma_reg(DMA_HEIGHT),   h);
    bus_write(dma_reg(DMA_PALETTE),  pal);
    bus_write(dma_reg(DMA_COLOR),    color);
    bus_write(dma_reg(DMA_COMMAND),  cmd);         // bit15 set -> trigger
    // poll COMMAND until bit15 clears (the game's done-sync)
    guard = 0;
    do begin
      bus_read(dma_reg(DMA_COMMAND), rd);
      guard = guard + 1;
    end while (rd[15] && guard < 20000);
    if (guard >= 20000) begin $display("FAIL: blit never cleared busy"); errors++; end
    else $display("blit done after %0d COMMAND polls", guard);
  endtask

  // peek a frame-buffer pixel (local_videoram word) directly
  function automatic logic [15:0] fb_pix(input int px, input int py);
    fb_pix = dut.u_mem.vram[py*512 + px];
  endfunction

  task automatic expect_pix(input int px, py, input logic [15:0] want);
    logic [15:0] got; got = fb_pix(px, py);
    if (got !== want) begin
      $display("FAIL: VRAM[%0d,%0d] = %04x, want %04x", px, py, got, want);
      errors++;
    end
  endtask

  initial begin
    repeat (4) @(posedge clk); rst <= 1'b0; repeat (2) @(posedge clk);

    // ---- Test A: solid rectangle fill (mode 0xF, non-readmode) ----------
    // 4x3 rect at (2,1); pixel = color16 = {PALETTE[7:0], COLOR[7:0]} = 0x55AA.
    $display("== Test A: solid fill mode 0xF ==");
    do_blit(/*cmd*/ 16'h800F, /*rowbytes*/16'h0, /*offlo*/16'h0, /*offhi*/16'h0,
            /*xs*/16'd2, /*ys*/16'd1, /*w*/16'd4, /*h*/16'd3, /*pal*/16'h0055, /*color*/16'h00AA);
    for (int r = 0; r < 3; r++)
      for (int c = 0; c < 4; c++)
        expect_pix(2 + c, 1 + r, 16'h55AA);
    // a pixel just outside the rect must be untouched (still 0)
    expect_pix(6, 1, 16'h0000);
    expect_pix(2, 4, 16'h0000);

    // ---- Test B: copy from gfx source (mode 0x3, readmode) --------------
    // mode 3: pix = pal16 | px = {PALETTE[7:0], src_pixel}. src_pixel = o_ptr[7:0].
    // OFFSET is a BIT address; offbytes = (off - 0x02000000) >> 3. Use off so
    // offbytes = 0x40 -> first source byte index 0x40. row stride (rowbytes_c)
    // = (rowbytes + width + 3)&~3; we only check the FIRST row here.
    $display("== Test B: copy mode 0x3 from gfx source ==");
    do_blit(/*cmd*/16'h8003, /*rowbytes*/16'h0, /*offlo*/16'h0200, /*offhi*/16'h0000,
            /*xs*/16'd10, /*ys*/16'd20, /*w*/16'd4, /*h*/16'd1, /*pal*/16'h0033, /*color*/16'h0000);
    // OFFSET = {offhi,offlo} = 0x00000200 bit; +0x02000000 (gfxoff2) then >>3 =
    // (0x02000200-0x02000000)>>3 = 0x200>>3 = 0x40. So first pixel src byte=0x40,
    // then 0x41,0x42,0x43. src_data = src_addr[7:0] => pixels 0x40..0x43.
    for (int c = 0; c < 4; c++)
      expect_pix(10 + c, 20, {8'h33, 8'h40 + 8'(c)});

    $display("----");
    if (errors == 0) $display("PASS: tb_yunit_memsys (blit path: trigger, gfx read, VRAM write, done-poll)");
    else             $display("RESULT: %0d error(s)", errors);
    $finish;
  end

  initial begin #5_000_000; $display("FAIL: global timeout"); $finish; end
endmodule
