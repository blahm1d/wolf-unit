// tb_yunit_mem.sv — self-checking test for the Y-unit memory controller.
//
// Drives the TMS34010 core's request-valid memory protocol directly (a "fake
// core") and checks:
//   1. reset-vector read     : 32b @ 0xFFFFFFE0  -> 0xFFE0F5C0
//   2. first-instruction read: 16b @ 0xFFE0F5C0  -> 0x0360
//   3. first-instr as 32b    : 32b @ 0xFFE0F5C0  -> 0x05700360
//   4. RAM word roundtrip     : 32b @ 0x01000000
//   5. cross-word field RMW   : a 16b field straddling two 16b words
//   6. field-write preservation: surrounding bits untouched
// (5+6 de-risk birdybro A0005 — fields that cross a 16-bit word boundary.)

`default_nettype none
`timescale 1ns/1ps

module tb_yunit_mem;
  import yunit_pkg::*;

  logic clk = 0, rst = 1;
  always #5 clk = ~clk;

  logic        mem_req = 0, mem_we = 0;
  logic [31:0] mem_addr = 0, mem_wdata = 0;
  logic  [5:0] mem_size = 0;
  logic [31:0] mem_rdata;
  logic        mem_ack;

  // RAM_WORDS kept small for the unit test — iverilog unrolls the init loop,
  // and the TB only touches the first few RAM words. Real default is 0x20000.
  yunit_mem #(.ROM_HEX("build/smashtv_maindata.hex"), .RAM_WORDS(4096),
              .VRAM_WORDS(256), .PAL_WORDS(256), .CMOS_WORDS(256)) dut (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .fb_we(1'b0), .fb_addr('0), .fb_wdata(16'h0), .inputs(64'hFFFF_FFFF_FFFF_FFFF), .dma_palette(16'h0)
  );

  int errors = 0;

  task automatic xfer(input logic we, input [31:0] addr, input [5:0] size,
                      input [31:0] wdata, output [31:0] rdata);
    begin
      @(posedge clk);
      mem_req <= 1'b1; mem_we <= we; mem_addr <= addr; mem_size <= size; mem_wdata <= wdata;
      @(posedge clk);
      while (!mem_ack) @(posedge clk);
      rdata = mem_rdata;
      mem_req <= 1'b0; mem_we <= 1'b0;
      @(posedge clk);
    end
  endtask

  task automatic rd(input [31:0] addr, input [5:0] size, output [31:0] d);
    begin xfer(1'b0, addr, size, 32'h0, d); end
  endtask
  task automatic wr(input [31:0] addr, input [5:0] size, input [31:0] d);
    logic [31:0] dump; begin xfer(1'b1, addr, size, d, dump); end
  endtask

  task automatic check(input [127:0] name, input [31:0] got, input [31:0] exp);
    begin
      if (got !== exp) begin
        $display("FAIL: %0s = %08x, expected %08x", name, got, exp);
        errors = errors + 1;
      end else
        $display("ok:   %0s = %08x", name, got);
    end
  endtask

  logic [31:0] d;
  initial begin
    repeat (4) @(posedge clk);
    rst <= 0;
    @(posedge clk);

    // 1. reset vector
    rd(32'hFFFFFFE0, 6'd32, d); check("reset_vec", d, 32'hFFE0F5C0);
    // 2. first instruction word
    rd(32'hFFE0F5C0, 6'd16, d); check("first_instr16", d, 32'h00000360);
    // 3. first instruction as 32-bit
    rd(32'hFFE0F5C0, 6'd32, d); check("first_instr32", d, 32'h05700360);

    // 4. RAM 32-bit roundtrip (word aligned)
    wr(32'h01000000, 6'd32, 32'hDEADBEEF);
    rd(32'h01000000, 6'd32, d); check("ram_rt32", d, 32'hDEADBEEF);

    // 5. cross-word field: clear two words, write a 16b field at boff=8
    //    (bits 8..23 -> word0[15:8] + word1[7:0]), value 0xABCD.
    wr(32'h01000000, 6'd16, 32'h0000);
    wr(32'h01000010, 6'd16, 32'h0000);
    wr(32'h01000008, 6'd16, 32'h0000ABCD);       // boff = 8
    rd(32'h01000000, 6'd16, d); check("xword_w0", d, 32'h0000CD00);
    rd(32'h01000010, 6'd16, d); check("xword_w1", d, 32'h000000AB);
    rd(32'h01000008, 6'd16, d); check("xword_field", d, 32'h0000ABCD);

    // 6. preservation: set both words to 0xFFFF, clear an 8b field at boff=12
    //    (bits 12..19 -> word0[15:12] + word1[3:0]).
    wr(32'h01000000, 6'd16, 32'hFFFF);
    wr(32'h01000010, 6'd16, 32'hFFFF);
    wr(32'h0100000C, 6'd8, 32'h00000000);        // boff = 12
    rd(32'h01000000, 6'd16, d); check("preserve_w0", d, 32'h00000FFF);
    rd(32'h01000010, 6'd16, d); check("preserve_w1", d, 32'h0000FFF0);

    if (errors == 0) $display("PASS: tb_yunit_mem (all checks)");
    else             $display("RESULT: %0d error(s)", errors);
    $finish;
  end

  initial begin #500000; $display("FAIL: global timeout"); $finish; end

endmodule

`default_nettype wire
