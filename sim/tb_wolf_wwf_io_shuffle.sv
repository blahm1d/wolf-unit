`timescale 1ns/1ps
`default_nettype none

module tb_wolf_wwf_io_shuffle;
  import wolf_pkg::*;

  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;

  logic mem_req = 1'b0, mem_we = 1'b0;
  logic [31:0] mem_addr = 32'h0, mem_wdata = 32'h0, mem_rdata;
  logic [5:0] mem_size = 6'd16;
  logic mem_ack;
  logic snd_reset, pic_reset, watchdog_kick;
  logic saw_watchdog = 1'b0;

  always @(posedge clk) if (watchdog_kick) saw_watchdog <= 1'b1;

  wolf_mem #(
    .ROM_WORDS(1), .RAM_WORDS(1), .VRAM_WORDS(1), .PAL_WORDS(1),
    .CMOS_WORDS(1), .GFX_PIXELS(1), .WWF_IO_SHUFFLE(1'b1),
    .ROM_HEX("nonexistent.hex"), .GFX_HEX("nonexistent.hex")
  ) dut (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .fb_we(1'b0), .fb_addr(19'h0), .fb_wdata(16'h0), .dma_palette(16'h0),
    .inputs(64'hDDDD_CCCC_BBBB_AAAA),
    .snd_data_wr(), .snd_data_o(), .snd_data_rd(), .snd_reset(snd_reset),
    .snd_rdata(8'h00), .snd_stat(16'h0ABC),
    .pic_wr(), .pic_wdata(), .pic_reset(pic_reset),
    .pic_rdata(8'h00), .pic_status(4'h5),
    .watchdog_kick(watchdog_kick), .gfxbank_o(),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0), .erase_busy()
  );

  int errors = 0;
  localparam logic [31:0] IO_BASE = 32'h0180_0000;

  function automatic logic [31:0] io_addr(input int physical_offset);
    io_addr = IO_BASE + (physical_offset << 4);
  endfunction

  task automatic xfer(input logic we, input [31:0] addr,
                      input [15:0] wdata, output [15:0] rdata);
    begin
      @(posedge clk);
      mem_req <= 1'b1; mem_we <= we; mem_addr <= addr;
      mem_size <= 6'd16; mem_wdata <= {16'h0000, wdata};
      @(posedge clk);
      while (!mem_ack) @(posedge clk);
      rdata = mem_rdata[15:0];
      mem_req <= 1'b0; mem_we <= 1'b0;
      @(posedge clk);
    end
  endtask

  task automatic write16(input int physical_offset, input [15:0] data);
    logic [15:0] unused;
    begin xfer(1'b1, io_addr(physical_offset), data, unused); end
  endtask

  task automatic expect_read(input int physical_offset, input [15:0] expected,
                             input string name);
    logic [15:0] got;
    begin
      xfer(1'b0, io_addr(physical_offset), 16'h0000, got);
      if (got !== expected) begin
        $display("FAIL %-26s phys=%0d got=%04x expected=%04x",
                 name, physical_offset, got, expected);
        errors++;
      end else $display("ok   %-26s phys=%0d value=%04x", name, physical_offset, got);
    end
  endtask

  task automatic verify_map(input int mode, input int p0, input int p1,
                            input int p2, input int p3, input int p4);
    begin
      write16(0, mode[15:0]);
      expect_read(p0, 16'hAAAA, $sformatf("mode%0d IN0", mode));
      expect_read(p1, 16'hBBBB, $sformatf("mode%0d IN1", mode));
      expect_read(p2, 16'hDDDD, $sformatf("mode%0d DSW", mode));
      expect_read(p3, 16'hCCCC, $sformatf("mode%0d IN2", mode));
      expect_read(p4, 16'h5ABC, $sformatf("mode%0d status", mode));
    end
  endtask

  initial begin
    repeat (4) @(posedge clk);
    rst <= 1'b0;
    @(posedge clk);

    verify_map(0, 0, 1, 2, 3, 4);
    verify_map(1, 4, 8, 1, 9, 2);
    verify_map(2, 8, 2, 4, 6, 1);
    verify_map(3, 1, 8, 2, 10, 5);
    verify_map(4, 2, 4, 1, 7, 8);

    // Writes pass through the same selected table.
    write16(0, 16'd1);
    write16(8, 16'h0030); // mode 1: physical 8 -> logical io_w case 1
    if (snd_reset !== 1'b1 || pic_reset !== 1'b1) begin
      $display("FAIL shuffled reset write snd=%0b pic=%0b", snd_reset, pic_reset);
      errors++;
    end
    write16(8, 16'h0020);
    if (snd_reset !== 1'b0 || pic_reset !== 1'b1) begin
      $display("FAIL shuffled reset release snd=%0b pic=%0b", snd_reset, pic_reset);
      errors++;
    end
    saw_watchdog = 1'b0;
    write16(9, 16'h0000); // mode 1: physical 9 -> logical io_w case 3
    if (!saw_watchdog) begin
      $display("FAIL shuffled watchdog write was not observed");
      errors++;
    end

    if (errors == 0) $display("PASS: tb_wolf_wwf_io_shuffle");
    else             $fatal(1, "tb_wolf_wwf_io_shuffle: %0d error(s)", errors);
    $finish;
  end

  initial begin
    #500000;
    $fatal(1, "tb_wolf_wwf_io_shuffle: timeout");
  end
endmodule

`default_nettype wire
