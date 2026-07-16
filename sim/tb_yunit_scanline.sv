// tb_yunit_scanline.sv — verify the double-buffered VRAM line fetch: drive a raster-like
// vram_raddr (full-row scans, so the next row prefetches in time), backed by a behavioral
// SDRAM preloaded with a known pattern; the registered vram_rdata must match the pattern
// for the current (row,col).
`timescale 1ns/1ps
`default_nettype none
module tb_yunit_scanline;
  localparam int FB=18, AW=18, LAT=2;
  logic clk=0, rst=1; always #5 clk=~clk;
  logic vblank=1;
  logic [FB-1:0] vram_raddr=0; logic [15:0] vram_rdata;
  logic scan_req; logic [17:0] scan_addr; logic [15:0] scan_data; logic scan_ack;

  yunit_scanline #(.FB_ADDR_W(FB)) dut (
    .clk(clk), .rst(rst), .ce_pix(1'b1), .vblank(vblank), .frame_row0((FB-9)'(0)),
    .vram_raddr(vram_raddr), .vram_rdata(vram_rdata),
    .scan_req(scan_req), .scan_addr(scan_addr), .scan_data(scan_data), .scan_ack(scan_ack));
  // read-only scan channel -> sdram_model (wr tied off)
  sdram_model #(.AW(AW), .LATENCY(LAT)) mem (
    .clk(clk), .rst(rst), .addr(scan_addr[AW-1:0]), .din(16'h0), .be(2'b00),
    .rd(scan_req), .wr(1'b0), .dout(scan_data), .ack(scan_ack));

  function automatic logic [15:0] patt(input int e); patt = e[15:0]; endfunction
  int errs=0, nchk=0;
  task automatic px(input int row, input int col, input logic do_chk);
    @(posedge clk); vram_raddr <= (row<<9) | col;
    @(posedge clk);                       // addr valid; 1-clk registered read...
    @(posedge clk);                       // ...settled (hold addr; avoids NBA-race in the check)
    if (do_chk) begin
      nchk++;
      if (vram_rdata !== patt((row<<9)|col)) begin
        $display("FAIL r%0d c%0d = %04x exp %04x", row, col, vram_rdata, patt((row<<9)|col)); errs++;
      end
    end
  endtask

  initial begin
    // preload the SDRAM: entry e -> patt(e)
    repeat(3) @(posedge clk); rst<=0; @(posedge clk);
    for (int e=0; e<4*512; e++) mem.mem[e] = patt(e);
    // frame start
    repeat(2) @(posedge clk); vblank<=1'b0;
    // let the top row (row 0) + next (row 1) prefetch
    repeat(6000) @(posedge clk);
    // scan rows 0..2 fully (prefetch pacing), checking sample columns
    for (int row=0; row<3; row++) begin
      for (int col=0; col<512; col++)
        px(row, col, (col==0)||(col==100)||(col==255)||(col==400)||(col==511));
    end
    if (errs==0) $display("== tb_yunit_scanline PASS (%0d sampled pixels match VRAM)", nchk);
    else         $display("== tb_yunit_scanline FAIL (%0d/%0d)", errs, nchk);
    $finish;
  end
  initial begin #4000000; $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
