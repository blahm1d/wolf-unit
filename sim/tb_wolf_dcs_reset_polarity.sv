// tb_wolf_dcs_reset_polarity.sv -- focused regression for the real UMK3
// DCS reset sequence observed in mame-gospel/trace/picstat.txt.
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_dcs_reset_polarity;
  import wolf_pkg::*;

  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;

  logic        mem_req = 1'b0, mem_we = 1'b0;
  logic [31:0] mem_addr = 32'h0, mem_wdata = 32'h0, mem_rdata;
  logic  [5:0] mem_size = 6'd16;
  logic        mem_ack;
  logic        snd_reset;

  wolf_mem #(
    .ROM_WORDS(1), .RAM_WORDS(1), .VRAM_WORDS(1), .PAL_WORDS(1),
    .CMOS_WORDS(1), .GFX_PIXELS(1),
    .ROM_HEX("nonexistent.hex"), .GFX_HEX("nonexistent.hex")
  ) dut (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .fb_we(1'b0), .fb_addr(19'h0), .fb_wdata(16'h0), .dma_palette(16'h0),
    .inputs(64'hFFFF_FFFF_FFFF_FFFF),
    .snd_data_wr(), .snd_data_o(), .snd_data_rd(), .snd_reset(snd_reset),
    .snd_rdata(8'h00), .snd_stat(16'h0C00),
    .pic_wr(), .pic_wdata(), .pic_reset(), .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(), .gfxbank_o(),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0), .erase_busy()
  );

  int errors = 0;

  task automatic write16(input logic [31:0] addr, input logic [15:0] data);
    begin
      @(posedge clk);
      mem_req <= 1'b1;
      mem_we <= 1'b1;
      mem_addr <= addr;
      mem_size <= 6'd16;
      mem_wdata <= {16'h0, data};
      @(posedge clk);
      while (!mem_ack) @(posedge clk);
      mem_req <= 1'b0;
      mem_we <= 1'b0;
      @(posedge clk);
    end
  endtask

  task automatic expect_reset(input [8*48-1:0] name, input logic expected);
    begin
      if (snd_reset !== expected) begin
        $display("FAIL %0s: snd_reset=%0b expected=%0b", name, snd_reset, expected);
        errors++;
      end else begin
        $display("ok   %0s: snd_reset=%0b", name, snd_reset);
      end
    end
  endtask

  initial begin
    repeat (4) @(posedge clk);
    rst <= 1'b0;
    @(posedge clk);

    // MAME machine_reset ends with reset_w(1): DCS is running before the first I/O write.
    expect_reset("power-on DCS released", 1'b0);

    // Exact first control writes from picstat.txt, at the shuffled I/O address.
    write16(32'h0187FF90, 16'h0030);
    expect_reset("MAME 0030 asserts DCS reset", 1'b1);
    write16(32'h0187FF90, 16'h0020);
    expect_reset("MAME 0020 releases DCS reset", 1'b0);

    if (errors == 0) $display("PASS wolf_dcs_reset_polarity");
    else             $display("FAIL wolf_dcs_reset_polarity: %0d error(s)", errors);
    $finish;
  end

  initial begin
    #100000;
    $display("FAIL wolf_dcs_reset_polarity: timeout");
    $finish;
  end
endmodule

`default_nettype wire
