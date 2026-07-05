// tb_yunit_hwvram.sv — Phase 6 W1c: verify the clocked 2-port BRAM VRAM engine
// (USE_HW_VRAM) CPU field path is byte-identical to the functional vram_w/vram_r
// byte-lane semantics. Compile with +define+USE_HW_VRAM. fb_we/autoerase are held
// inert here (validated by the byte-identical frame gate); this TB isolates the
// CPU read/write byte-lane + videobank-plane + RMW-preserve behaviour.
`timescale 1ns/1ps
`default_nettype none
module tb_yunit_hwvram;
  import yunit_pkg::*;
  localparam logic [27:0] WB_CTRL = 28'(YMAP_CTRL_BASE >> 4);
  localparam int VRAMW = 32'h40000;

  logic clk=0, rst=1; always #5 clk=~clk;
  logic mem_req=0, mem_we=0; logic [31:0] mem_addr=0; logic [5:0] mem_size=0;
  logic [31:0] mem_wdata=0, mem_rdata; logic mem_ack;
  logic [15:0] dma_palette=16'h0000;

  yunit_mem u (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size),
    .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .fb_we(1'b0), .fb_addr('0), .fb_wdata('0), .dma_palette(dma_palette),
    .inputs('1), .snd_select(), .snd_trig(), .snd_reset(),
    .erase_start(1'b0), .erase_row0('0), .erase_lines('0), .erase_busy());

  // ---- independent reference model (mirrors functional vram_w/vram_r) ----------
  logic [15:0] refv [0:VRAMW-1];
  logic vb_ref = 1'b0;                 // videobank shadow (set via CTRL writes)
  logic [15:0] dp_ref = 16'h0000;      // dma_palette shadow
  initial begin for (int i=0;i<VRAMW;i++) refv[i]=16'h0000; end

  function automatic logic [7:0] rvlo(input int e);
    logic [15:0] w; w = (e>=0 && e<VRAMW) ? refv[e] : 16'h0; rvlo = w[7:0];
  endfunction
  function automatic logic [7:0] rvhi(input int e);
    logic [15:0] w; w = (e>=0 && e<VRAMW) ? refv[e] : 16'h0; rvhi = w[15:8];
  endfunction
  task automatic ref_vwrite(input int widx, input logic [3:0] boff,
                            input logic [5:0] sz, input logic [31:0] d);
    int e0,e1,e2,e3,ea;
    e0=widx<<1; e1=e0+1; e2=(widx+1)<<1; e3=e2+1; ea=(widx<<1)+boff[3];
    if (sz<=6'd8) begin
      refv[ea] = vb_ref ? {(boff[3]?dp_ref[15:8]:dp_ref[7:0]), d[7:0]} : {d[7:0], rvlo(ea)};
    end else begin
      refv[e0] = vb_ref ? {dp_ref[7:0],  d[7:0]}  : {d[7:0],  rvlo(e0)};
      refv[e1] = vb_ref ? {dp_ref[15:8], d[15:8]} : {d[15:8], rvlo(e1)};
      if (sz>6'd16) begin
        refv[e2] = vb_ref ? {dp_ref[7:0],  d[23:16]} : {d[23:16], rvlo(e2)};
        refv[e3] = vb_ref ? {dp_ref[15:8], d[31:24]} : {d[31:24], rvlo(e3)};
      end
    end
  endtask
  function automatic logic [31:0] ref_vread(input int widx, input logic [3:0] boff,
                                            input logic [5:0] sz);
    logic [15:0] vword; logic [47:0] mask; int e0,e1;
    e0=widx<<1; e1=e0+1;
    vword = vb_ref ? {rvlo(e1), rvlo(e0)} : {rvhi(e1), rvhi(e0)};
    mask = (48'd1<<sz)-48'd1;
    ref_vread = 32'((({32'h0,vword}>>boff) & mask));
  endfunction

  // ---- DUT drivers ----
  task automatic bus(input logic [31:0] addr, input logic we, input logic [5:0] sz,
                     input logic [31:0] wd);
    @(posedge clk);
    mem_addr<=addr; mem_we<=we; mem_size<=sz; mem_wdata<=wd; mem_req<=1'b1;
    @(posedge clk); mem_req<=1'b0; mem_we<=1'b0;
    while (!mem_ack) @(posedge clk);
  endtask
  task automatic set_vbank(input logic v);
    // CONTROL write (0x01F00000), bit5 = videobank; keep other CTRL bits 0.
    bus({WB_CTRL, 4'd0}, 1'b1, 6'd16, v ? 32'h0020 : 32'h0000);
    @(posedge clk); vb_ref = v;
  endtask
  task automatic set_dpal(input logic [15:0] p); dma_palette = p; dp_ref = p; endtask

  task automatic vwrite(input int widx, input logic [3:0] boff, input logic [5:0] sz, input logic [31:0] d);
    bus({(28'(widx)), boff}, 1'b1, sz, d);
    @(posedge clk); ref_vwrite(widx,boff,sz,d);
  endtask
  int errs=0, nchk=0;
  task automatic vread_chk(input int widx, input logic [3:0] boff, input logic [5:0] sz, input string nm);
    logic [31:0] got, exp;
    bus({(28'(widx)), boff}, 1'b0, sz, 32'h0);
    got = mem_rdata; exp = ref_vread(widx,boff,sz);
    @(posedge clk); nchk++;
    if (got===exp) $display("PASS %-16s vb=%0d widx=%0d boff=%0d sz=%0d = %08x", nm,vb_ref,widx,boff,sz,got);
    else begin $display("FAIL %-16s vb=%0d widx=%0d boff=%0d sz=%0d got=%08x exp=%08x", nm,vb_ref,widx,boff,sz,got,exp); errs++; end
  endtask

  initial begin
    repeat (4) @(posedge clk); rst<=1'b0; repeat (2) @(posedge clk);
    set_dpal(16'hA55A);

    // videobank=1 (pixel plane, low byte): write 2 pixels, 1 pixel, 4 pixels
    set_vbank(1'b1);
    vwrite(100, 4'd0, 6'd16, 32'h3412); vread_chk(100,4'd0,6'd16,"vb1_word");
    vwrite(102, 4'd0, 6'd8,  32'h0077); vread_chk(102,4'd0,6'd8, "vb1_pix_even");
    vwrite(102, 4'd8, 6'd8,  32'h0099); vread_chk(102,4'd8,6'd8, "vb1_pix_odd");
    vread_chk(102,4'd0,6'd16,"vb1_pixpair");                 // both pixels present
    vwrite(104, 4'd0, 6'd32, 32'hDDCCBBAA); vread_chk(104,4'd0,6'd32,"vb1_4pix");

    // videobank=0 (palette-base plane, high byte) + RMW preserve of the low byte
    set_vbank(1'b0);
    vwrite(200, 4'd0, 6'd16, 32'hF00D); vread_chk(200,4'd0,6'd16,"vb0_word");
    // now flip to vb1 and write the low plane at the same entries; vb0 high must survive
    set_vbank(1'b1);
    vwrite(200, 4'd0, 6'd16, 32'h1234);
    set_vbank(1'b0);
    vread_chk(200,4'd0,6'd16,"vb0_after_vb1");               // high plane intact (RMW)
    set_vbank(1'b1);
    vread_chk(200,4'd0,6'd16,"vb1_after");

    // single pixel RMW under vb0 (writes high byte, preserves low)
    set_vbank(1'b0);
    vwrite(210, 4'd0, 6'd8, 32'h00E1); vread_chk(210,4'd0,6'd8,"vb0_pix_rmw");

    if (errs==0) $display("== tb_yunit_hwvram PASS (clocked VRAM engine == byte-lane contract, %0d reads)", nchk);
    else         $display("== tb_yunit_hwvram FAIL (%0d/%0d errors)", errs, nchk);
    $finish;
  end
  initial begin #2000000; $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
