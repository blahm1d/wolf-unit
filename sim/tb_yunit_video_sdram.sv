// tb_yunit_video_sdram.sv — prove the SDRAM video subsystem (yunit_video_top = yunit_video
// + yunit_scanline) is transparent: co-simulate it against a reference yunit_video reading
// VRAM directly from a BRAM, same VRAM + palette, and compare the RGB streams. Small
// geometry keeps the frame short. Byte-identical RGB => the line-buffer is transparent.
`timescale 1ns/1ps
`default_nettype none
module tb_yunit_video_sdram;
  import yunit_pkg::*;
  localparam int HA=16,HF=2,HS=2,HB=2, VA=4,VF=1,VS=1,VB=1;
  localparam int NENT = 4*512;                 // VRAM entries used (rows 0..3)
  logic clk=0, rst=1; always #5 clk=~clk;
  // ce_pix every 8 clks -> SDRAM (fast) easily prefetches a row per line (realistic ratio)
  logic [2:0] cediv=0; logic ce; always @(posedge clk) cediv<=cediv+1; assign ce=(cediv==0);

  // shared content: VRAM pattern + palette
  logic [15:0] vram_arr [0:NENT-1];
  logic [15:0] pal_arr  [0:4095];
  initial begin
    for (int e=0;e<NENT;e++) vram_arr[e] = 16'h4000 | (e & 16'h0f3f);  // varies pen (both bytes)
    for (int p=0;p<4096;p++) pal_arr[p] = p[15:0] ^ 16'h1234;          // arbitrary xRGB1555
  end

  // ---- reference: yunit_video reading VRAM directly from BRAM (1-clk) ----
  logic [FB_ADDR_W-1:0] d_raddr; logic [15:0] d_rdata; logic [11:0] d_paddr; logic [15:0] d_pdata;
  logic [7:0] dR,dG,dB; logic d_de,d_hs,d_vs,d_hb,d_vb,d_vi;
  // ce-gated reads (the BRAM model yunit_video was validated against — one advance per pixel)
  always_ff @(posedge clk) if (ce) begin
    d_rdata <= (d_raddr < NENT) ? vram_arr[d_raddr] : 16'h0;
    d_pdata <= pal_arr[d_paddr];
  end
  yunit_video #(.H_ACT(HA),.H_FP(HF),.H_SYNC(HS),.H_BP(HB),.V_ACT(VA),.V_FP(VF),.V_SYNC(VS),.V_BP(VB)) u_ref (
    .clk(clk),.rst(rst),.ce_pix(ce),.vram_raddr(d_raddr),.vram_rdata(d_rdata),
    .pal_raddr(d_paddr),.pal_rdata(d_pdata),.vid_r(dR),.vid_g(dG),.vid_b(dB),
    .hsync(d_hs),.vsync(d_vs),.hblank(d_hb),.vblank(d_vb),.de(d_de),.vblank_irq(d_vi));

  // ---- DUT: yunit_video_top reading VRAM via scanline + SDRAM ----
  logic [11:0] s_paddr; logic [15:0] s_pdata;
  logic sc_req; logic [17:0] sc_addr; logic [15:0] sc_data; logic sc_ack;
  logic [7:0] sR,sG,sB; logic s_de,s_hs,s_vs,s_hb,s_vb,s_vi;
  always_ff @(posedge clk) if (ce) s_pdata <= pal_arr[s_paddr];   // same palette, ce-gated
  // NCOL == H_ACT exactly: with ce-gated reads the pipeline aligns, so no skew margin needed.
  yunit_video_top #(.H_ACT(HA),.H_FP(HF),.H_SYNC(HS),.H_BP(HB),.V_ACT(VA),.V_FP(VF),.V_SYNC(VS),.V_BP(VB),.NCOL(16)) u_dut (
    .clk(clk),.rst(rst),.ce_pix(ce),.pal_raddr(s_paddr),.pal_rdata(s_pdata),
    .scan_req(sc_req),.scan_addr(sc_addr),.scan_data(sc_data),.scan_ack(sc_ack),
    .vid_r(sR),.vid_g(sG),.vid_b(sB),.hsync(s_hs),.vsync(s_vs),.hblank(s_hb),.vblank(s_vb),.de(s_de),.vblank_irq(s_vi));
  sdram_model #(.AW(18),.LATENCY(2)) u_vram (
    .clk(clk),.rst(rst),.addr(sc_addr),.din(16'h0),.be(2'b00),.rd(sc_req),.wr(1'b0),.dout(sc_data),.ack(sc_ack));

  // warmup: the very first frame displays before the first vblank-triggered prime, so the
  // line buffer is legitimately empty (cold start). Only compare once >=1 full frame has
  // elapsed (2 vsync falling edges seen), i.e. steady state.
  int vs_cnt=0; logic svs_q;
  always_ff @(posedge clk) begin svs_q<=s_vs; if (svs_q && !s_vs) vs_cnt<=vs_cnt+1; end

  int errs=0, nchk=0;
  initial begin
    repeat(3) @(posedge clk); rst<=0; @(posedge clk);
    for (int e=0;e<NENT;e++) u_vram.mem[e] = vram_arr[e];    // same VRAM into SDRAM
    // run ~5 frames; compare RGB whenever BOTH are in active display (de), after warmup
    repeat(6000) begin
      @(posedge clk);
      if (ce && d_de && s_de && vs_cnt>=2) begin
        nchk++;
        if ({dR,dG,dB} !== {sR,sG,sB}) begin
          if (errs<8) $display("FAIL vc=%0d hc=%0d ref=%02x%02x%02x dut=%02x%02x%02x",
            u_dut.u_video.vc, u_dut.u_video.hc, dR,dG,dB,sR,sG,sB);
          errs++;
        end
      end
    end
    if (nchk < 50) $display("WARN only %0d pixels compared", nchk);
    if (errs==0) $display("== tb_yunit_video_sdram PASS (%0d pixels: SDRAM video == direct-BRAM video)", nchk);
    else         $display("== tb_yunit_video_sdram FAIL (%0d/%0d)", errs, nchk);
    $finish;
  end
  initial begin #2000000; $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
