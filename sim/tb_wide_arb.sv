// tb_wide_arb.sv — the wide-blit C-burst write, but routed through wolf_ddr3_arb with a B-side
// read-burst generator hammering contention. Reproduces the contention-only corruption in a
// FULLY CONTROLLED stimulus (we know exactly what data must land), with per-beat instrumentation
// on the C-burst launches and the physical model write commits.
`timescale 1ns/1ps
`default_nettype none
module tb_wide_arb;
  localparam int    VRAMW     = 32'h80000;
  localparam [28:0] VRAM_DDRB = 29'h6400000;
  reg clk = 0;  always #5 clk = ~clk;
  reg rst = 1, sdram_por = 1;

  reg         fb_we = 0;  reg [18:0] fb_addr = '0;  reg [15:0] fb_wdata = '0;  wire fb_ack;
  wire [31:0] rdata_nc;  wire done_nc, erase_busy_nc;
  // A side (VRAM top)
  wire [28:0] va_addr; wire [7:0] va_bc; wire va_rd, va_we; wire [63:0] va_din; wire [7:0] va_be;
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

  // B side: a simple read-burst generator (mimics scanout contention)
  reg  [28:0] gb_addr = '0; reg [7:0] gb_bc = 8'd1; reg gb_rd = 0; wire gb_we = 0;
  wire [63:0] gb_din = 64'd0; wire [7:0] gb_be = 8'hFF;
  wire        gb_busy; wire [63:0] gb_dout; wire gb_drdy;

  // ARB -> model
  wire [28:0] dd_addr; wire [7:0] dd_bc; wire dd_rd, dd_we; wire [63:0] dd_din; wire [7:0] dd_be;
  wire        dd_busy; wire [63:0] dd_dout; wire dd_drdy;
  wolf_ddr3_arb u_arb (
    .clk(clk),
    .a_addr(va_addr), .a_burstcnt(va_bc), .a_rd(va_rd), .a_we(va_we),
    .a_din(va_din), .a_be(va_be), .a_busy(va_busy), .a_dout(va_dout), .a_dout_ready(va_drdy),
    .b_addr(gb_addr), .b_burstcnt(gb_bc), .b_rd(gb_rd), .b_we(gb_we),
    .b_din(gb_din), .b_be(gb_be), .b_busy(gb_busy), .b_dout(gb_dout), .b_dout_ready(gb_drdy),
    .ddram_addr(dd_addr), .ddram_burstcnt(dd_bc), .ddram_rd(dd_rd), .ddram_we(dd_we),
    .ddram_din(dd_din), .ddram_be(dd_be),
    .ddram_busy(dd_busy), .ddram_dout(dd_dout), .ddram_dout_ready(dd_drdy));

  reg [7:0] cbusy = 8'd16;  wire [31:0] derr;
  ddr3_avalon_model #(.BASE(VRAM_DDRB), .SW(22)) u_mdl (
    .clk(clk), .rst(sdram_por), .addr(dd_addr), .burstcnt(dd_bc), .rd(dd_rd), .we(dd_we),
    .din(dd_din), .be(dd_be), .busy(dd_busy), .dout(dd_dout), .dout_ready(dd_drdy),
    .cfg_busy(cbusy), .cfg_rlat(cbusy), .cfg_maxburst(8'd32), .cfg_gapevery(8'd0),
    .cfg_ignore_be(1'b1), .cfg_write_lat(8'd0), .err_count(derr));

  // ---- B read-burst contention generator: fire an 8-beat read every ~30 cycles ----
  integer bgap = 0;
  always @(posedge clk) if (!rst) begin
    if (gb_rd && !gb_busy) gb_rd <= 1'b0;            // request accepted
    else if (!gb_rd && (u_arb.gnt != 2'd2)) begin    // don't fight an in-flight A(=C) grant start
      bgap <= bgap + 1;
      if (bgap >= 20) begin gb_rd <= 1'b1; gb_addr <= VRAM_DDRB + 29'h1000; gb_bc <= 8'd8; bgap <= 0; end
    end
  end

  // ---- instrumentation: physical model write commits + C-burst launches ----
  integer wbeats = 0;
  always @(posedge clk) if (!rst) begin
    if (dd_we && !dd_busy)
      $display("[MDL-WR] t=%0t addr=%h(beat) din=%h be=%h gnt=%0d cst=%0d c_bp=%0d",
               $time, dd_addr - VRAM_DDRB, dd_din, dd_be, u_arb.gnt, u_vram.cst, u_vram.c_bp);
    if (u_vram.cst == 3'd0 && u_vram.drain_go && !u_vram.wf_empty && (u_vram.wf_mask[u_vram.wf_rp]==4'hF) && (u_vram.run_len >= 8'd2))
      $display("[C-BURST] t=%0t base=%h blen=%0d dir=%0d rp=%0d", $time,
               u_vram.c_burst_addr, u_vram.run_len, u_vram.pair_desc, u_vram.wf_rp);
  end

  task automatic fbw(input [18:0] a, input [15:0] d);
    begin @(posedge clk); fb_addr<=a; fb_wdata<=d; fb_we<=1'b1;
          @(posedge clk); while(!fb_ack) @(posedge clk); fb_we<=1'b0; end
  endtask

  localparam [16:0] B0 = 17'h200;
  integer NPIX, i, errors, e, L; reg descend; reg [63:0] got;
  function automatic [15:0] pat(input [18:0] en); pat = 16'hC000 | en[11:0]; endfunction
  initial begin
    NPIX = 64; if(!$value$plusargs("npix=%d", NPIX)) NPIX = 64;
    if(!$value$plusargs("cbusy=%d", cbusy)) cbusy = 8'd16;
    descend = 0; if($test$plusargs("desc")) descend = 1;
    repeat(5) @(posedge clk); sdram_por<=0; repeat(50) @(posedge clk); rst<=0; repeat(5) @(posedge clk);
    for (i=0;i<NPIX;i=i+1) begin
      e = descend ? (({B0,2'd0})+(NPIX-1)-i) : (({B0,2'd0})+i);
      fbw(e[18:0], pat(e[18:0]));
    end
    repeat(4000) @(posedge clk);
    errors = 0;
    for (i=0;i<NPIX/4;i=i+1) begin
      got = u_mdl.mem[B0 + i[16:0]];
      for (L=0;L<4;L++) begin
        e = ({B0,2'd0}) + i*4 + L;
        if (got[L*16 +: 16] !== pat(e[18:0])) begin
          if (errors < 12) $display("  MISMATCH beat %h lane %0d: got=%h want=%h (full beat %h)",
                                    B0+i[16:0], L, got[L*16 +:16], pat(e[18:0]), got);
          errors++;
        end
      end
    end
    $display("WIDE-ARB npix=%0d desc=%0d cbusy=%0d errors=%0d", NPIX, descend, cbusy, errors);
    $finish;
  end
  initial begin repeat(300000) @(posedge clk); $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
