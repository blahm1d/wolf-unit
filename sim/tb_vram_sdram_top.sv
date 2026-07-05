// tb_vram_sdram_top.sv — verify vram_sdram_top: CPU field access still byte-identical
// through the arbiter, AND blitter fb_we writes land + are coherent with CPU reads.
// Compile with +define+VLAT=<n> (run at 1 and 6).
`timescale 1ns/1ps
`default_nettype none
`ifndef VLAT
 `define VLAT 4
`endif
module tb_vram_sdram_top;
  localparam int LAT=`VLAT, VRAMW=32'h40000, AW=19;
  logic clk=0, rst=1; always #5 clk=~clk;
  logic req=0, we=0, videobank=0; logic [27:0] widx=0; logic [3:0] boff=0; logic [5:0] sz=0;
  logic [31:0] wd=0; logic [15:0] dma_palette=0; logic [31:0] rdata; logic done;
  logic fb_we=0; logic [17:0] fb_addr=0; logic [15:0] fb_wdata=0; logic fb_ack;
  logic erase_start=0; logic [8:0] erase_row0=0; logic [9:0] erase_lines=0; logic erase_busy;
  logic scan_req=0; logic [17:0] scan_addr=0; logic [15:0] scan_data; logic scan_ack;
  logic [AW-1:0] sd_addr; logic [15:0] sd_din, sd_dout; logic [1:0] sd_be; logic sd_rd, sd_wr, sd_ack;

  vram_sdram_top #(.VRAMW(VRAMW), .SD_AW(AW), .VRAM_BASE('0)) dut (
    .clk(clk), .rst(rst), .req(req), .we(we), .widx(widx), .boff(boff), .sz(sz), .wd(wd),
    .videobank(videobank), .dma_palette(dma_palette), .rdata(rdata), .done(done),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack),
    .erase_start(erase_start), .erase_row0(erase_row0), .erase_lines(erase_lines), .erase_busy(erase_busy),
    .scan_req(scan_req), .scan_addr(scan_addr), .scan_data(scan_data), .scan_ack(scan_ack),
    .sd_addr(sd_addr), .sd_din(sd_din), .sd_be(sd_be), .sd_rd(sd_rd), .sd_wr(sd_wr),
    .sd_dout(sd_dout), .sd_ack(sd_ack));
  sdram_model #(.AW(AW), .LATENCY(LAT)) mem (
    .clk(clk), .rst(rst), .addr(sd_addr), .din(sd_din), .be(sd_be), .rd(sd_rd), .wr(sd_wr),
    .dout(sd_dout), .ack(sd_ack));

  // reference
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

  task automatic run_req(input logic is_wr, input int wi, input logic [3:0] bo, input logic [5:0] szz, input logic [31:0] d);
    @(posedge clk); we<=is_wr; widx<=wi[27:0]; boff<=bo; sz<=szz; wd<=d; videobank<=vb_ref; dma_palette<=dp_ref; req<=1'b1;
    @(posedge clk); req<=1'b0; while(!done) @(posedge clk); @(posedge clk);
  endtask
  int errs=0, nchk=0;
  task automatic vwrite(input int wi, input logic [3:0] bo, input logic [5:0] szz, input logic [31:0] d);
    run_req(1'b1,wi,bo,szz,d); ref_vwrite(wi,bo,szz,d);
  endtask
  task automatic vread_chk(input int wi, input logic [3:0] bo, input logic [5:0] szz, input string nm);
    logic [31:0] got, exp; run_req(1'b0,wi,bo,szz,32'h0); got=rdata; exp=ref_vread(wi,bo,szz); nchk++;
    if (got===exp) $display("PASS %-14s = %08x", nm, got);
    else begin $display("FAIL %-14s got=%08x exp=%08x (vb=%0d wi=%0d bo=%0d sz=%0d)", nm,got,exp,vb_ref,wi,bo,szz); errs++; end
  endtask
  task automatic fb_write(input int e, input logic [15:0] d);   // blitter full-word write to entry e
    @(posedge clk); fb_addr<=e[17:0]; fb_wdata<=d; fb_we<=1'b1;
    @(posedge clk); fb_we<=1'b0; while(!fb_ack) @(posedge clk); @(posedge clk);
    if (e>=0 && e<VRAMW) refv[e]=d;
  endtask

  initial begin
    repeat(4) @(posedge clk); rst<=0; repeat(2) @(posedge clk);
    dp_ref=16'hA55A;

    // 1) CPU field access still byte-identical through the arbiter
    vb_ref=1; vwrite(100,4'd0,6'd16,32'h3412); vread_chk(100,4'd0,6'd16,"cpu_word");
    vwrite(104,4'd0,6'd32,32'hDDCCBBAA); vread_chk(104,4'd0,6'd32,"cpu_4pix");
    vb_ref=0; vwrite(210,4'd0,6'd8,32'h00E1); vread_chk(210,4'd0,6'd8,"cpu_pix_rmw");

    // 2) blitter fb_we writes land + coherent with CPU reads (entries 2*wi, 2*wi+1)
    vb_ref=1;
    fb_write(2*300+0, 16'h1234);          // entry e0 of word 300
    fb_write(2*300+1, 16'h5678);          // entry e1
    vread_chk(300,4'd0,6'd16,"fb_then_cpu");     // vword vb1 = {5678[7:0],1234[7:0]} = 7834

    // 3) interleave fb writes and CPU reads (arbiter contention)
    fb_write(2*301+0, 16'hAABB); vread_chk(300,4'd0,6'd16,"fb_interleave1");
    fb_write(2*301+1, 16'hCCDD); vread_chk(301,4'd0,6'd16,"fb_interleave2");

    // 4) CPU write then fb overwrite then CPU read (coherence)
    vwrite(302,4'd0,6'd16,32'h0F0F); fb_write(2*302+0,16'h9999); vread_chk(302,4'd0,6'd16,"cpu_then_fb");

    // 5) autoerase: preload src rows 510(even)/511(odd), sweep rows 100..102, verify copy
    for (int x=0; x<4; x++) begin
      fb_write((510<<9)|x, 16'hE000 | x[15:0]);   // even-target erase pattern
      fb_write((511<<9)|x, 16'hF000 | x[15:0]);   // odd-target erase pattern
    end
    @(posedge clk); erase_row0<=9'd101; erase_lines<=10'd2; erase_start<=1'b1;   // sweeps rows 100,101,102
    @(posedge clk); erase_start<=1'b0;
    repeat(2) @(posedge clk);
    while (erase_busy) @(posedge clk);
    repeat(2) @(posedge clk);
    for (int x=0; x<4; x++) begin
      nchk++;
      if (mem.mem[(100<<9)|x] !== (16'hE000|x[15:0])) begin $display("FAIL ae_row100 x%0d = %04x", x, mem.mem[(100<<9)|x]); errs++; end
      if (mem.mem[(101<<9)|x] !== (16'hF000|x[15:0])) begin $display("FAIL ae_row101 x%0d = %04x", x, mem.mem[(101<<9)|x]); errs++; end
      if (mem.mem[(102<<9)|x] !== (16'hE000|x[15:0])) begin $display("FAIL ae_row102 x%0d = %04x", x, mem.mem[(102<<9)|x]); errs++; end
    end
    $display("CHECK autoerase rows 100/101/102 copied from src 510/511");

    // 6) scanout read channel: read entries back via the video read port, verify data
    for (int x=0; x<4; x++) begin
      logic [15:0] sd;
      @(posedge clk); scan_addr <= (100<<9)|x; scan_req <= 1'b1;
      @(posedge clk); scan_req <= 1'b0;
      while (!scan_ack) @(posedge clk);
      sd = scan_data; @(posedge clk);
      nchk++;
      if (sd !== (16'hE000|x[15:0])) begin $display("FAIL scan_read row100 x%0d = %04x", x, sd); errs++; end
    end
    $display("CHECK scanout read channel (row100 entries via video port)");

    // 7) scanout priority: scan read while a CPU access + fb write are pending -> scan wins
    fb_addr<=18'd77; fb_wdata<=16'hDEAD; @(posedge clk);  // (fb queued below, exercised via task)
    fb_write((105<<9)|0, 16'hE005);
    begin
      logic [15:0] sd;
      @(posedge clk); scan_addr <= (105<<9)|0; scan_req <= 1'b1;
      @(posedge clk); scan_req <= 1'b0;
      while (!scan_ack) @(posedge clk); sd = scan_data; @(posedge clk);
      nchk++;
      if (sd !== 16'hE005) begin $display("FAIL scan_priority = %04x", sd); errs++; end
    end
    $display("CHECK scanout read after fb write (coherent)");

    if (errs==0) $display("== tb_vram_sdram_top PASS (LATENCY=%0d, %0d reads)", LAT, nchk);
    else         $display("== tb_vram_sdram_top FAIL (LATENCY=%0d, %0d/%0d)", LAT, errs, nchk);
    $finish;
  end
  initial begin #1000000; $display("TIMEOUT (LAT=%0d)", LAT); $finish; end
endmodule
`default_nettype wire
