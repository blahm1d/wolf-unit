// tb_vram_sdram.sv — Phase 6 W1f: verify vram_sdram (CPU VRAM field access over a single
// SDRAM channel) is byte-identical to the byte-lane contract, AND latency-tolerant.
// Compile with +define+VLAT=<n> to set the SDRAM model latency (run at 1 and 6).
`timescale 1ns/1ps
`default_nettype none
`ifndef VLAT
 `define VLAT 4
`endif
module tb_vram_sdram;
  localparam int LAT   = `VLAT;
  localparam int VRAMW = 32'h40000;
  localparam int AW    = 19;

  logic clk=0, rst=1; always #5 clk=~clk;
  // engine <-> request
  logic req=0, we=0, videobank=0; logic [27:0] widx=0; logic [3:0] boff=0; logic [5:0] sz=0;
  logic [31:0] wd=0; logic [15:0] dma_palette=0; logic [31:0] rdata; logic done;
  // engine <-> SDRAM
  logic [AW-1:0] sd_addr; logic [15:0] sd_din, sd_dout; logic [1:0] sd_be; logic sd_rd, sd_wr, sd_ack;

  vram_sdram #(.VRAMW(VRAMW), .SD_AW(AW), .VRAM_BASE('0)) dut (
    .clk(clk), .rst(rst), .req(req), .we(we), .widx(widx), .boff(boff), .sz(sz),
    .wd(wd), .videobank(videobank), .dma_palette(dma_palette), .rdata(rdata), .done(done),
    .sd_addr(sd_addr), .sd_din(sd_din), .sd_be(sd_be), .sd_rd(sd_rd), .sd_wr(sd_wr),
    .sd_dout(sd_dout), .sd_ack(sd_ack));

  sdram_model #(.AW(AW), .LATENCY(LAT)) mem (
    .clk(clk), .rst(rst), .addr(sd_addr), .din(sd_din), .be(sd_be), .rd(sd_rd), .wr(sd_wr),
    .dout(sd_dout), .ack(sd_ack));

  // ---- independent byte-lane reference (mirrors functional vram_w/vram_r) ----
  logic [15:0] refv [0:VRAMW-1];
  logic vb_ref=0; logic [15:0] dp_ref=0;
  initial begin for (int i=0;i<VRAMW;i++) refv[i]=16'h0000; end
  function automatic logic [7:0] rvlo(input int e); logic [15:0] w; w=(e>=0&&e<VRAMW)?refv[e]:16'h0; rvlo=w[7:0]; endfunction
  function automatic logic [7:0] rvhi(input int e); logic [15:0] w; w=(e>=0&&e<VRAMW)?refv[e]:16'h0; rvhi=w[15:8]; endfunction
  task automatic ref_vwrite(input int wi, input logic [3:0] bo, input logic [5:0] szz, input logic [31:0] d);
    int e0,e1,e2,e3,ea; e0=wi<<1; e1=e0+1; e2=(wi+1)<<1; e3=e2+1; ea=(wi<<1)+bo[3];
    if (szz<=6'd8) refv[ea] = vb_ref ? {(bo[3]?dp_ref[15:8]:dp_ref[7:0]), d[7:0]} : {d[7:0], rvlo(ea)};
    else begin
      refv[e0]=vb_ref?{dp_ref[7:0],d[7:0]}:{d[7:0],rvlo(e0)};
      refv[e1]=vb_ref?{dp_ref[15:8],d[15:8]}:{d[15:8],rvlo(e1)};
      if (szz>6'd16) begin
        refv[e2]=vb_ref?{dp_ref[7:0],d[23:16]}:{d[23:16],rvlo(e2)};
        refv[e3]=vb_ref?{dp_ref[15:8],d[31:24]}:{d[31:24],rvlo(e3)};
      end
    end
  endtask
  function automatic logic [31:0] ref_vread(input int wi, input logic [3:0] bo, input logic [5:0] szz);
    logic [15:0] vw; logic [47:0] mask; int e0,e1; e0=wi<<1; e1=e0+1;
    vw = vb_ref ? {rvlo(e1),rvlo(e0)} : {rvhi(e1),rvhi(e0)};
    mask=(48'd1<<szz)-48'd1; ref_vread=32'((({32'h0,vw}>>bo)&mask));
  endfunction

  // ---- drivers ----
  task automatic run_req(input logic is_wr, input int wi, input logic [3:0] bo, input logic [5:0] szz, input logic [31:0] d);
    @(posedge clk); we<=is_wr; widx<=wi[27:0]; boff<=bo; sz<=szz; wd<=d; videobank<=vb_ref; dma_palette<=dp_ref; req<=1'b1;
    @(posedge clk); req<=1'b0;
    while (!done) @(posedge clk);
    @(posedge clk);
  endtask
  int errs=0, nchk=0;
  task automatic vwrite(input int wi, input logic [3:0] bo, input logic [5:0] szz, input logic [31:0] d);
    run_req(1'b1, wi, bo, szz, d); ref_vwrite(wi,bo,szz,d);
  endtask
  task automatic vread_chk(input int wi, input logic [3:0] bo, input logic [5:0] szz, input string nm);
    logic [31:0] got, exp;
    run_req(1'b0, wi, bo, szz, 32'h0); got=rdata; exp=ref_vread(wi,bo,szz);
    nchk++;
    if (got===exp) $display("PASS %-14s vb=%0d wi=%0d bo=%0d sz=%0d = %08x", nm,vb_ref,wi,bo,szz,got);
    else begin $display("FAIL %-14s vb=%0d wi=%0d bo=%0d sz=%0d got=%08x exp=%08x", nm,vb_ref,wi,bo,szz,got,exp); errs++; end
  endtask

  initial begin
    repeat(4) @(posedge clk); rst<=0; repeat(2) @(posedge clk);
    dp_ref=16'hA55A;

    vb_ref=1'b1;
    vwrite(100,4'd0,6'd16,32'h3412); vread_chk(100,4'd0,6'd16,"vb1_word");
    vwrite(102,4'd0,6'd8, 32'h0077); vread_chk(102,4'd0,6'd8, "vb1_pix_even");
    vwrite(102,4'd8,6'd8, 32'h0099); vread_chk(102,4'd8,6'd8, "vb1_pix_odd");
    vread_chk(102,4'd0,6'd16,"vb1_pixpair");
    vwrite(104,4'd0,6'd32,32'hDDCCBBAA); vread_chk(104,4'd0,6'd32,"vb1_4pix");

    vb_ref=1'b0;
    vwrite(200,4'd0,6'd16,32'hF00D); vread_chk(200,4'd0,6'd16,"vb0_word");
    vb_ref=1'b1; vwrite(200,4'd0,6'd16,32'h1234);
    vb_ref=1'b0; vread_chk(200,4'd0,6'd16,"vb0_after_vb1");
    vb_ref=1'b1; vread_chk(200,4'd0,6'd16,"vb1_after");
    vb_ref=1'b0; vwrite(210,4'd0,6'd8,32'h00E1); vread_chk(210,4'd0,6'd8,"vb0_pix_rmw");
    vwrite(210,4'd8,6'd8,32'h00D2); vread_chk(210,4'd8,6'd8,"vb0_pix_odd_rmw");

    if (errs==0) $display("== tb_vram_sdram PASS (LATENCY=%0d, %0d reads)", LAT, nchk);
    else         $display("== tb_vram_sdram FAIL (LATENCY=%0d, %0d/%0d errors)", LAT, errs, nchk);
    $finish;
  end
  initial begin #500000; $display("TIMEOUT (LATENCY=%0d)", LAT); $finish; end
endmodule
`default_nettype wire
