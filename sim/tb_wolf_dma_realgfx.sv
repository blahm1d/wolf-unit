// tb_wolf_dma_realgfx.sv — RTL-level counterpart to sim/run_wolf_dma_realpixels.sh: the
// SAME real captured first blit (mame-gospel/trace/wolfblits.txt line 1), replayed through
// the actual wolf_dma.sv (not the Python model) with the REAL, CRC-verified umk3 gfx ROM
// (sim/build/umk3_gfx.hex) at the REAL (unfolded) source offset. Structurally identical to
// tb_wolf_dma.sv (same STIM/OUT contract) except the gfx source is the real 32MB ROM, not
// the 64KB synthetic stub -- closes the loop the Python-model-only proof left open (model
// and RTL are independently dual-transcribed + 160/160 matched, but this is the first time
// the RTL itself is run against real image data + real MAME ground truth).
//
// Run: /c/iverilog/bin/iverilog -g2012 -o tb_wolf_dma_realgfx.vvp \
//        rtl/pkg/wolf_pkg.sv rtl/wolf/wolf_dma.sv sim/tb_wolf_dma_realgfx.sv
//      /c/iverilog/bin/vvp tb_wolf_dma_realgfx.vvp +STIM=... +OUT=...

`timescale 1ns/1ps
`default_nettype none

module tb_wolf_dma_realgfx;
  import wolf_pkg::*;

  logic clk = 1'b0;
  logic rst = 1'b1;
  always #5 clk = ~clk;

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

  // ---- REAL gfx ROM (32MB, byte-per-line hex) ------------------------------------------
  localparam int GFX_SIZE = 32'h2000000;
  logic [7:0] gfx [0:GFX_SIZE-1];
  string gfx_hex_file;
  initial begin
    if (!$value$plusargs("GFX_HEX=%s", gfx_hex_file))
      gfx_hex_file = "sim/build/umk3_gfx.hex";
    $display("loading gfx: %0s", gfx_hex_file);
    $readmemh(gfx_hex_file, gfx);
  end
  wire [24:0] gfx_idx = src_addr[24:0];
  wire        gfx_in_range = (src_addr < GFX_SIZE);
  assign src_ack  = src_req;
  assign src_data = (src_req && gfx_in_range) ? gfx[gfx_idx] : 8'h00;

  // ---- framebuffer write capture (same contract as tb_wolf_dma.sv) --------------------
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
    rst <= 1'b0;
    repeat (2) @(posedge clk);

    while (!$feof(fh)) begin
      code = $fscanf(fh, " %s %h %h", tok, a_v, d_v);
      if (code == 3 && tok[7:0] == "W") dma_write(a_v[3:0], d_v[15:0]);
    end

    while (busy !== 1'b0) @(posedge clk);
    repeat (50) @(posedge clk);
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
