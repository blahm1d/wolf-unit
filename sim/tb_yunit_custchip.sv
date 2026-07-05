// tb_yunit_custchip.sv — diagnose the custom-chip self-test (FFF4E570) against
// MAME. Runs the fast-forwarded boot (POST skipped) with the REAL unpacked gfx
// ROM wired to BOTH the blit source (src_*) and the CPU gfx window (0x02000000,
// via yunit_mem R_GFX). Monitors the test's control flow to a PASS/FAIL verdict.
//
// Golden (MAME, custchip.tr): blit completes (poll exits fff4e830), both
// compare loops pass, reaches fff4ead0 (PASS) with the return A0=0.
`timescale 1ns/1ps
module tb_yunit_custchip;
  import tms34010_pkg::*;
  int MAX_CYCLES = 3000000;
  logic clk=0, rst=1; always #5 clk=~clk;
  logic mem_req, mem_we; logic [ADDR_WIDTH-1:0] mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size; logic [DATA_WIDTH-1:0] mem_wdata, mem_rdata; logic mem_ack;
  core_state_t state_w; logic [ADDR_WIDTH-1:0] pc_w; instr_word_t instr_w; logic illegal_w;
  logic src_req; logic [23:0] src_addr; logic [7:0] src_data; logic src_ack; logic blit_busy, blit_int1;

  // ---- real unpacked gfx ROM feeding the blit source (1 byte/pixel) ----
  localparam int GFXN = 32'h180000;
  logic [7:0] gfxsrc [0:GFXN-1];
  initial begin for (int i=0;i<GFXN;i++) gfxsrc[i]=8'h00; $readmemh("build/smashtv_gfx.hex", gfxsrc); end
  always_ff @(posedge clk) begin
    src_ack  <= src_req;
    src_data <= (src_addr < GFXN) ? gfxsrc[src_addr] : 8'h00;
  end

  tms34010_core u_core (.clk(clk), .rst(rst), .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w), .lint1_in(blit_int1));
  yunit_memsys #(.ROM_HEX("build/smashtv_maindata_ffwd.hex")) u_sys (.clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack), .src_req(src_req), .src_addr(src_addr),
    .src_data(src_data), .src_ack(src_ack), .inputs(64'hFFFF_FFFF_FFFF_FFFF), .blit_busy(blit_busy), .int1(blit_int1));

  // ---- PC-flow monitor -------------------------------------------------
  logic [31:0] pc_prev;
  int  n_dispatch, n_test, n_blitdone, n_polltimeout, n_pass, n_failret;
  int  n_cmp1, n_cmp2, n_cmp1fail, n_cmp2fail, n_faljoin;
  int  cyc=0; logic done=0;
  // blitter fb-write observer
  int  n_fbw; logic [17:0] fb_min=18'h3ffff, fb_max=0; logic in_test=0;
  logic vb_prev=0;
  always @(posedge clk) if(!rst) begin
    if (u_sys.u_mem.videobank != vb_prev) $display("[%0d] videobank -> %0b (pc=%08x)", cyc, u_sys.u_mem.videobank, pc_w);
    vb_prev <= u_sys.u_mem.videobank;
    if (pc_w==32'hFFF4E570) in_test<=1'b1;
    // mini-trace of the compare#2 / exit region to see the exact branch flow
    if (in_test && pc_w>=32'hFFF4EA50 && pc_w<=32'hFFF4EB70 && pc_w!=pc_prev)
      $display("   >> pc=%08x  A2=%08x A3=%08x N=%0b C=%0b Z=%0b V=%0b", pc_w,
               u_core.u_regfile.a_regs[2], u_core.u_regfile.a_regs[3],
               u_core.u_status_reg.n_o, u_core.u_status_reg.c_o, u_core.u_status_reg.z_o, u_core.u_status_reg.v_o);
    if (u_sys.u_dma.fb_we) begin
      n_fbw++;
      if (u_sys.u_dma.fb_addr < fb_min) fb_min <= u_sys.u_dma.fb_addr;
      if (u_sys.u_dma.fb_addr > fb_max) fb_max <= u_sys.u_dma.fb_addr;
      if (n_fbw<8) $display("   fb_write #%0d addr=%05x (row=%0d col=%0d) wdata=%04x",
        n_fbw, u_sys.u_dma.fb_addr, u_sys.u_dma.fb_addr/512, u_sys.u_dma.fb_addr%512, u_sys.u_dma.fb_wdata);
    end
  end

  always @(posedge clk) if(!rst) begin
    // one "hit" per entry into a target PC
    if (pc_w==32'hFFF48000 && pc_prev!=32'hFFF48000) begin n_dispatch++; $display("[%0d] SELFTEST_DISPATCH FFF48000", cyc); end
    if (pc_w==32'hFFF4E570 && pc_prev!=32'hFFF4E570) begin n_test++;     $display("[%0d] CUSTOM_CHIP_TEST enter FFF4E570", cyc); end
    if (pc_w==32'hFFF4E830 && pc_prev!=32'hFFF4E830) begin n_blitdone++; $display("[%0d] BLIT_DONE (poll exited) -> compare1", cyc); end
    if (pc_w==32'hFFF4E820 && pc_prev!=32'hFFF4E820) begin n_polltimeout++; $display("[%0d] *** POLL_TIMEOUT (blit never completed)", cyc); end
    if (pc_w==32'hFFF4E8F0 && pc_prev!=32'hFFF4E8F0) n_cmp1++;
    if (pc_w==32'hFFF4EA50 && pc_prev!=32'hFFF4EA50) n_cmp2++;
    // per-iteration compare#1 detail (masked A3=vram A4=gfx) for first 14 iters
    // compare#2 detail: A3 (masked vram word) vs want 0505, + current videobank
    if (pc_w==32'hFFF4EA90 && pc_prev!=32'hFFF4EA90 && n_cmp2<=6)
      $display("   cmp2 iter#%0d  A3=%04x (want 0505) videobank=%0b", n_cmp2,
               u_core.u_regfile.a_regs[3][15:0], u_sys.u_mem.videobank);
    if (pc_w==32'hFFF4E970 && pc_prev!=32'hFFF4E970 && n_cmp1<=14)
      $display("   cmp1 iter#%0d pix=%0d  A3(vram)=%02x A4(gfx)=%02x %s", n_cmp1,
               (u_core.u_regfile.a_regs[1]-32'h2000000)/8, u_core.u_regfile.a_regs[3][7:0],
               u_core.u_regfile.a_regs[4][7:0], (u_core.u_regfile.a_regs[3]==u_core.u_regfile.a_regs[4])?"ok":"MISMATCH");
    // compare#1 mismatch: JRNE at fff4e980 taken -> fff4eaf0
    if (pc_w==32'hFFF4EAF0 && pc_prev==32'hFFF4E980) begin n_cmp1fail++; $display("[%0d] *** COMPARE1_FAIL at iter (cmp1 #%0d): A3=%08x A4=%08x A0(vram)=%08x A1(gfx)=%08x", cyc, n_cmp1, u_core.u_regfile.a_regs[3], u_core.u_regfile.a_regs[4], u_core.u_regfile.a_regs[0], u_core.u_regfile.a_regs[1]); end
    if (pc_w==32'hFFF4EAF0 && pc_prev==32'hFFF4EAB0) begin n_cmp2fail++; $display("[%0d] *** COMPARE2_FAIL at iter (cmp2 #%0d): A3=%08x (want 0505) A0(vram)=%08x", cyc, n_cmp2, u_core.u_regfile.a_regs[3], u_core.u_regfile.a_regs[0]); end
    if (pc_w==32'hFFF4EAF0 && pc_prev!=32'hFFF4EAF0) n_faljoin++;
    if (pc_w==32'hFFF4EAD0 && pc_prev!=32'hFFF4EAD0) begin n_pass++;    $display("[%0d] *** CUSTOM_CHIP_PASS (fff4ead0)", cyc); end
    if (pc_w==32'hFFF4EB60 && pc_prev!=32'hFFF4EB60) begin n_failret++; $display("[%0d] *** CUSTOM_CHIP_FAIL_RETURN (A0->1)", cyc); end
    // test return: report A0
    if (pc_w==32'hFFF4EBE0 && pc_prev!=32'hFFF4EBE0 && !done) begin
      $display("[%0d] TEST RETURN fff4ebe0: A0=%08x  (0=pass,1=fail)", cyc, u_core.u_regfile.a_regs[0]);
      done <= 1'b1;
    end
    pc_prev <= pc_w;
  end

  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    repeat (6) @(posedge clk); rst <= 1'b0;
    while (cyc < MAX_CYCLES && !done) @(posedge clk);
    repeat (50) @(posedge clk);
    $display("==== SUMMARY ====");
    $display("dispatch=%0d test=%0d blitdone=%0d polltimeout=%0d cmp1_iters=%0d cmp2_iters=%0d cmp1fail=%0d cmp2fail=%0d pass=%0d failret=%0d",
             n_dispatch, n_test, n_blitdone, n_polltimeout, n_cmp1, n_cmp2, n_cmp1fail, n_cmp2fail, n_pass, n_failret);
    // direct backing-store inspection: blit dest row 257 (0x101), and gfx array
    $write("VRAM row257 pix0..15:"); for (int i=0;i<16;i++) $write(" %04x", u_sys.u_mem.vram[32'h20200+i]); $display("");
    $write("gfx[0..15]        :"); for (int i=0;i<16;i++) $write(" %02x", u_sys.u_mem.gfx[i]); $display("");
    $display("blit fb_writes=%0d  addr range=%05x..%05x (rows %0d..%0d)", n_fbw, fb_min, fb_max, fb_min/512, fb_max/512);
    if (n_pass>0 && n_failret==0) $display("RESULT: PASS (custom-chip test passes, matches MAME)");
    else                          $display("RESULT: FAIL");
    $finish;
  end
  always @(posedge clk) if(!rst) cyc<=cyc+1;
  initial begin #500000000; $display("TIMEOUT cyc=%0d pc=%08x", cyc, pc_w); $finish; end
endmodule
