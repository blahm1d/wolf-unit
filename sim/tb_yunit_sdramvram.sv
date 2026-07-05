// tb_yunit_sdramvram.sv — Phase 6 W1f: verify yunit_mem's CPU VRAM field access through
// the SDRAM engine (USE_SDRAM_VRAM -> vram_sdram_top) is byte-identical to the byte-lane
// contract. Compile with +define+USE_SDRAM_VRAM (+ optional +define+VLAT=<n>).
`timescale 1ns/1ps
`default_nettype none
`ifndef VLAT
 `define VLAT 4
`endif
module tb_yunit_sdramvram;
  import yunit_pkg::*;
  localparam int LAT = `VLAT, VRAMW = 32'h40000;
  localparam logic [27:0] WB_CTRL = 28'(YMAP_CTRL_BASE >> 4);

  logic clk=0, rst=1; always #5 clk=~clk;
  logic mem_req=0, mem_we=0; logic [31:0] mem_addr=0; logic [5:0] mem_size=0;
  logic [31:0] mem_wdata=0, mem_rdata; logic mem_ack;
  logic [15:0] dma_palette=16'h0000;
  // SDRAM VRAM channel + scanout
  logic        fb_ack, scan_ack; logic [15:0] scan_data;
  logic [24:0] vsd_addr; logic [15:0] vsd_din, vsd_dout; logic [1:0] vsd_be; logic vsd_rd, vsd_wr, vsd_ack;

  yunit_mem u (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size),
    .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .fb_we(1'b0), .fb_addr('0), .fb_wdata('0), .dma_palette(dma_palette),
    .inputs('1), .snd_select(), .snd_trig(), .snd_reset(),
    .erase_start(1'b0), .erase_row0('0), .erase_lines('0), .erase_busy(),
    .fb_ack(fb_ack),
    .scan_req(1'b0), .scan_addr('0), .scan_data(scan_data), .scan_ack(scan_ack),
    .vsd_addr(vsd_addr), .vsd_din(vsd_din), .vsd_be(vsd_be), .vsd_rd(vsd_rd), .vsd_wr(vsd_wr),
    .vsd_dout(vsd_dout), .vsd_ack(vsd_ack));

  sdram_model #(.AW(19), .LATENCY(LAT)) mem (
    .clk(clk), .rst(rst), .addr(vsd_addr[18:0]), .din(vsd_din), .be(vsd_be),
    .rd(vsd_rd), .wr(vsd_wr), .dout(vsd_dout), .ack(vsd_ack));

  // ---- independent byte-lane reference ----
  logic [15:0] refv [0:VRAMW-1]; logic vb_ref=0; logic [15:0] dp_ref=0;
  initial begin for (int i=0;i<VRAMW;i++) refv[i]=16'h0000; end
  function automatic logic [7:0] rvlo(input int e); logic [15:0] w; w=(e>=0&&e<VRAMW)?refv[e]:16'h0; rvlo=w[7:0]; endfunction
  function automatic logic [7:0] rvhi(input int e); logic [15:0] w; w=(e>=0&&e<VRAMW)?refv[e]:16'h0; rvhi=w[15:8]; endfunction
  task automatic ref_vwrite(input int wi, input logic [3:0] bo, input logic [5:0] szz, input logic [31:0] d);
    int e0,e1,e2,e3,ea; e0=wi<<1;e1=e0+1;e2=(wi+1)<<1;e3=e2+1;ea=(wi<<1)+bo[3];
    if (szz<=6'd8) refv[ea]=vb_ref?{(bo[3]?dp_ref[15:8]:dp_ref[7:0]),d[7:0]}:{d[7:0],rvlo(ea)};
    else begin
      refv[e0]=vb_ref?{dp_ref[7:0],d[7:0]}:{d[7:0],rvlo(e0)};
      refv[e1]=vb_ref?{dp_ref[15:8],d[15:8]}:{d[15:8],rvlo(e1)};
      if (szz>6'd16) begin refv[e2]=vb_ref?{dp_ref[7:0],d[23:16]}:{d[23:16],rvlo(e2)}; refv[e3]=vb_ref?{dp_ref[15:8],d[31:24]}:{d[31:24],rvlo(e3)}; end
    end
  endtask
  function automatic logic [31:0] ref_vread(input int wi, input logic [3:0] bo, input logic [5:0] szz);
    logic [15:0] vw; logic [47:0] mask; int e0,e1; e0=wi<<1;e1=e0+1;
    vw=vb_ref?{rvlo(e1),rvlo(e0)}:{rvhi(e1),rvhi(e0)}; mask=(48'd1<<szz)-48'd1; ref_vread=32'((({32'h0,vw}>>bo)&mask));
  endfunction

  task automatic bus(input logic [31:0] addr, input logic we, input logic [5:0] sz, input logic [31:0] wd);
    @(posedge clk); mem_addr<=addr; mem_we<=we; mem_size<=sz; mem_wdata<=wd; mem_req<=1'b1;
    @(posedge clk); mem_req<=1'b0; mem_we<=1'b0; while(!mem_ack) @(posedge clk);
  endtask
  task automatic set_vbank(input logic v);
    bus({WB_CTRL,4'd0}, 1'b1, 6'd16, v?32'h0020:32'h0000); @(posedge clk); vb_ref=v;
  endtask
  task automatic set_dpal(input logic [15:0] p); dma_palette=p; dp_ref=p; endtask
  task automatic vwrite(input int wi, input logic [3:0] bo, input logic [5:0] szz, input logic [31:0] d);
    bus({28'(wi),bo}, 1'b1, szz, d); @(posedge clk); ref_vwrite(wi,bo,szz,d);
  endtask
  int errs=0, nchk=0;
  task automatic vread_chk(input int wi, input logic [3:0] bo, input logic [5:0] szz, input string nm);
    logic [31:0] got, exp; bus({28'(wi),bo}, 1'b0, szz, 32'h0); got=mem_rdata; exp=ref_vread(wi,bo,szz); @(posedge clk); nchk++;
    if (got===exp) $display("PASS %-14s = %08x", nm, got);
    else begin $display("FAIL %-14s got=%08x exp=%08x (vb=%0d wi=%0d bo=%0d sz=%0d)", nm,got,exp,vb_ref,wi,bo,szz); errs++; end
  endtask

  initial begin
    repeat(4) @(posedge clk); rst<=0; repeat(2) @(posedge clk);
    set_dpal(16'hA55A);
    set_vbank(1'b1);
    vwrite(100,4'd0,6'd16,32'h3412); vread_chk(100,4'd0,6'd16,"vb1_word");
    vwrite(102,4'd0,6'd8, 32'h0077); vread_chk(102,4'd0,6'd8, "vb1_pix_even");
    vwrite(102,4'd8,6'd8, 32'h0099); vread_chk(102,4'd8,6'd8, "vb1_pix_odd");
    vread_chk(102,4'd0,6'd16,"vb1_pixpair");
    vwrite(104,4'd0,6'd32,32'hDDCCBBAA); vread_chk(104,4'd0,6'd32,"vb1_4pix");
    set_vbank(1'b0);
    vwrite(200,4'd0,6'd16,32'hF00D); vread_chk(200,4'd0,6'd16,"vb0_word");
    set_vbank(1'b1); vwrite(200,4'd0,6'd16,32'h1234);
    set_vbank(1'b0); vread_chk(200,4'd0,6'd16,"vb0_after_vb1");
    set_vbank(1'b1); vread_chk(200,4'd0,6'd16,"vb1_after");
    set_vbank(1'b0); vwrite(210,4'd0,6'd8,32'h00E1); vread_chk(210,4'd0,6'd8,"vb0_pix_rmw");
    if (errs==0) $display("== tb_yunit_sdramvram PASS (LATENCY=%0d, %0d reads)", LAT, nchk);
    else         $display("== tb_yunit_sdramvram FAIL (LATENCY=%0d, %0d/%0d)", LAT, errs, nchk);
    $finish;
  end
  initial begin #2000000; $display("TIMEOUT (LAT=%0d)", LAT); $finish; end
endmodule
`default_nettype wire
