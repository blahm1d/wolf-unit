`timescale 1ns/1ps
`default_nettype none

module tb_wolf_cmos_persistence;
  import wolf_pkg::*;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic rst = 1'b1;
  logic mem_req = 1'b0, mem_we = 1'b0;
  logic [31:0] mem_addr = 32'd0, mem_wdata = 32'd0, mem_rdata;
  logic [5:0] mem_size = 6'd16;
  logic mem_ack;
  logic nvram_ext_en = 1'b0, nvram_ext_wr = 1'b0;
  logic [15:0] nvram_ext_addr = 16'd0;
  logic [7:0] nvram_ext_wdata = 8'd0, nvram_ext_rdata;
  logic nvram_cpu_write;
  integer dirty_pulses = 0;

  always @(posedge clk)
    if (nvram_cpu_write) dirty_pulses <= dirty_pulses + 1;

  wolf_mem #(
    .ROM_WORDS(1), .RAM_WORDS(64), .VRAM_WORDS(64),
    .PAL_WORDS(64), .GFX_PIXELS(1),
    .ROM_HEX("nonexistent.hex"), .GFX_HEX("nonexistent.hex")
  ) dut (
    .clk, .rst,
    .mem_req, .mem_we, .mem_addr, .mem_size, .mem_wdata,
    .mem_rdata, .mem_ack, .mem_srt(1'b0),
    .fb_we(1'b0), .fb_addr('0), .fb_wdata(16'd0),
    .dma_palette(16'd0), .inputs(64'hFFFF_FFFF_FFFF_FFFF),
    .snd_data_wr(), .snd_data_o(), .snd_data_rd(), .snd_reset(),
    .snd_rdata(8'hFF), .snd_stat(16'h0C00),
    .pic_wr(), .pic_wdata(), .pic_reset(),
    .pic_rdata(8'hFF), .pic_status(4'd0),
    .watchdog_kick(), .gfxbank_o(),
    .erase_start(1'b0), .erase_row0(9'd0), .erase_lines(10'd0),
    .erase_busy(),
    .nvram_ext_en, .nvram_ext_wr, .nvram_ext_addr, .nvram_ext_wdata,
    .nvram_ext_rdata, .nvram_cpu_write
  );

  task automatic bus_write(input logic [31:0] addr, input logic [31:0] data);
    @(posedge clk);
    mem_req <= 1'b1;
    mem_we <= 1'b1;
    mem_addr <= addr;
    mem_wdata <= data;
    mem_size <= 6'd16;
    @(posedge clk);
    while (!mem_ack) @(posedge clk);
    mem_req <= 1'b0;
    mem_we <= 1'b0;
    @(posedge clk);
  endtask

  task automatic bus_read(input logic [31:0] addr, output logic [31:0] data);
    @(posedge clk);
    mem_req <= 1'b1;
    mem_we <= 1'b0;
    mem_addr <= addr;
    mem_size <= 6'd16;
    @(posedge clk);
    while (!mem_ack) @(posedge clk);
    data = mem_rdata;
    mem_req <= 1'b0;
    @(posedge clk);
  endtask

  task automatic ext_write(input logic [15:0] addr, input logic [7:0] data);
    nvram_ext_en = 1'b1;
    nvram_ext_wr = 1'b1;
    nvram_ext_addr = addr;
    nvram_ext_wdata = data;
    @(posedge clk);
    #1;
  endtask

  logic [31:0] rd;
  localparam logic [31:0] CMOS_WORD_10 = 32'h01400100;

  initial begin
    repeat (3) @(posedge clk);

    ext_write(16'h0020, 8'hAA);
    ext_write(16'h0021, 8'h55);
    nvram_ext_wr = 1'b0;
    nvram_ext_addr = 16'h0020;
    repeat (2) @(posedge clk);
    #1;
    if (nvram_ext_rdata !== 8'hAA)
      $fatal(1, "external low-byte read mismatch: %02h", nvram_ext_rdata);
    nvram_ext_addr = 16'h0021;
    repeat (2) @(posedge clk);
    #1;
    if (nvram_ext_rdata !== 8'h55)
      $fatal(1, "external high-byte read mismatch: %02h", nvram_ext_rdata);

    nvram_ext_en = 1'b0;
    rst = 1'b0;
    repeat (3) @(posedge clk);

    bus_read(CMOS_WORD_10, rd);
    if (rd[15:0] !== 16'h55AA)
      $fatal(1, "restored CMOS word mismatch: %04h", rd[15:0]);

    bus_write(CMOS_WORD_10, 32'h00001234);
    bus_read(CMOS_WORD_10, rd);
    if (rd[15:0] !== 16'h55AA || dirty_pulses != 0)
      $fatal(1, "ungated CMOS write committed");

    bus_write(32'h01480000, 32'h00000000);
    bus_write(CMOS_WORD_10, 32'h00001234);
    bus_read(CMOS_WORD_10, rd);
    if (rd[15:0] !== 16'h1234 || dirty_pulses != 1)
      $fatal(1, "armed CMOS write failed: data=%04h pulses=%0d",
             rd[15:0], dirty_pulses);

    // Cabinet code may periodically rewrite an unchanged bookkeeping value.
    // That is not a dirty event and must not start another MiSTer autosave.
    bus_write(32'h01480000, 32'h00000000);
    bus_write(CMOS_WORD_10, 32'h00001234);
    bus_read(CMOS_WORD_10, rd);
    if (rd[15:0] !== 16'h1234 || dirty_pulses != 1)
      $fatal(1, "unchanged CMOS rewrite generated another dirty pulse: pulses=%0d",
             dirty_pulses);

    bus_write(CMOS_WORD_10, 32'h0000BEEF);
    bus_read(CMOS_WORD_10, rd);
    if (rd[15:0] !== 16'h1234 || dirty_pulses != 1)
      $fatal(1, "CMOSEN latch was not one-shot");

    $display("PASS tb_wolf_cmos_persistence");
    $finish;
  end
endmodule

`default_nettype wire
