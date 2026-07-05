// tb_yunit_gfx.sv — Phase 6 W1: verify the external-gfx (USE_EXT_GFX) path of
// yunit_mem returns byte-identical CPU gfx-window (R_GFX) reads vs the internal
// gfx[] array. Compile with +define+USE_EXT_GFX. A behavioral gfx model with a
// real (non-zero) read latency exercises the M_GFX req/ack handshake.
`timescale 1ns/1ps
`default_nettype none
module tb_yunit_gfx;
  import yunit_pkg::*;
  localparam logic [27:0] WB_GFX = 28'(YMAP_GFX_BASE >> 4);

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

  // deterministic gfx contents (no 1.5MB array): byte(a) = a^(a>>8)^(a>>16)
  function automatic logic [7:0] gfxbyte(input logic [23:0] a);
    gfxbyte = a[7:0] ^ a[15:8] ^ a[23:16];
  endfunction
  // behavioral gfx reader: 1-cycle-latency, one ack pulse per gfx_rd rising edge.
  logic gfx_rd_d=0;
  always @(posedge clk) begin
    gfx_rd_d <= gfx_rd;
    gfx_rack <= 1'b0;
    if (gfx_rd & ~gfx_rd_d) begin
      gfx_rdata <= gfxbyte(gfx_raddr);
      gfx_rack  <= 1'b1;
    end
  end

  // expected R_GFX read: 6 bytes base..base+5 -> 48-bit window -> field extract
  function automatic logic [31:0] expect_gfx(input logic [31:0] addr, input logic [5:0] sz);
    logic [27:0] widx; logic [3:0] boff; logic [23:0] base; logic [47:0] win; logic [47:0] mask;
    widx = addr[31:4]; boff = addr[3:0]; base = 24'((widx - WB_GFX) << 1);
    win  = {gfxbyte(base+5), gfxbyte(base+4), gfxbyte(base+3),
            gfxbyte(base+2), gfxbyte(base+1), gfxbyte(base+0)};
    mask = (48'd1 << sz) - 48'd1;
    expect_gfx = 32'((win >> boff) & mask);
  endfunction

  task automatic do_read(input logic [31:0] addr, input logic [5:0] sz, input string nm);
    logic [31:0] got, exp;
    @(posedge clk); mem_addr <= addr; mem_size <= sz; mem_we <= 1'b0; mem_req <= 1'b1;
    @(posedge clk); mem_req <= 1'b0;
    while (!mem_ack) @(posedge clk);
    got = mem_rdata; exp = expect_gfx(addr, sz);
    @(posedge clk);
    if (got === exp) $display("PASS %-14s addr=%08x sz=%0d rdata=%08x", nm, addr, sz, got);
    else begin $display("FAIL %-14s addr=%08x sz=%0d got=%08x exp=%08x", nm, addr, sz, got, exp); errs++; end
  endtask

  int errs=0;
  initial begin
    repeat (4) @(posedge clk); rst <= 1'b0; repeat (2) @(posedge clk);
    do_read(32'h0200_0000, 6'd16, "aligned0");
    do_read(32'h0200_0010, 6'd16, "aligned1");     // widx+1
    do_read(32'h0200_00A0, 6'd16, "aligned_a");
    do_read(32'h0203_4560, 6'd16, "deep");
    do_read(32'h0200_0000, 6'd32, "word32");       // 2 words, 32-bit read
    do_read(32'h0200_0008, 6'd8,  "byte_boff8");   // boff=8, 8-bit field
    do_read(32'h0201_2340, 6'd16, "mid");
    if (errs==0) $display("== tb_yunit_gfx PASS (external gfx == internal semantics, %0d reads)", 7);
    else         $display("== tb_yunit_gfx FAIL (%0d errors)", errs);
    $finish;
  end
  initial begin #200000; $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
