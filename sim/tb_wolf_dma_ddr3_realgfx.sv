// tb_wolf_dma_ddr3_realgfx.sv — full-loop proof of the DDR3 gfx path: wolf_dma ->
// wolf_gfx_ddr_top -> ddr3_avalon_model (the SAME faithful, posted-write/burst-hardened
// oracle already cab-confirmed on the VRAM path), preloaded with the REAL 32MB umk3 gfx
// ROM, replaying the SAME real captured first blit as tb_wolf_dma_realgfx.sv (the direct
// gfx[]-stub version) and tb wolf_dma_model.py. If this matches MAME ground truth too, the
// hardware gfx-read path (agent + top wrapper) is proven, not just the blitter's own logic.
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_dma_ddr3_realgfx;
  import wolf_pkg::*;
  localparam [28:0] GFX_DDR_BASE = 29'h6800000;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic rst = 1'b1;
  logic sdram_por = 1'b1;

  logic        reg_we = 1'b0;
  logic [3:0]  reg_addr = '0;
  logic [15:0] reg_wdata = '0;
  logic [15:0] reg_rdata;

  logic        src_req;
  logic [31:0] src_addr;
  logic [7:0]  src_data;
  logic        src_ack;

  logic        fb_we;
  logic [FB_ADDR_W-1:0] fb_addr;
  logic [15:0] fb_wdata;
  logic        fb_ack;
  assign fb_ack = 1'b1;

  logic        busy, blit_irq;
  logic [15:0] dma_palette;

  wolf_dma dut (
    .clk(clk), .rst(rst),
    .reg_we(reg_we), .reg_addr(reg_addr), .reg_wdata(reg_wdata), .reg_rdata(reg_rdata),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack),
    .wr_busy(1'b0), .busy(busy), .blit_irq(blit_irq), .dma_palette(dma_palette)
  );

  wire [28:0] ddram_addr; wire [7:0] ddram_burstcnt; wire ddram_rd, ddram_we;
  wire [63:0] ddram_din; wire [7:0] ddram_be; wire ddram_busy;
  wire [63:0] ddram_dout; wire ddram_dout_ready;

  // cg (CPU gfx-window) + dl (download write) paths are idle here: the ROM is preloaded
  // straight into the DDR3 model below, so there are no dl pushes (and thus no tail-flush
  // settle needed beyond the existing pre-blit settle before rst drops). dbg_* left open.
  wire [7:0] cg_data_nc; wire cg_ack_nc; wire dl_ack_nc;
  wolf_gfx_ddr_top #(.GFX_DDR_BASE(GFX_DDR_BASE)) u_gfxddr (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .cg_req(1'b0), .cg_addr(26'd0), .cg_data(cg_data_nc), .cg_ack(cg_ack_nc),
    .dl_wr(1'b0), .dl_addr(25'd0), .dl_data(8'd0), .dl_ack(dl_ack_nc),
    .dbg_wbeats(), .dbg_srd(), .dbg_cgrd(),
    .ddram_addr(ddram_addr), .ddram_burstcnt(ddram_burstcnt),
    .ddram_rd(ddram_rd), .ddram_we(ddram_we), .ddram_din(ddram_din), .ddram_be(ddram_be),
    .ddram_busy(ddram_busy), .ddram_dout(ddram_dout), .ddram_dout_ready(ddram_dout_ready));

  // 32MB gfx / 8 bytes-per-beat = 4M beats = 2^22
  ddr3_avalon_model #(.BASE(GFX_DDR_BASE), .SW(22)) u_ddrm (
    .clk(clk), .rst(sdram_por), .addr(ddram_addr), .burstcnt(ddram_burstcnt),
    .rd(ddram_rd), .we(ddram_we), .din(ddram_din), .be(ddram_be),
    .busy(ddram_busy), .dout(ddram_dout), .dout_ready(ddram_dout_ready),
    .cfg_busy(8'd2), .cfg_rlat(8'd3), .cfg_maxburst(8'd0), .cfg_gapevery(8'd0),
    .cfg_ignore_be(1'b0), .cfg_write_lat(8'd0), .err_count());

  // ---- preload the real gfx ROM into the DDR3 model, 8 bytes/beat --------------------
  localparam int NBYTES = 32'h2000000;
  logic [7:0] gfx_bytes [0:NBYTES-1];
  string gfx_hex_file;
  initial begin
    if (!$value$plusargs("GFX_HEX=%s", gfx_hex_file))
      gfx_hex_file = "sim/build/umk3_gfx.hex";
    $display("loading gfx: %0s", gfx_hex_file);
    $readmemh(gfx_hex_file, gfx_bytes);
  end
  integer bi;
  initial begin
    #1;  // after $readmemh above
    for (bi = 0; bi < NBYTES; bi = bi + 8) begin
      u_ddrm.mem[bi>>3] = {gfx_bytes[bi+7], gfx_bytes[bi+6], gfx_bytes[bi+5], gfx_bytes[bi+4],
                           gfx_bytes[bi+3], gfx_bytes[bi+2], gfx_bytes[bi+1], gfx_bytes[bi]};
    end
    $display("preload done: %0d beats", NBYTES/8);
  end

  // ---- framebuffer write capture (same contract) --------------------------------------
  function automatic [7:0] hexdig(input [3:0] n);
    if (n < 4'd10) hexdig = 8'h30 + {4'd0, n};
    else           hexdig = 8'h41 + {4'd0, n} - 8'd10;
  endfunction
  integer fo = 0;
  logic [31:0] cap_a;
  logic [15:0] cap_d;
  always @(posedge clk) begin
    if (!rst && fb_we && fb_ack && fo != 0) begin
      cap_a = {{(32-FB_ADDR_W){1'b0}}, fb_addr};
      cap_d = fb_wdata;
      $fwrite(fo, "%c%c%c%c%c %c%c%c%c\n",
              hexdig(cap_a[19:16]), hexdig(cap_a[15:12]), hexdig(cap_a[11:8]),
              hexdig(cap_a[7:4]),   hexdig(cap_a[3:0]),
              hexdig(cap_d[15:12]), hexdig(cap_d[11:8]),
              hexdig(cap_d[7:4]),   hexdig(cap_d[3:0]));
    end
  end

  string stim_file, out_file;
  integer fh, code;
  reg [8*16-1:0] tok;
  reg [31:0] a_v, d_v;

  task automatic dma_write(input [3:0] aw, input [15:0] dw);
    begin
      while (busy !== 1'b0) @(posedge clk);
      reg_we    <= 1'b1;
      reg_addr  <= aw;
      reg_wdata <= dw;
      @(posedge clk);
      reg_we    <= 1'b0;
      @(posedge clk);
    end
  endtask

  initial begin
    if (!$value$plusargs("STIM=%s", stim_file)) begin
      $display("FATAL: +STIM=<file> required"); $finish;
    end
    if (!$value$plusargs("OUT=%s", out_file)) begin
      $display("FATAL: +OUT=<file> required"); $finish;
    end
    fh = $fopen(stim_file, "r");
    if (fh == 0) begin $display("FATAL: cannot open stim %0s", stim_file); $finish; end
    fo = $fopen(out_file, "wb");
    if (fo == 0) begin $display("FATAL: cannot open out %0s", out_file); $finish; end

    repeat (5) @(posedge clk);
    sdram_por <= 1'b0;
    repeat (20000) @(posedge clk);   // DDR3 model power-up-ish settle margin
    rst <= 1'b0;
    repeat (2) @(posedge clk);

    while (!$feof(fh)) begin
      code = $fscanf(fh, " %s %h %h", tok, a_v, d_v);
      if (code == 3 && tok[7:0] == "W") dma_write(a_v[3:0], d_v[15:0]);
    end

    while (busy !== 1'b0) @(posedge clk);
    repeat (200) @(posedge clk);
    $fclose(fo);
    fo = 0;
    $fclose(fh);
    $display("TB DONE: busy=%b blit_irq=%b", busy, blit_irq);
    $finish;
  end

  initial begin
    #200_000_000;
    $display("TB TIMEOUT (watchdog)");
    $finish;
  end

endmodule
`default_nettype wire
