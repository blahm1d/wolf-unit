// Open Ice starts page 0 at physical VRAM row 511, then wraps to row 0.
// Prove that the line-buffer tag wraps at the same nine-bit boundary. With
// the former ten-bit tag, row 0 was redundantly reloaded into the active
// buffer and the row-1 prefetch missed this deliberately bounded budget.
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_scanline_wrap #(
  // One physical row still streams ahead of the 10-clk pixel cadence, while
  // the old redundant active-row reload makes the following prefetch miss.
  parameter int LAT = 10
);
  localparam int FB = 19;
`ifdef MUTATE_TEN_BIT_ROW_TAG
  localparam int ROWW = 10;
`else
  localparam int ROWW = 9;
`endif
  logic clk = 0, rst = 1;
  always #5 clk = ~clk;

  logic ce_pix = 0;
  logic vblank = 1;
  logic [FB-1:0] vram_raddr = 0;
  logic [15:0] vram_rdata;
  logic scan_req;
  logic [18:0] scan_addr;
  logic [15:0] scan_data;
  logic scan_ack;

  yunit_scanline #(
    .FB_ADDR_W(FB), .NCOL(512), .ROW_ADDR_W(ROWW)
  ) dut (
    .clk(clk), .rst(rst), .ce_pix(ce_pix), .vblank(vblank),
    .frame_row0(ROWW'(511)),
    .vram_raddr(vram_raddr), .vram_rdata(vram_rdata),
    .scan_req(scan_req), .scan_addr(scan_addr),
    .scan_data(scan_data), .scan_ack(scan_ack)
  );

  sdram_model #(.AW(18), .LATENCY(LAT)) mem (
    .clk(clk), .rst(rst), .addr(scan_addr[17:0]),
    .din(16'h0), .be(2'b00), .rd(scan_req), .wr(1'b0),
    .dout(scan_data), .ack(scan_ack)
  );

  function automatic logic [15:0] patt(input int row, input int col);
    patt = {row[7:0], col[7:0]};
  endfunction

  int errs = 0;
  int checks = 0;

  task automatic pixel(input int row, input int col);
    vram_raddr = ((row & 511) << 9) | col;
    repeat (9) @(posedge clk);
    ce_pix = 1;
    @(posedge clk);
    #1;
    if ((col == 0) || (col == 100) || (col == 255) ||
        (col == 400) || (col == 511)) begin
      checks++;
      if (vram_rdata !== patt(row & 511, col)) begin
        $display("FAIL row=%0d col=%0d got=%04x expected=%04x",
                 row & 511, col, vram_rdata, patt(row & 511, col));
        errs++;
      end
    end
    ce_pix = 0;
  endtask

  initial begin
    for (int row = 0; row < 512; row++)
      for (int col = 0; col < 512; col++)
        mem.mem[(row << 9) | col] = patt(row, col);

    repeat (3) @(posedge clk);
    rst = 0;
    // Allow row 511 and wrapped row 0 to prime in blanking.
    repeat (9000) @(posedge clk);
    vblank = 0;

    for (int col = 0; col < 512; col++) pixel(511, col);
    for (int col = 0; col < 512; col++) pixel(0, col);
    for (int col = 0; col < 512; col++) pixel(1, col);
    for (int col = 0; col < 512; col++) pixel(2, col);

    if (errs == 0)
      $display("PASS: Open Ice 511->0 scanline wrap (%0d samples)", checks);
    else
      $fatal(1, "Open Ice scanline wrap failed (%0d/%0d)", errs, checks);
    $finish;
  end

  initial begin
    #5000000;
    $display("TIMEOUT");
    $finish;
  end
endmodule
`default_nettype wire
