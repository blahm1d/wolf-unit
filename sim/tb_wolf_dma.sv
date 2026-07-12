// tb_wolf_dma.sv — stim-driven TB for the Wolf-unit scaling blitter.
//
// Contract (pinned, shared with the sibling golden model):
//   +STIM=<file>  : lines 'W <offset_hex> <data_hex>' — CPU dma_w writes,
//                   offset 0..15, applied strictly in order; before EACH
//                   write we wait until busy==0.
//   +OUT=<file>   : one line per framebuffer word WRITE, in exact write
//                   order: uppercase hex "%05X %04X" = (sy*512+sx) and data.
//                   LF line endings. Completion side effects (bit15/IRQ) are
//                   NOT part of the stream.
//   gfx stub      : GFX_SIZE=65536 bytes; gfx[i]=(i*7+3)&0xff; any byte index
//                   outside [0,GFX_SIZE) reads 0x00. 1-cycle (combinational)
//                   ack. fb_ack tied 1.
//
// Run: /c/iverilog/bin/iverilog -g2012 -o tb_wolf_dma.vvp \
//        rtl/pkg/wolf_pkg.sv rtl/wolf/wolf_dma.sv sim/tb_wolf_dma.sv
//      /c/iverilog/bin/vvp tb_wolf_dma.vvp +STIM=... +OUT=...

`timescale 1ns/1ps
`default_nettype none

module tb_wolf_dma;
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
  assign fb_ack = 1'b1;            // contract: BRAM-style always-accept

  logic        busy, blit_irq;
  logic [15:0] dma_palette;

  wolf_dma dut (
    .clk(clk), .rst(rst),
    .reg_we(reg_we), .reg_addr(reg_addr), .reg_wdata(reg_wdata), .reg_rdata(reg_rdata),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack),
    .wr_busy(1'b0), .busy(busy), .blit_irq(blit_irq), .dma_palette(dma_palette)
  );

  // ---- gfx source stub (pinned contract) ----------------------------------
  localparam int GFX_SIZE = 65536;
  logic [7:0] gfx [0:GFX_SIZE-1];
  initial begin
    for (int gi = 0; gi < GFX_SIZE; gi++) gfx[gi] = 8'((gi*7 + 3) & 32'hff);
  end
  // trivially simple 1-cycle ack: combinational lookup, OOB reads 0x00
  wire [15:0] gfx_idx = src_addr[15:0];   // hoisted (Icarus: no constant
                                          // part-selects inside always_*)
  wire        gfx_in_range = (src_addr < GFX_SIZE);
  assign src_ack  = src_req;
  assign src_data = (src_req && gfx_in_range) ? gfx[gfx_idx] : 8'h00;

  // ---- framebuffer write capture ------------------------------------------
  // Contract format: uppercase "%05X %04X". Icarus prints %X lowercase
  // (output case is tool-defined), so format nibbles explicitly.
  function automatic [7:0] hexdig(input [3:0] n);
    if (n < 4'd10) hexdig = 8'h30 + {4'd0, n};        // '0'..'9'
    else           hexdig = 8'h41 + {4'd0, n} - 8'd10; // 'A'..'F'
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

  // ---- stim driver ----------------------------------------------------------
  string stim_file, out_file;
  integer fh, code;
  reg [8*16-1:0] tok;
  reg [31:0] a_v, d_v;

  task automatic dma_write(input [3:0] aw, input [15:0] dw);
    begin
      while (busy !== 1'b0) @(posedge clk);   // contract: wait busy==0 first
      reg_we    <= 1'b1;
      reg_addr  <= aw;
      reg_wdata <= dw;
      @(posedge clk);
      reg_we    <= 1'b0;
      @(posedge clk);                          // let busy rise before next poll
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
    fo = $fopen(out_file, "wb");  // binary: keep LF on Windows (contract = LF)
    if (fo == 0) begin $display("FATAL: cannot open out %0s", out_file); $finish; end

    repeat (5) @(posedge clk);
    rst <= 1'b0;
    repeat (2) @(posedge clk);

    while (!$feof(fh)) begin
      code = $fscanf(fh, " %s %h %h", tok, a_v, d_v);
      if (code == 3 && tok[7:0] == "W") dma_write(a_v[3:0], d_v[15:0]);
    end

    // drain: wait for the last blit to finish, plus margin
    while (busy !== 1'b0) @(posedge clk);
    repeat (50) @(posedge clk);
    $fclose(fo);
    fo = 0;
    $fclose(fh);
    $display("TB DONE: busy=%b blit_irq=%b", busy, blit_irq);
    $finish;
  end

  // watchdog
  initial begin
    #100_000_000;
    $display("TB TIMEOUT (watchdog)");
    $finish;
  end

endmodule

`default_nettype wire
