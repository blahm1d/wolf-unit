// tb_wolf_memsys.sv — CONNECTIVITY gate for wolf_memsys (wolf_mem + wolf_dma),
// with the real HW backends wired: palette write-tap -> wolf_palram -> wolf_video
// pal read port, and VRAM -> vram_sdram_top -> sdram_model (scan channel).
//
// No CPU: the TB drives the mem-slave request-valid interface directly, acting as
// the 34010. It proves each integration JUNCTION of the Wolf memory subsystem:
//   (a) a blit COMMAND sequence -> wolf_dma fires -> fb writes land in VRAM ->
//       read the drawn pixels back BOTH via the CPU mem interface (R_VRAM) and via
//       the video scan channel (wolf_video vram_raddr -> wolf_mem scan port).
//   (b) a palette write (0x01880000) is reachable + shows up on the wolf_palram
//       mirror that feeds wolf_video's pal_raddr/pal_rdata.
//   (c) wolf_dma.blit_irq asserts int1 on DMA-done; a COMMAND write clears it.
//   (d) io status read (0x01800040 case4), sound latch (0x01680000), security
//       (0x01600000), control (0x01B00000) route to the right taps.
//
// ROM-independent (no maindata hex). Build: sim/run_wolf.sh tb_wolf_memsys.
// The HW-backend defines (USE_HW_RAM, USE_SDRAM_VRAM) are set by the runner so the
// palram + SDRAM-VRAM junctions are the ones under test (not the functional path).

`default_nettype none
`timescale 1ns/1ps

module tb_wolf_memsys;
  import wolf_pkg::*;

  localparam int SDAW = 25;   // wolf_mem instantiates vram_sdram_top #(.SD_AW(25))
  localparam int SDLAT = 3;   // SDRAM read latency (proves the multi-cycle path)

  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;

  // ---- CPU-facing mem slave interface ----------------------------------
  logic        mem_req = 1'b0, mem_we = 1'b0;
  logic [31:0] mem_addr = 32'h0, mem_wdata = 32'h0;
  logic  [5:0] mem_size = 6'd16;
  logic [31:0] mem_rdata;
  logic        mem_ack;

  // ---- gfx source: linear byte -> pixel = low byte of the byte address --
  logic        src_req;
  logic [31:0] src_addr;
  logic  [7:0] src_data;
  logic        src_ack;
  always_ff @(posedge clk) begin
    src_ack  <= src_req;          // 1-cycle latency
    src_data <= src_addr[7:0];    // deterministic pattern
  end

  // ---- register taps + tap inputs (stubbed sound/PIC) ------------------
  logic        int1;
  logic        snd_data_wr, snd_data_rd, snd_reset, pic_wr, pic_reset, watchdog_kick;
  logic  [7:0] snd_data_o, pic_wdata;
  logic  [1:0] gfxbank_o;
  logic        blit_busy, erase_busy;
  logic  [7:0] snd_rdata  = 8'h99;
  logic [15:0] snd_stat   = 16'h0ABC;
  // PIC loop is now CLOSED INTERNALLY (wolf_memsys instantiates wolf_pic); these
  // external port drivers are vestigial (wolf_mem reads the internal FSM, not them).
  logic  [7:0] pic_rdata  = 8'h42;
  logic  [3:0] pic_status = 4'h5;

  // (YM_EXT_RD external gfx/ROM read port is NOT enabled in this connectivity
  // build — USE_HW_RAM + USE_SDRAM_VRAM only — so those DUT ports are absent.
  // The CPU R_GFX/R_ROM windows fall to the functional read_word path here.)

  // ---- VRAM SDRAM channel + scan port ----------------------------------
  logic        scan_req = 1'b0;
  logic [17:0] scan_addr = 18'h0;
  logic [15:0] scan_data;
  logic        scan_ack;
  logic [SDAW-1:0] vsd_addr;
  logic [15:0] vsd_din, vsd_dout;
  logic  [1:0] vsd_be;
  logic        vsd_rd, vsd_wr, vsd_ack;

  // ---- palette write-tap -> wolf_palram (video mirror) -----------------
  logic        palv_we_a, palv_we_b;
  logic [14:0] palv_aa, palv_ba;
  logic [15:0] palv_awd, palv_bwd;

  // ---- DUT -------------------------------------------------------------
  // PIC turnaround shrunk to a few cycles: this is a WIRING connectivity test, not
  // a cadence test, so the real ~865k cold delay would just stall it. The faithful
  // defaults are exercised by the boot/blit hosts.
  wolf_memsys #(
    .ROM_WORDS(32'h80000), .ROM_PROG_OFF(28'h0),
    .ROM_HEX("nonexistent.hex"), .GFX_HEX("nonexistent.hex"),
    .PIC_COLD_TURN(4), .PIC_WARM_TURN(4)
  ) dut (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .inputs(64'hDDDD_CCCC_BBBB_AAAA),
    .int1(int1),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o), .snd_data_rd(snd_data_rd),
    .snd_reset(snd_reset),
    .snd_rdata(snd_rdata), .snd_stat(snd_stat),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(pic_rdata), .pic_status(pic_status),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0), .erase_busy(erase_busy),
    .blit_busy(blit_busy),
    .scan_req(scan_req), .scan_addr(scan_addr), .scan_data(scan_data), .scan_ack(scan_ack),
    .vsd_addr(vsd_addr), .vsd_din(vsd_din), .vsd_be(vsd_be),
    .vsd_rd(vsd_rd), .vsd_wr(vsd_wr), .vsd_dout(vsd_dout), .vsd_ack(vsd_ack),
    .palv_we_a(palv_we_a), .palv_aa(palv_aa), .palv_awd(palv_awd),
    .palv_we_b(palv_we_b), .palv_ba(palv_ba), .palv_bwd(palv_bwd)
  );

  // ---- SDRAM model backing the VRAM channel ----------------------------
  sdram_model #(.AW(SDAW), .LATENCY(SDLAT)) u_sdram (
    .clk(clk), .rst(rst), .addr(vsd_addr), .din(vsd_din), .be(vsd_be),
    .rd(vsd_rd), .wr(vsd_wr), .dout(vsd_dout), .ack(vsd_ack));

  // ---- wolf_palram (palette mirror) fed by the CPU palette write-tap ---
  logic [14:0] pv_raddr = 15'h0;
  logic [15:0] pv_rdata;
  wolf_palram #(.AW(15)) u_palram (
    .clk(clk), .rst(rst),
    .we_a(palv_we_a), .aa(palv_aa), .awd(palv_awd),
    .we_b(palv_we_b), .ba(palv_ba), .bwd(palv_bwd),
    .raddr(pv_raddr), .rdata(pv_rdata));

  int errors = 0;

  // ---- bus master tasks -------------------------------------------------
  task automatic bus_write(input logic [31:0] a, input logic [5:0] sz, input logic [31:0] d);
    @(posedge clk); mem_req <= 1'b1; mem_we <= 1'b1; mem_addr <= a;
                    mem_wdata <= d; mem_size <= sz;
    @(posedge clk);
    while (!mem_ack) @(posedge clk);
    mem_req <= 1'b0; mem_we <= 1'b0;
    @(posedge clk);
  endtask

  task automatic bus_read(input logic [31:0] a, input logic [5:0] sz, output logic [31:0] d);
    @(posedge clk); mem_req <= 1'b1; mem_we <= 1'b0; mem_addr <= a; mem_size <= sz;
    @(posedge clk);
    while (!mem_ack) @(posedge clk);
    d = mem_rdata;
    mem_req <= 1'b0;
    @(posedge clk);
  endtask

  function automatic logic [31:0] dma_reg(input logic [3:0] idx);
    dma_reg = WMAP_DMA_BASE + (32'(idx) << 4);   // bit-addr of DMA reg offset idx
  endfunction

  // Open the clip window permissively via BOTH register banks. Untouched clips
  // reset to 0, and botclip=0 Y-clips every row except sy==0, leftclip=rightclip=0
  // X-clips every column (midtunit_v.cpp:480,:506; documented in
  // gen_wolf_dma_vectors.py:19-24). CONFIG[5] selects the offset-12/13 target:
  //   bank1 (CONFIG=0x0020) -> TOP/BOTCLIP ; bank0 (CONFIG=0x0000) -> LEFT/RIGHTCLIP.
  task automatic open_clips;
    // access offsets 12/13 = 0xC0/0xD0 bit-addr within the DMA region.
    bus_write(dma_reg(4'd15), 6'd16, 32'h00000020);  // CONFIG bank1
    bus_write(dma_reg(4'd12), 6'd16, 32'h00000000);  // TOPCLIP = 0
    bus_write(dma_reg(4'd13), 6'd16, 32'h000001FF);  // BOTCLIP = 0x1FF
    bus_write(dma_reg(4'd15), 6'd16, 32'h00000000);  // CONFIG bank0
    bus_write(dma_reg(4'd12), 6'd16, 32'h00000000);  // LEFTCLIP = 0
    bus_write(dma_reg(4'd13), 6'd16, 32'h000003FF);  // RIGHTCLIP = 0x3FF
  endtask

  // program the blitter registers, trigger, and poll COMMAND bit15 to done.
  // NOTE: Wolf DMA_COMMAND is index 1 (index 0 is DMA_LRSKIP) — wolf_pkg.
  task automatic do_blit(input logic [15:0] cmd, lrskip, offlo, offhi,
                         input logic [15:0] xs, ys, w, h, pal, color);
    logic [31:0] rd; int guard;
    open_clips();
    bus_write(dma_reg(DMA_LRSKIP[3:0]),   6'd16, {16'h0, lrskip});
    bus_write(dma_reg(DMA_OFFSETLO[3:0]), 6'd16, {16'h0, offlo});
    bus_write(dma_reg(DMA_OFFSETHI[3:0]), 6'd16, {16'h0, offhi});
    bus_write(dma_reg(DMA_XSTART[3:0]),   6'd16, {16'h0, xs});
    bus_write(dma_reg(DMA_YSTART[3:0]),   6'd16, {16'h0, ys});
    bus_write(dma_reg(DMA_WIDTH[3:0]),    6'd16, {16'h0, w});
    bus_write(dma_reg(DMA_HEIGHT[3:0]),   6'd16, {16'h0, h});
    bus_write(dma_reg(DMA_PALETTE[3:0]),  6'd16, {16'h0, pal});
    bus_write(dma_reg(DMA_COLOR[3:0]),    6'd16, {16'h0, color});
    bus_write(dma_reg(DMA_COMMAND[3:0]),  6'd16, {16'h0, cmd});   // bit15 set -> trigger
    guard = 0;
    do begin
      bus_read(dma_reg(DMA_COMMAND[3:0]), 6'd16, rd);
      guard = guard + 1;
    end while (rd[15] && guard < 20000);
    if (guard >= 20000) begin $display("FAIL: blit never cleared busy"); errors++; end
    else $display("blit done after %0d COMMAND polls", guard);
  endtask

  // CODE113L/NDSP1.ASM:158-164, exercised with the first real MAME Hangtime
  // queue captured at PC FF800010..FF800070.  The interrupt handler performs
  // six LONG writes in this exact order:
  //   SCALE X/Y, PAL/COLOR, WIDTH/HEIGHT, X/Y, SOURCE LO/HI, LRSKIP/COMMAND.
  // The last long write both clears the previous completion IRQ and starts the
  // next command.  We wait on int1 rather than polling COMMAND because that is
  // the actual Hangtime B13/B14 queue-pump contract.
  task automatic hangtime_irq_cell(
      input int ordinal, input logic [31:0] expected_b13,
      input logic [15:0] offlo, offhi, xs, ys, w, h, pal);
    logic [31:0] rd;
    int guard;
    begin
      if (ordinal > 1 && int1 !== 1'b1) begin
        $display("FAIL: Hangtime cell %0d entered without prior dma_irq (B13=%08x)",
                 ordinal, expected_b13);
        errors++;
      end

      bus_write(dma_reg(4'd10), 6'd32, {16'h0100, 16'h0100}); // NDSP1:158
      bus_write(dma_reg(4'd8),  6'd32, {16'h0000, pal});       // NDSP1:159
      bus_write(dma_reg(4'd6),  6'd32, {h, w});                // NDSP1:160
      bus_write(dma_reg(4'd4),  6'd32, {ys, xs});              // NDSP1:161
      // NDSP1:162 ORs B12 with 0x80000 before the final two long writes.
      bus_write(32'h01A80020,   6'd32, {offhi, offlo});        // NDSP1:163
      bus_write(32'h01A80000,   6'd32, {16'h8002, 16'h0000}); // NDSP1:164, DMA go

      repeat (2) @(posedge clk);
      if (int1 !== 1'b0) begin
        $display("FAIL: Hangtime cell %0d COMMAND did not clear prior int1", ordinal);
        errors++;
      end
      if (blit_busy !== 1'b1) begin
        $display("FAIL: Hangtime cell %0d COMMAND did not assert busy", ordinal);
        errors++;
      end

      guard = 0;
      while (int1 !== 1'b1 && guard < 2_000_000) begin
        @(posedge clk);
        guard++;
      end
      if (guard >= 2_000_000) begin
        $display("FAIL: Hangtime cell %0d never produced dma_irq", ordinal);
        errors++;
      end else begin
        bus_read(dma_reg(DMA_COMMAND[3:0]), 6'd16, rd);
        if (rd[15] !== 1'b0 || blit_busy !== 1'b0) begin
          $display("FAIL: Hangtime cell %0d irq before COMMAND/busy retired rd=%08x busy=%b",
                   ordinal, rd, blit_busy);
          errors++;
        end else begin
          $display("ok:   Hangtime dma_irq cell=%0d B13=%08x cycles=%0d",
                   ordinal, expected_b13, guard);
        end
      end
    end
  endtask

  // read a VRAM ENTRY (full 16-bit {palette,pixel} word) through the video scan
  // channel — the same port wolf_video drives. This is the "read the drawn pixels
  // back via the scan channel" junction.
  task automatic scan_entry(input logic [17:0] e, output logic [15:0] v);
    @(posedge clk); scan_req <= 1'b1; scan_addr <= e;
    @(posedge clk);
    while (!scan_ack) @(posedge clk);
    v = scan_data;
    scan_req <= 1'b0;
    @(posedge clk);
  endtask

  task automatic expect_entry(input logic [17:0] e, input logic [15:0] want, input [255:0] nm);
    logic [15:0] got; scan_entry(e, got);
    if (got !== want) begin
      $display("FAIL: %0s scan VRAM entry[%0d] = %04x, want %04x", nm, e, got, want);
      errors++;
    end else $display("ok:   %0s scan VRAM entry[%0d] = %04x", nm, e, got);
  endtask

  task automatic check(input [255:0] name, input [31:0] got, input [31:0] exp);
    if (got !== exp) begin $display("FAIL: %0s = %08x, expected %08x", name, got, exp); errors++; end
    else $display("ok:   %0s = %08x", name, got);
  endtask
  task automatic check1(input [255:0] name, input got, input exp);
    if (got !== exp) begin $display("FAIL: %0s = %0b, expected %0b", name, got, exp); errors++; end
    else $display("ok:   %0s = %0b", name, got);
  endtask

  // ---- latching monitors for 1-clk strobes -----------------------------
  logic saw_snd_wr, saw_snd_rd, saw_pic_wr, saw_wd, saw_int1;
  logic [7:0] cap_snd_byte, cap_pic_byte;
  always @(posedge clk) begin
    if (snd_data_wr)   begin saw_snd_wr <= 1'b1; cap_snd_byte <= snd_data_o; end
    if (snd_data_rd)   saw_snd_rd <= 1'b1;
    if (pic_wr)        begin saw_pic_wr <= 1'b1; cap_pic_byte <= pic_wdata;  end
    if (watchdog_kick) saw_wd <= 1'b1;
    if (int1)          saw_int1 <= 1'b1;
  end
  task automatic clr_mon; begin saw_snd_wr=0; saw_snd_rd=0; saw_pic_wr=0; saw_wd=0; saw_int1=0; end endtask

  logic [31:0] d;
  initial begin
    clr_mon();
    repeat (6) @(posedge clk); rst <= 1'b0; repeat (2) @(posedge clk);

    // ==== (a) blit -> wolf_dma -> fb -> VRAM, read back via scan channel ====
    // Solid fill mode 0xF (both-COLOR): pixel = color16 = (pal & 0x7f00) | color8.
    // pal=0x0055 -> pal&0x7f00 = 0. color8 = 0xAA => color16 = 0x00AA. Draw 4x3 at (2,1).
    $display("== (a) solid fill blit mode 0xF, fb->VRAM, scan readback ==");
    clr_mon();
    do_blit(/*cmd*/16'h800F, /*lrskip*/16'h0, /*offlo*/16'h0, /*offhi*/16'h0,
            /*xs*/16'd2, /*ys*/16'd1, /*w*/16'd4, /*h*/16'd3, /*pal*/16'h0055, /*color*/16'h00AA);
    // fb_addr = sy*512 + sx (fb write is a single 16-bit VRAM ENTRY at that index).
    // The scan channel reads ENTRY index directly (entry == fb word index).
    for (int r = 0; r < 3; r++)
      for (int c = 0; c < 4; c++)
        expect_entry(18'((1 + r) * 512 + (2 + c)), 16'h00AA, "fill");
    // a pixel just outside the rect must be untouched (still 0)
    expect_entry(18'(1 * 512 + 6), 16'h0000, "outside_x");
    expect_entry(18'(4 * 512 + 2), 16'h0000, "outside_y");

    // ==== dma_palette FOLD proof: mode 0x3 copy from gfx, videobank=1 =====
    // In the CPU vram_w byte-lane, videobank=1 folds dma_palette into the palette
    // byte lane. The blitter fb path instead writes {pal|pix} directly. Here we
    // prove the blit COPY path lands pixels = pal16 | src_pixel.
    $display("== (a2) copy blit mode 0x3 from gfx source ==");
    do_blit(/*cmd*/16'h8003, /*lrskip*/16'h0, /*offlo*/16'h0200, /*offhi*/16'h0000,
            /*xs*/16'd10, /*ys*/16'd20, /*w*/16'd4, /*h*/16'd1, /*pal*/16'h0033, /*color*/16'h0000);
    // OFFSET = {offhi,offlo} = 0x00000200 bits; gfxoff2 (>= 0xF8000000? no; >=0x10000000? no)
    // stays 0x200 -> first src byte = 0x200>>3 = 0x40, then 0x41,0x42,0x43.
    // pix = (pal & 0x7f00) | src = 0x0000 | {0x40..0x43}. (pal 0x0033 & 0x7f00 = 0.)
    for (int c = 0; c < 4; c++)
      expect_entry(18'(20 * 512 + 10 + c), {8'h00, 8'h40 + 8'(c)}, "copy");

    // ==== (a3) NBA Hangtime assembly queue -> shared Wolf DMA/IRQ =========
    // MAME complete-ROM capture, frame 224-225.  DISPLAY has CONFIG=0x30,
    // L/R clip 0..0x1ff and page-1 T/B clip 0x100..0x1fd.  The first GO is
    // launched with B13=0 while the list builder continues; completion IRQs
    // then drain B13=8,7,...,0 one cell at a time.
    $display("== (a3) Hangtime NDSP1 dma_irq six-long-write queue contract ==");
    bus_write(dma_reg(DMA_COMMAND[3:0]), 6'd16, 32'h00000000); // clear prior IRQ
    bus_write(dma_reg(4'd15), 6'd16, 32'h00000000);            // CONFIG bank 0
    bus_write(dma_reg(4'd12), 6'd32, 32'h01FF0000);            // L/R = 0..0x1ff
    bus_write(dma_reg(4'd15), 6'd16, 32'h00000030);            // CONFIG bank 1
    bus_write(dma_reg(4'd12), 6'd32, 32'h01FD0100);            // T/B = 0x100..0x1fd

    hangtime_irq_cell( 1, 32'h00000000, 16'h0857,16'h05D4,16'h0164,16'h0100,16'h0064,16'h007B,16'h0A0A);
    hangtime_irq_cell( 2, 32'h00000008, 16'h4497,16'h05D1,16'h0119,16'h0100,16'h004C,16'h007B,16'h0808);
    hangtime_irq_cell( 3, 32'h00000007, 16'hD3F7,16'h05CE,16'h00CE,16'h0100,16'h004C,16'h007B,16'h0606);
    hangtime_irq_cell( 4, 32'h00000006, 16'h73F7,16'h05CC,16'h0083,16'h0100,16'h004C,16'h007B,16'h0404);
    hangtime_irq_cell( 5, 32'h00000005, 16'hD817,16'h05C8,16'h0038,16'h0100,16'h004C,16'h007B,16'h0101);
    hangtime_irq_cell( 6, 32'h00000004, 16'h68B7,16'h05D2,16'h0164,16'h017B,16'h0064,16'h0083,16'h0909);
    hangtime_irq_cell( 7, 32'h00000003, 16'hF817,16'h05CF,16'h0114,16'h017B,16'h0050,16'h0083,16'h0707);
    hangtime_irq_cell( 8, 32'h00000002, 16'h9817,16'h05CD,16'h00C9,16'h017B,16'h004C,16'h0083,16'h0505);
    hangtime_irq_cell( 9, 32'h00000001, 16'h3817,16'h05CB,16'h0083,16'h017B,16'h004C,16'h0083,16'h0303);
    hangtime_irq_cell(10, 32'h00000000, 16'hFC37,16'h05C9,16'h0038,16'h017B,16'h004C,16'h0083,16'h0202);

    // End-of-queue behavior from NDSP1.ASM:171-176: IRQ remains asserted
    // until software disables it / the next COMMAND write clears it.
    check1("hangtime_final_dma_irq_asserted", int1, 1'b1);
    bus_write(dma_reg(DMA_COMMAND[3:0]), 6'd16, 32'h00000000);
    repeat (2) @(posedge clk);
    check1("hangtime_final_dma_irq_cleared", int1, 1'b0);

    // ==== (b) palette write reachable + shows on wolf_palram mirror ========
    $display("== (b) palette write -> wolf_palram video mirror ==");
    // palette entry 0x10 = 0x7FFF (white); entry 0x11 = 0x1234.
    bus_write(32'h01880000 + (32'h10 << 4), 6'd16, 32'h00007FFF);
    bus_write(32'h01880000 + (32'h11 << 4), 6'd16, 32'h00001234);
    // read back through the CPU mem interface (functional palette region)
    bus_read(32'h01880000 + (32'h10 << 4), 6'd16, d); check("pal_cpu_entry10", d, 32'h00007FFF);
    // and confirm it propagated to the wolf_palram mirror (video read port).
    // The mirror lags the tap by the FIFO (<=2 cyc); settle a few clocks.
    repeat (6) @(posedge clk);
    pv_raddr <= 15'h10; repeat (2) @(posedge clk);
    check("palram_mirror_entry10", {16'h0, pv_rdata}, 32'h00007FFF);
    pv_raddr <= 15'h11; repeat (2) @(posedge clk);
    check("palram_mirror_entry11", {16'h0, pv_rdata}, 32'h00001234);

    // Hangtime pal_transfer writes packed longwords in groups of four. Recreate
    // a complete 128-color replacement of palette slot 2 and verify every word
    // on the scanout mirror, not merely isolated 16-bit writes. This is the
    // exact transfer shape used by the missing 7-bpp reflection strip.
    $display("== (b2) packed 128-color repalette of slot 2 -> video mirror ==");
    for (int i = 0; i < 64; i++) begin
      bus_write(32'h01880000 + ((32'h200 + 32'(i * 2)) << 4), 6'd32,
                {16'(16'h4200 + i * 2 + 1), 16'(16'h4200 + i * 2)});
    end
    repeat (8) @(posedge clk);
    for (int i = 0; i < 128; i++) begin
      pv_raddr <= 15'(15'h200 + i); repeat (2) @(posedge clk);
      check("palram_slot2_repalette", {16'h0, pv_rdata},
            {16'h0, 16'(16'h4200 + i)});
    end

    // ==== (c) blit_irq -> int1 on DMA-done; COMMAND write clears ==========
    $display("== (c) blit_irq -> int1 assert on done; COMMAND write clears ==");
    clr_mon();
    do_blit(/*cmd*/16'h800F, 16'h0, 16'h0, 16'h0, 16'd0, 16'd100, 16'd2, 16'd2, 16'h0, 16'h0011);
    // The blit completed inside do_blit; int1 (blit_irq) should have asserted.
    check1("int1_asserted_on_done", saw_int1, 1'b1);
    // A COMMAND write (non-trigger: bit15=0) clears blit_irq (MAME dma_w :715).
    bus_write(dma_reg(DMA_COMMAND[3:0]), 6'd16, 32'h00000000);
    repeat (2) @(posedge clk);
    check1("int1_cleared_by_command_write", int1, 1'b0);

    // ==== (d) io status / sound / security / control taps ==================
    $display("== (d) io/sound/security/control taps ==");
    // io_r case 4 status = (wolf_pic.status<<12) | snd_stat (the PIC loop is now
    // CLOSED INTERNALLY: wolf_memsys instantiates wolf_pic; the external pic_status
    // port is vestigial). wolf_pic.status mirrors the last clock bit (midwayic.cpp:
    // 212 m_status=(data>>4)&1). Drive a security_w 0x10 (clock hi) -> status=1 ->
    // io_r case4 bit12 SETS; a 0x00 write (clock lo) clears it. Both prove the real
    // FSM -> io_r case4 bit12 wire, not a hand stub.
    bus_write(32'h01600000, 6'd16, 32'h00000010);   // security_w 0x10 -> raw stat=1
    repeat (10) @(posedge clk);                      // let the (shrunk) turnaround elapse
    bus_read(32'h01800040, 6'd16, d);
    check("io_status_case4_bit12_set", d, {16'h0, (16'h1000 | snd_stat)});
    // 0x00 write drops bit12 immediately (picstat "BIT12 1->0 on every PIC_W") and
    // advances the response byte; read before the turnaround re-elapses (< COLD/WARM).
    bus_write(32'h01600000, 6'd16, 32'h00000000);   // security_w 0x00 -> stat=0 (+advance)
    bus_read(32'h01800040, 6'd16, d);
    check("io_status_case4_bit12_clr", d, {16'h0, snd_stat});
    // io_r case 0 = port0 = inputs[15:0] = 0xAAAA.
    bus_read(32'h01800000, 6'd16, d); check("io_port0", d, 32'h0000AAAA);

    // sound latch: sound_w -> snd_data_wr strobe + byte; sound_r -> snd_rdata.
    clr_mon();
    bus_write(32'h01680000, 6'd16, 32'h000000A5);
    check1("snd_data_wr_strobe", saw_snd_wr, 1'b1);
    check("snd_data_byte", {24'h0, cap_snd_byte}, 32'h000000A5);
    clr_mon();
    bus_read(32'h01680000, 6'd16, d); check("sound_r", d, 32'h00000099);
    check1("snd_data_rd_strobe", saw_snd_rd, 1'b1);

    // security PIC (INTERNAL wolf_pic loop): the 0x10/0x00 write pair above clocked
    // the first response byte through (midwayic.cpp:214-222: on the falling edge with
    // low nibble 0, m_buff = m_data[m_idx++]). WOLF_PIC_SPEC.md §3: pic_rom[0]=0xF6.
    // security_r (midwunit_m.cpp:338 = pic.read()) must return that byte. This proves
    // the wolf_pic response ROM -> wolf_mem R_SECURITY read path end-to-end.
    clr_mon();
    bus_read(32'h01600000, 6'd16, d); check("security_r_pic_rom0_F6", d, 32'h000000F6);
    // security_w strobe + byte still surfaced on the wolf_mem tap (drives wolf_pic).
    bus_write(32'h01600000, 6'd16, 32'h0000005A);
    check1("pic_wr_strobe", saw_pic_wr, 1'b1);
    check("pic_wr_byte", {24'h0, cap_pic_byte}, 32'h0000005A);

    // control: control_w -> videobank(bit11)/gfxbank(bits9:8); control_r echo.
    bus_write(32'h01B00000, 6'd16, 32'h00000B00);   // bit11=1, bits9:8=3
    check("gfxbank_o", {30'h0, gfxbank_o}, 32'h00000003);
    bus_read(32'h01B00000, 6'd16, d); check("control_r", d, 32'h00000B00);

    // watchdog strobe: io_w case 3 (addr off 3).
    clr_mon();
    bus_write(32'h01800030, 6'd16, 32'h00000001);
    check1("watchdog_kick", saw_wd, 1'b1);

    $display("----");
    if (errors == 0)
      $display("PASS: tb_wolf_memsys (connectivity: routing, blit->fb->VRAM, dma_palette copy, blit_irq->int1, palram mirror, scan channel, io/sound/pic/ctrl taps)");
    else
      $display("RESULT: %0d error(s)", errors);
    $finish;
  end

  initial begin #20_000_000; $display("FAIL: global timeout"); $finish; end
endmodule

`default_nettype wire
