// tb_yunit_e2e.sv — the MISSING test: the full HW boot path that the black-screen HW
// symptom exercises. Instead of preloading the flat gfx (like tb_yunit_top_boot), it
// DRIVES the ioctl ROM download through yunit_top's ioctl port WHILE RESPECTING
// ioctl_wait (exactly like hps_io on hardware), then lets the on-chip gfx-unpack run and
// checks the CPU is released and boots. The ROM is preloaded (to keep the sim short);
// the PLANES are downloaded (small PLANE_WORDS) so the ioctl_wait handshake + the
// download->unpack->release sequencing are exercised end-to-end. A deadlock in that path
// (e.g. ioctl_wait sticking high) makes the download task hang -> reported as DEADLOCK.
//
// +EARLY : start the download BEFORE sdram_ready (tests the phy-init race — the prime
//          suspect for the HW hang: an ioctl write during phy init can't be acked, so
//          iol_hold + ioctl_wait stick and the HPS download hangs forever).
`timescale 1ns/1ps
`default_nettype none
module tb_yunit_e2e;
  logic clk=0;     always #5     clk=~clk;             // 100 MHz
  logic clk_snd=0; always #41.66 clk_snd=~clk_snd;
  logic [1:0] cpudiv=0; always @(posedge clk) cpudiv<=cpudiv+1;
  wire  clk_cpu = cpudiv[1];
  logic rst=1, rst_pon=1;
  logic [3:0] cediv=0; logic ce_pix;
  always_ff @(posedge clk) cediv <= (cediv==4'd11)?4'd0:cediv+4'd1;
  assign ce_pix = (cediv==4'd0);

  logic [63:0] inputs = 64'hFFFFFFFFFFFFFFFF;

  logic        ioctl_download=0, ioctl_wr=0; logic [24:0] ioctl_addr=0;
  logic [15:0] ioctl_dout=0; logic [1:0] ioctl_be=2'b11; logic ioctl_wait;

  wire [15:0] DQ; logic [12:0] A; logic [1:0] BA; logic DQML,DQMH,nCS,nRAS,nCAS,nWE,CKE;
  logic [7:0] vr,vg,vb; logic hs,vs,hb,vb_,de; logic signed [15:0] al,ar;
  logic [31:0] pc; logic illegal;

  localparam [24:0] ROMW_BASE = 25'h0C0000;
  localparam [24:0] SCRATCH   = 25'h120000;
  localparam [23:0] PW        = 24'h000040;   // small planes -> fast unpack

  yunit_top #(.ROM_HEX("build/smashtv_maindata_ffwd.hex"),
              .SCRATCH_WBASE(SCRATCH), .PLANE_WORDS(PW)) dut (
    .clk(clk), .clk_cpu(clk_cpu), .ce_pix(ce_pix), .clk_snd(clk_snd), .rst(rst), .rst_pon(rst_pon),
    .inputs(inputs),
    .ioctl_download(ioctl_download), .ioctl_wr(ioctl_wr), .ioctl_addr(ioctl_addr),
    .ioctl_dout(ioctl_dout), .ioctl_be(ioctl_be), .ioctl_wait(ioctl_wait),
    .snd_dl_wr(1'b0), .snd_dl_addr(18'd0), .snd_dl_data(8'd0),
    .SDRAM_DQ(DQ), .SDRAM_A(A), .SDRAM_BA(BA), .SDRAM_DQML(DQML), .SDRAM_DQMH(DQMH),
    .SDRAM_nCS(nCS), .SDRAM_nRAS(nRAS), .SDRAM_nCAS(nCAS), .SDRAM_nWE(nWE), .SDRAM_CKE(CKE),
    .vid_r(vr), .vid_g(vg), .vid_b(vb), .hsync(hs), .vsync(vs), .hblank(hb), .vblank(vb_), .de(de),
    .audio_l(al), .audio_r(ar), .pc_dbg(pc), .illegal_dbg(illegal));

  sdram_chip #(.CAS(2)) chip (
    .DQ(DQ), .A(A), .BA(BA), .DQML(DQML), .DQMH(DQMH),
    .nCS(nCS), .nRAS(nRAS), .nCAS(nCAS), .nWE(nWE), .CKE(CKE), .clk(clk));

  // preload the program ROM (the download focus here is the ioctl_wait + unpack path)
  logic [15:0] romw [0:(1<<20)-1];
  logic [7:0]  pb   [0:32'h120000-1];
  initial begin
    for (int i=0;i<(1<<20);i++) romw[i]=16'hxxxx;
    for (int i=0;i<32'h120000;i++) pb[i]=8'h00;
    $readmemh("build/smashtv_maindata_ffwd.hex", romw);
    $readmemh("build/smashtv_gfx_planes.hex", pb);
    for (int w=0; w<(1<<20); w++) if (romw[w]!==16'hxxxx) chip.mem[ROMW_BASE+w]=romw[w];
    $display("[e2e] ROM preloaded @word 0x%06x", ROMW_BASE);
  end

  // ---- download a word respecting ioctl_wait; DEADLOCK if it never clears ----------
  int dl_cnt=0; logic dead=0;
  task automatic dl_word(input [24:0] waddr, input [15:0] wdata);
    int g;
    begin
      @(negedge clk); ioctl_addr=waddr; ioctl_dout=wdata; ioctl_be=2'b11; ioctl_wr=1'b1;
      @(negedge clk); ioctl_wr=1'b0;
      g=0;
      while (ioctl_wait) begin @(negedge clk); g++;
        if (g>100000) begin dead=1; $display("== DEADLOCK: ioctl_wait stuck at dl word %0d (addr 0x%06x)", dl_cnt, waddr); return; end
      end
      dl_cnt++;
    end
  endtask

  int cyc=0, hs_edges=0, illn=0; logic hs_p=0;
  always_ff @(posedge clk) if(!rst) begin
    cyc<=cyc+1; if(hs&&!hs_p) hs_edges<=hs_edges+1; hs_p<=hs; if(illegal) illn<=illn+1;
  end

  logic early = 0;
  initial begin
    if ($test$plusargs("EARLY")) early = 1;
    repeat(8) @(posedge clk); rst<=0; #200 rst_pon<=0;
    if (early) $display("[e2e] EARLY: starting download BEFORE sdram_ready (init-race test)");
    else begin @(posedge dut.sdram_ready); $display("[e2e] sdram_ready @%0t", $time); end
    // ---- ROM download phase ----
    ioctl_download <= 1'b1; repeat(4) @(posedge clk);
    $display("[e2e] downloading %0d plane words (3 planes)...", 3*PW);
    for (int w=0; w<3*PW && !dead; w++)
      dl_word(SCRATCH + w[24:0], {pb[2*w+1], pb[2*w]});   // (plane bytes packed; region layout not critical here)
    if (dead) begin $display("== E2E FAIL (download deadlock)"); $finish; end
    $display("[e2e] download done (%0d words) @%0t; dropping ioctl_download", dl_cnt, $time);
    ioctl_download <= 1'b0;
    // ---- unpack + release phase ----
    fork
      begin @(posedge dut.unp_done); $display("[e2e] unp_done @%0t (unpack complete, core released)", $time); end
      begin repeat(3_000_000) @(posedge clk); if (!dut.unp_done) begin $display("== DEADLOCK: unp_done never rose (unpack stuck)"); dead=1; end end
    join_any
    if (dead) begin $display("== E2E FAIL (unpack never completed -> permanent black screen)"); $finish; end
    // ---- boot phase ----
    while (cyc < 400000) @(posedge clk);
    $display("== tb_yunit_e2e: cyc=%0d hs_edges=%0d illegal=%0d final_pc=%08x", cyc, hs_edges, illn, pc);
    if (illn==0 && hs_edges>=8 && pc!==32'h0)
      $display("== E2E PASS (download->unpack->boot works; the HW hang is NOT this logic path)");
    else
      $display("== E2E FAIL (booted but illegal=%0d hs_edges=%0d)", illn, hs_edges);
    $finish;
  end
  initial begin #(64'd60000000000); $display("== HARD TIMEOUT (hung somewhere)"); $finish; end
endmodule
`default_nettype wire
