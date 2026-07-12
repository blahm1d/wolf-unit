// tb_wide_blit.sv — write-drain THROUGHPUT on a WIDE consecutive blit row (what the fights do,
// but the f200 graveyard-pan replay lacks). Drives NPIX sequential fb writes (ascending OR
// descending via +desc) into stv_vram_ddr_top, then times the cycles until every beat has
// committed to the DDR3 model. Sweep +cbusy to model the real f2h bridge latency. Compares the
// single-beat drain vs the burst drain (whichever top is compiled in).
`timescale 1ns/1ps
`default_nettype none
module tb_wide_blit;
  localparam int    VRAMW     = 32'h80000;
  localparam [28:0] VRAM_DDRB = 29'h6400000;
  reg clk = 0;  always #5 clk = ~clk;
  reg rst = 1, sdram_por = 1;

  reg         fb_we = 0;
  reg  [18:0] fb_addr = '0;
  reg  [15:0] fb_wdata = '0;
  wire        fb_ack;
  wire [31:0] rdata_nc;  wire done_nc, erase_busy_nc;
  wire [28:0] va_addr; wire [7:0] va_bc; wire va_rd, va_we;
  wire [63:0] va_din;  wire [7:0] va_be;
  wire        va_busy; wire [63:0] va_dout; wire va_drdy;
  stv_vram_ddr_top #(.VRAMW(VRAMW), .VRAM_DDR_BASE(VRAM_DDRB)) u_vram (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .req(1'b0), .we(1'b0), .widx(28'd0), .boff(4'd0), .sz(6'd0), .wd(32'd0),
    .videobank(1'b0), .dma_palette(16'd0), .rdata(rdata_nc), .done(done_nc),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack),
    .erase_start(1'b0), .erase_row0(9'd0), .erase_lines(10'd0), .erase_busy(erase_busy_nc),
    .scan_req(1'b0), .scan_addr(19'd0), .scan_data(), .scan_ack(),
    .ddram_addr(va_addr), .ddram_burstcnt(va_bc), .ddram_rd(va_rd), .ddram_we(va_we),
    .ddram_din(va_din), .ddram_be(va_be),
    .ddram_busy(va_busy), .ddram_dout(va_dout), .ddram_dout_ready(va_drdy));

  reg [7:0] cbusy = 8'd16;
  wire [31:0] derr;
  ddr3_avalon_model #(.BASE(VRAM_DDRB), .SW(22)) u_mdl (
    .clk(clk), .rst(sdram_por), .addr(va_addr), .burstcnt(va_bc), .rd(va_rd), .we(va_we),
    .din(va_din), .be(va_be), .busy(va_busy), .dout(va_dout), .dout_ready(va_drdy),
    .cfg_busy(cbusy), .cfg_rlat(cbusy), .cfg_maxburst(8'd32), .cfg_gapevery(8'd0),
    .cfg_ignore_be(1'b1), .cfg_write_lat(8'd0), .err_count(derr));

  task automatic fbw(input [18:0] a, input [15:0 ] d);
    begin
      @(posedge clk); fb_addr <= a; fb_wdata <= d; fb_we <= 1'b1;
      @(posedge clk); while (!fb_ack) @(posedge clk);
      fb_we <= 1'b0;
    end
  endtask

  localparam [16:0] B0 = 17'h200;       // base beat (entry 0x800)
  integer NPIX, cyc0, cyc1, i, errors, e, L; reg descend;
  reg [63:0] got;
  function automatic [15:0] pat(input [18:0] e); pat = 16'hC000 | e[11:0]; endfunction
  initial begin
    NPIX = 256; if (!$value$plusargs("npix=%d", NPIX)) NPIX = 256;
    if (!$value$plusargs("cbusy=%d", cbusy)) cbusy = 8'd16;
    descend = 0; if ($test$plusargs("desc")) descend = 1;
    repeat (5) @(posedge clk); sdram_por <= 0; repeat (50) @(posedge clk); rst <= 0; repeat (5) @(posedge clk);

    cyc0 = $time/10;
    for (i = 0; i < NPIX; i = i + 1) begin
      e = descend ? (({B0,2'd0}) + (NPIX-1) - i) : (({B0,2'd0}) + i);
      fbw(e[18:0], pat(e[18:0]));
    end
    cyc1 = $time/10;                    // sustained write rate = loop time (fb_ack stalls on FIFO-full)
    repeat (4000) @(posedge clk);       // let the tail drain before verifying

    // verify every beat committed
    errors = 0;
    for (i = 0; i < NPIX/4; i = i + 1) begin
      got = u_mdl.mem[B0 + i[16:0]];
      for (L = 0; L < 4; L++) begin
        e = ({B0,2'd0}) + i*4 + L;
        if (got[L*16 +: 16] !== pat(e[18:0])) errors++;
      end
    end
    $display("WIDE-BLIT npix=%0d desc=%0d cbusy=%0d -> drain=%0d cyc = %0d.%0d clk/px  errors=%0d",
             NPIX, descend, cbusy, (cyc1-cyc0), (cyc1-cyc0)/NPIX, ((cyc1-cyc0)*10/NPIX)%10, errors);
    $finish;
  end
  initial begin repeat (500000) @(posedge clk); $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
