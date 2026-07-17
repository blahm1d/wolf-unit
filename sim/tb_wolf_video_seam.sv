// tb_wolf_video_seam.sv — Gate 2 (EMU-TOP): prove the wolf scanout SEAM is transparent.
// Co-sim wolf_video_top (wolf_video + yunit_scanline over the SDRAM scan_* channel) against
// a reference wolf_video reading VRAM directly from a 1-clk BRAM, same VRAM + palette, and
// compare the RGB streams. Byte-identical RGB => the scanline serves wolf_video's per-pixel
// read transparently (the seam works). disp_row0=0 (first-flash single buffer).
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_video_seam;
  import wolf_pkg::*;
  // HB widened from 0: NCOL now covers [COL_TAP,COL_TAP+HA) = 72 entries (was 16 pre-COL_TAP),
  // and the loader (sdram_model LATENCY=2, ~3 clk/entry incl. issue) needs real per-row time to
  // fill that many before the next row swap -- HB=0 starved it (errors from row 2 onward = loader
  // falling behind, not a data bug). H_TOTAL=60 ce_pix * 8 clk/ce_pix (cediv) = 480 raw clk/row,
  // comfortably > 72*5=360 worst-case budget.
  localparam int HA=16,HF=2,HS=2,HB=40, VA=4,VF=1,VS=1,VB=0;
  localparam int NENT = 4*512;                 // VRAM entries used (rows 0..3)
  logic clk=0, rst=1; always #5 clk=~clk;
  logic [FB_ADDR_W-1:0] base = '0;             // first-flash single buffer (disp_row0=0)
  logic [2:0] cediv=0; logic ce; always @(posedge clk) cediv<=cediv+1; assign ce=(cediv==0);

  // shared VRAM pattern (15-bit palette index varies per entry)
  logic [15:0] vram_arr [0:NENT-1];
  initial for (int e=0;e<NENT;e++) vram_arr[e] = 16'h4000 | (e & 16'h0f3f);
  // shared palette as a function (both ref + DUT use it -> consistent, no 32K array)
  function automatic [15:0] palf(input [14:0] idx); palf = {1'b0, (idx ^ 15'h5a5a)}; endfunction

  // ---- reference: wolf_video reading VRAM directly (1-clk ce-gated BRAM) ----
  logic [FB_ADDR_W-1:0] d_raddr; logic [15:0] d_rdata; logic [14:0] d_paddr; logic [15:0] d_pdata;
  logic [7:0] dR,dG,dB; logic d_de,d_hs,d_vs,d_hb,d_vb,d_vi;
  always_ff @(posedge clk) if (ce) begin
    d_rdata <= (d_raddr < NENT) ? vram_arr[d_raddr] : 16'h0;
    d_pdata <= palf(d_paddr);
  end
  wolf_video #(.H_ACT(HA),.H_FP(HF),.H_SYNC(HS),.H_BP(HB),.V_ACT(VA),.V_FP(VF),.V_SYNC(VS),.V_BP(VB)) u_ref (
    .clk(clk),.rst(rst),.ce_pix(ce),.disp_row0(base),.vram_raddr(d_raddr),.vram_rdata(d_rdata),
    .pal_raddr(d_paddr),.pal_rdata(d_pdata),.vid_r(dR),.vid_g(dG),.vid_b(dB),
    .hsync(d_hs),.vsync(d_vs),.hblank(d_hb),.vblank(d_vb),.de(d_de),.vblank_irq(d_vi));

  // ---- DUT: wolf_video_top via scanline + SDRAM ----
  logic [14:0] s_paddr; logic [15:0] s_pdata;
  logic sc_req; logic [17:0] sc_addr; logic [15:0] sc_data; logic sc_ack;
  logic [7:0] sR,sG,sB; logic s_de,s_hs,s_vs,s_hb,s_vb,s_vi;
  always_ff @(posedge clk) if (ce) s_pdata <= palf(s_paddr);
  // NCOL must cover [COL_TAP, COL_TAP+HA) -- default COL_TAP=56 (both u_ref/u_dut use the
  // module default), so 16 alone (pre-COL_TAP bandwidth choice) undershoots the prefetch.
  wolf_video_top #(.H_ACT(HA),.H_FP(HF),.H_SYNC(HS),.H_BP(HB),.V_ACT(VA),.V_FP(VF),.V_SYNC(VS),.V_BP(VB),.NCOL(HA+56)) u_dut (
    .clk(clk),.rst(rst),.ce_pix(ce),.disp_row0(base),.wr_busy(1'b0),.blit_busy(1'b0),
    .pal_raddr(s_paddr),.pal_rdata(s_pdata),
    .scan_req(sc_req),.scan_addr(sc_addr),.scan_data(sc_data),.scan_ack(sc_ack),
    .vid_r(sR),.vid_g(sG),.vid_b(sB),.hsync(s_hs),.vsync(s_vs),.hblank(s_hb),.vblank(s_vb),.de(s_de),.vblank_irq(s_vi));
  sdram_model #(.AW(18),.LATENCY(2)) u_vram (
    .clk(clk),.rst(rst),.addr(sc_addr),.din(16'h0),.be(2'b00),.rd(sc_req),.wr(1'b0),.dout(sc_data),.ack(sc_ack));

  // warmup: only compare after >=2 full frames (cold line-buffer at frame 0)
  int vs_cnt=0; logic svs_q;
  always_ff @(posedge clk) begin svs_q<=s_vs; if (svs_q && !s_vs) vs_cnt<=vs_cnt+1; end

  int errs=0, nchk=0;
  initial begin
    repeat(3) @(posedge clk); rst<=0; @(posedge clk);
    for (int e=0;e<NENT;e++) u_vram.mem[e] = vram_arr[e];
    repeat(20000) begin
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
    if (nchk < 40) $display("WARN only %0d pixels compared", nchk);
    if (errs==0) $display("== tb_wolf_video_seam PASS (%0d pixels: scanline+SDRAM == direct wolf_video)", nchk);
    else         $display("== tb_wolf_video_seam FAIL (%0d/%0d)", errs, nchk);
    $finish;
  end
  initial begin #3000000; $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
