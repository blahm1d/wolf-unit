// tb_wolf_mem_srt_units.sv — direct unit checks for wolf_mem's NON-DDR3 SRT paths.
// Compile twice (sim/run_wolf_mem_srt_units.sh):
//   (1) plain              -> the functional behavioral memcpy branch
//   (2) +define+USE_HW_VRAM -> the sequential 1024-entry 2-port-BRAM engine (M_SRB)
// Both configs share the same port list and the same vram[] backdoor.
//
// Checks (directed, against independently computed expectations):
//   latch    : SRT read at 0x1FE000 acks; rdata = videobank byte lane of the two
//              base entries field-extracted (A0033); buffer content proven via the
//              transfer below.
//   transfer : SRT write at 0x00100000 copies 1024 FULL 16-bit entries (palette-high
//              bytes INCLUDED — bit15 set in the preseed) to entries 0x20000..+1023;
//              write data/size are DISCARDED; neighbors untouched.
//   non-VRAM : SRT qualifier on a RAM access executes as a NORMAL access (the write
//              lands normally; the sim warning prints).
`timescale 1ns/1ps

module tb_wolf_mem_srt_units;
  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic rst = 1'b1;

  logic        mem_req = 1'b0, mem_we = 1'b0, mem_srt = 1'b0;
  logic [31:0] mem_addr = '0, mem_wdata = '0, mem_rdata;
  logic  [5:0] mem_size = 6'd16;
  logic        mem_ack;

  wolf_mem u_mem (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .mem_srt(mem_srt),
    .fb_we(1'b0), .fb_addr(19'd0), .fb_wdata(16'd0),
    .dma_palette(16'h0000),
    .inputs(64'hFFFF_FFFF_FFFF_FFFF),
    .snd_data_wr(), .snd_data_o(), .snd_data_rd(), .snd_reset(),
    .snd_rdata(8'hFF), .snd_stat(16'h0C00),
    .pic_wr(), .pic_wdata(), .pic_reset(),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(), .gfxbank_o(),
    .erase_start(1'b0), .erase_row0(9'd0), .erase_lines(10'd0), .erase_busy()
  );

  integer fails = 0;

  task automatic bus_op(input logic we, input logic srt, input logic [31:0] addr,
                        input logic [5:0] sz, input logic [31:0] wd,
                        output logic [31:0] rd);
    int t;
    @(posedge clk);
    mem_we <= we; mem_srt <= srt; mem_addr <= addr; mem_size <= sz; mem_wdata <= wd;
    mem_req <= 1'b1;
    t = 0;
    while (mem_ack !== 1'b1) begin
      @(posedge clk); t++;
      if (t > 100000) begin
        $display("TEST_RESULT: FAIL: bus op timeout addr=%08h we=%0d srt=%0d", addr, we, srt);
        $finish;
      end
    end
    rd = mem_rdata;
    mem_req <= 1'b0; mem_srt <= 1'b0;
    @(posedge clk);
    @(posedge clk);
  endtask

  function automatic logic [15:0] seed_entry(input int unsigned e);
    // rows 510/511 (the latch source) get distinct row-tagged patterns; bit15 set
    // everywhere so a pixel-only (low-byte) copy is caught.
    int unsigned r, c;
    r = e >> 9; c = e & 511;
    if (r == 510)      seed_entry = 16'h9500 ^ 16'(c);
    else if (r == 511) seed_entry = 16'hA600 ^ 16'(c);
    else               seed_entry = 16'h8000 | 16'((r*13 + c*5) & 'h7FFF);
  endfunction

  logic [31:0] rd;
  int unsigned e;
  logic [15:0] exp16, got16;

  initial begin : main
    repeat (4) @(posedge clk);
    rst = 1'b0;
    @(posedge clk);
    // preseed the whole VRAM entry space via the backdoor (both configs: vram[])
    for (e = 0; e < 32'h80000; e++) u_mem.vram[e] = seed_entry(e);
    @(posedge clk);

    // ---- latch: SRT read at 0x1FE000 (rows 510/511), PSIZE-8-shaped (sz=8) ----
    bus_op(1'b0, 1'b1, 32'h001F_E000, 6'd8, 32'h0, rd);
    // A0033 rdata: videobank=0 (reset) -> palette-high lane of entries 0x3FC00/0x3FC01,
    // field sz=8 boff=0 -> low 8 bits of {e1[15:8], e0[15:8]}.
    exp16 = {seed_entry(32'h3FC01) >> 8, seed_entry(32'h3FC00) >> 8};
    if (rd !== {24'h0, exp16[7:0]}) begin
      fails++;
      $display("FAIL: latch rdata = %08h expected %08h", rd, {24'h0, exp16[7:0]});
    end

    // ---- transfer: SRT write at 0x00100000 -> entries 0x20000..+1023 ----------
    // wdata/size deliberately garbage: they must be DISCARDED.
    bus_op(1'b1, 1'b1, 32'h0010_0000, 6'd16, 32'hDEAD_DEAD, rd);
    for (e = 0; e < 1024; e++) begin
      exp16 = seed_entry((510 << 9) + (e & 511) + ((e >> 9) << 9)); // rows 510/511 source
      got16 = u_mem.vram[32'h20000 + e];
      if (got16 !== exp16) begin
        fails++;
        if (fails < 10)
          $display("FAIL: transfer entry %0d = %04h expected %04h", e, got16, exp16);
      end
    end
    // neighbors untouched (entry just below / just above the window)
    if (u_mem.vram[32'h20000 - 1] !== seed_entry(32'h20000 - 1)) begin
      fails++; $display("FAIL: transfer clobbered entry below the window");
    end
    if (u_mem.vram[32'h20000 + 1024] !== seed_entry(32'h20000 + 1024)) begin
      fails++; $display("FAIL: transfer clobbered entry above the window");
    end

    // ---- non-VRAM SRT: executes as a NORMAL access (warning prints in sim) ----
    bus_op(1'b1, 1'b1, 32'h0100_0100, 6'd16, 32'h0000_BEEF, rd);   // R_RAM word write
    bus_op(1'b0, 1'b0, 32'h0100_0100, 6'd16, 32'h0, rd);
    if (rd[15:0] !== 16'hBEEF) begin
      fails++;
      $display("FAIL: non-VRAM SRT write did not execute normally (read %04h)", rd[15:0]);
    end

    if (fails == 0) $display("TEST_RESULT: PASS");
    else            $display("TEST_RESULT: FAIL (%0d)", fails);
    $finish;
  end

  initial begin : watchdog
    #20_000_000;
    $display("TEST_RESULT: FAIL: watchdog");
    $finish;
  end
endmodule
