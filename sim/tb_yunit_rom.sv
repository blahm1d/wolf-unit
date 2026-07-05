// tb_yunit_rom.sv — Phase 6 W1b: verify the external program-ROM path (USE_EXT_ROM)
// of yunit_mem returns byte-identical CPU field reads vs the internal rom[] array.
// Compile with +define+USE_EXT_ROM. A behavioral ROM model with real (non-zero)
// read latency exercises the shared M_GFX req/ack fetch. Also checks that an
// out-of-program-range R_ROM read returns 0 (falls through to read_word()=0).
`timescale 1ns/1ps
`default_nettype none
module tb_yunit_rom;
  import yunit_pkg::*;
  localparam logic [27:0] WB_ROM       = 28'(YMAP_MAINDATA_BASE >> 4); // 0x0FF80000
  localparam logic [27:0] ROM_PROG_OFF = 28'h60000;
  localparam logic [27:0] ROMW         = 28'h20000;
  localparam logic [23:0] SDRAM_ROMB   = 24'(32'h180000);             // = GFX_PIXELS

  logic clk=0, rst=1; always #5 clk=~clk;
  logic mem_req=0, mem_we=0; logic [31:0] mem_addr=0; logic [5:0] mem_size=0;
  logic [31:0] mem_wdata=0, mem_rdata; logic mem_ack;
  logic gfx_rd; logic [23:0] gfx_raddr; logic [7:0] gfx_rdata; logic gfx_rack;

  yunit_mem u (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size),
    .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .fb_we(1'b0), .fb_addr('0), .fb_wdata('0), .dma_palette('0),
    .inputs('1), .snd_select(), .snd_trig(), .snd_reset(),
    .erase_start(1'b0), .erase_row0('0), .erase_lines('0), .erase_busy(),
    .gfx_rd(gfx_rd), .gfx_raddr(gfx_raddr), .gfx_rdata(gfx_rdata), .gfx_rack(gfx_rack));

  // deterministic ROM word content: word(k) = (k*3+1) ^ (k>>5), 16-bit.
  function automatic logic [15:0] romword(input logic [27:0] k);
    romword = 16'((k*28'd3 + 28'd1) ^ (k >> 5));
  endfunction
  // behavioral ROM byte reader over the external port (little-endian words @SDRAM_ROMB),
  // 1-cycle latency, one ack pulse per gfx_rd rising edge.
  logic gfx_rd_d=0;
  function automatic logic [7:0] rombyte(input logic [23:0] a);
    logic [27:0] k; logic [15:0] w;
    k = (24'(a - SDRAM_ROMB)) >> 1;                // ROM word index
    w = romword(k);
    rombyte = a[0] ? w[15:8] : w[7:0];
  endfunction
  always @(posedge clk) begin
    gfx_rd_d <= gfx_rd;
    gfx_rack <= 1'b0;
    if (gfx_rd & ~gfx_rd_d) begin
      gfx_rdata <= rombyte(gfx_raddr);
      gfx_rack  <= 1'b1;
    end
  end

  // expected in-range R_ROM read: 3-word window {word relr+2,+1,+0} -> field extract.
  function automatic logic [31:0] expect_rom(input logic [31:0] addr, input logic [5:0] sz);
    logic [27:0] widx; logic [3:0] boff; logic [27:0] relr; logic [47:0] win; logic [47:0] mask;
    widx = addr[31:4]; boff = addr[3:0]; relr = (widx - WB_ROM) - ROM_PROG_OFF;
    win  = {romword(relr+28'd2), romword(relr+28'd1), romword(relr+28'd0)};
    mask = (48'd1 << sz) - 48'd1;
    expect_rom = 32'((win >> boff) & mask);
  endfunction

  int errs=0;
  task automatic do_read(input logic [31:0] addr, input logic [5:0] sz,
                         input logic [31:0] exp, input string nm);
    logic [31:0] got;
    @(posedge clk); mem_addr <= addr; mem_size <= sz; mem_we <= 1'b0; mem_req <= 1'b1;
    @(posedge clk); mem_req <= 1'b0;
    while (!mem_ack) @(posedge clk);
    got = mem_rdata;
    @(posedge clk);
    if (got === exp) $display("PASS %-14s addr=%08x sz=%0d rdata=%08x", nm, addr, sz, got);
    else begin $display("FAIL %-14s addr=%08x sz=%0d got=%08x exp=%08x", nm, addr, sz, got, exp); errs++; end
  endtask
  // bit-address of program word k (k = index into rom[], 0..ROMW-1), + boff
  function automatic logic [31:0] romaddr(input logic [27:0] k, input logic [3:0] boff);
    romaddr = {(WB_ROM + ROM_PROG_OFF + k), boff};
  endfunction

  initial begin
    repeat (4) @(posedge clk); rst <= 1'b0; repeat (2) @(posedge clk);
    do_read(romaddr(28'h00000,4'd0), 6'd16, expect_rom(romaddr(28'h00000,4'd0),6'd16), "rom_word0");
    do_read(romaddr(28'h00001,4'd0), 6'd16, expect_rom(romaddr(28'h00001,4'd0),6'd16), "rom_word1");
    do_read(romaddr(28'h01000,4'd0), 6'd16, expect_rom(romaddr(28'h01000,4'd0),6'd16), "rom_deep");
    do_read(romaddr(28'h1FFFE,4'd0), 6'd16, expect_rom(romaddr(28'h1FFFE,4'd0),6'd16), "rom_resetvec");
    do_read(romaddr(28'h00000,4'd0), 6'd32, expect_rom(romaddr(28'h00000,4'd0),6'd32), "rom_word32");
    do_read(romaddr(28'h00040,4'd8), 6'd16, expect_rom(romaddr(28'h00040,4'd8),6'd16), "rom_boff8");
    do_read(romaddr(28'h00080,4'd4), 6'd32, expect_rom(romaddr(28'h00080,4'd4),6'd32), "rom_straddle");
    // out-of-program-range R_ROM read (rel < ROM_PROG_OFF): expect 0 (normal path)
    do_read({WB_ROM, 4'd0}, 6'd16, 32'h0, "rom_oob_below");
    if (errs==0) $display("== tb_yunit_rom PASS (external ROM == internal semantics, 8 reads)");
    else         $display("== tb_yunit_rom FAIL (%0d errors)", errs);
    $finish;
  end
  initial begin #200000; $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
