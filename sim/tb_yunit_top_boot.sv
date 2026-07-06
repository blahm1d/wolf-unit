// tb_yunit_top_boot.sv — Phase 6 W2 acceptance smoke: the fully-integrated core
// (yunit_top) booting THROUGH the real SDRAM controller + behavioral MT48LC16M16,
// with the video raster + palette mirror + sound board live. Preloads SDRAM with
// the ffwd program ROM (@ROMW_BASE) and gfx (@GFXW_BASE, byte-packed), releases
// reset, and checks: the CPU leaves the reset vector and executes a SPREAD of ROM
// addresses (SDRAM is serving fetches), no illegal opcode, and the video raster
// runs (hsync toggles). This proves the integration functions, not just elaborates.
`timescale 1ns/1ps
`default_nettype none
module tb_yunit_top_boot;
  // clocks: core/SDRAM ~100 MHz; sound ~12 MHz (independent); ce_pix ~8.3 MHz (core/12)
  logic clk=0;     always #5     clk=~clk;           // 100 MHz (memory/SDRAM/video)
  logic clk_snd=0; always #41.66 clk_snd=~clk_snd;   // ~12 MHz sound
  logic [1:0] cpudiv=0; always @(posedge clk) cpudiv<=cpudiv+1;
  wire  clk_cpu = cpudiv[1];                          // clk/4 = 25 MHz, edge-aligned
  logic rst=1, rst_pon=1;
  logic [3:0] cediv=0; logic ce_pix;
  always_ff @(posedge clk) cediv <= (cediv==4'd11)?4'd0:cediv+4'd1;
  assign ce_pix = (cediv==4'd0);

  logic [63:0] inputs = 64'hFFFFFFFFFFFFFFFF;   // all released (active-low)

  // ioctl unused here (SDRAM preloaded directly)
  logic ioctl_download=0; logic ioctl_wr=0; logic [24:0] ioctl_addr=0; logic [15:0] ioctl_dout=0; logic ioctl_wait;

  // SDRAM pins
  wire [15:0] DQ; logic [12:0] A; logic [1:0] BA; logic DQML,DQMH,nCS,nRAS,nCAS,nWE,CKE;
  logic [7:0] vr,vg,vb; logic hs,vs,hb,vb_,de;
  logic signed [15:0] al, ar;
  logic [31:0] pc; logic illegal;

  localparam [24:0] ROMW_BASE = 25'h0C0000;

  yunit_top #(.ROM_HEX("build/smashtv_maindata_ffwd.hex")) dut (
    .clk(clk), .clk_cpu(clk_cpu), .ce_pix(ce_pix), .clk_snd(clk_snd), .rst(rst), .rst_pon(rst_pon),
    .inputs(inputs),
    .ioctl_download(ioctl_download),
    .ioctl_wr(ioctl_wr), .ioctl_addr(ioctl_addr), .ioctl_dout(ioctl_dout), .ioctl_be(2'b11), .ioctl_wait(ioctl_wait),
    .snd_dl_wr(1'b0), .snd_dl_addr(18'd0), .snd_dl_data(8'd0),
    .SDRAM_DQ(DQ), .SDRAM_A(A), .SDRAM_BA(BA), .SDRAM_DQML(DQML), .SDRAM_DQMH(DQMH),
    .SDRAM_nCS(nCS), .SDRAM_nRAS(nRAS), .SDRAM_nCAS(nCAS), .SDRAM_nWE(nWE), .SDRAM_CKE(CKE),
    .vid_r(vr), .vid_g(vg), .vid_b(vb), .hsync(hs), .vsync(vs), .hblank(hb), .vblank(vb_), .de(de),
    .audio_l(al), .audio_r(ar), .pc_dbg(pc), .illegal_dbg(illegal));

  sdram_chip #(.CAS(2)) chip (
    .DQ(DQ), .A(A), .BA(BA), .DQML(DQML), .DQMH(DQMH),
    .nCS(nCS), .nRAS(nRAS), .nCAS(nCAS), .nWE(nWE), .CKE(CKE), .clk(clk));

  // ---- SDRAM preload: gfx (byte-packed) @0, program ROM @ROMW_BASE -------------
  localparam int GFXN = 32'h180000;
  logic [7:0]  gfxb [0:GFXN-1];
  logic [15:0] romw [0:(1<<20)-1];
  int nrom;
  initial begin
    for (int i=0;i<GFXN;i++)        gfxb[i]=8'h00;
    for (int i=0;i<(1<<20);i++)     romw[i]=16'hxxxx;
    $readmemh("build/smashtv_gfx.hex", gfxb);
    $readmemh("build/smashtv_maindata_ffwd.hex", romw);
    // pack gfx bytes -> words @ GFXW_BASE(0)
    for (int i=0;i<GFXN/2;i++) chip.mem[i] = {gfxb[2*i+1], gfxb[2*i]};
    // program ROM words @ ROMW_BASE
    nrom=0;
    for (int w=0; w<(1<<20); w++) if (romw[w]!==16'hxxxx) begin chip.mem[ROMW_BASE+w]=romw[w]; nrom=w+1; end
    $display("[preload] gfx=%0d bytes, rom=%0d words @word 0x%06x", GFXN, nrom, ROMW_BASE);
  end

  // ---- RAM-allocation probe: max region-relative RAM word offset the CPU addresses.
  // R_RAM (region==4'd2) spans 0x01000000-0x010FFFFF -> rel = widx-0x100000 in [0,0xFFFF]
  // by decode. If the game ever needed >0xFFFF this would show it (it cannot, by decode).
  int  max_ram_off = -1;  int n_ram_acc = 0;
  always @(posedge clk) if (!rst) begin
    if (dut.u_sys.u_mem.region == 4'd2) begin
      n_ram_acc <= n_ram_acc + 1;
      if (($signed(dut.u_sys.u_mem.widx) - 28'sh100000) > max_ram_off)
        max_ram_off = $signed(dut.u_sys.u_mem.widx) - 28'sh100000;
    end
  end

  // ---- boot monitor ------------------------------------------------------------
  int MAXK = 900;                 // thousands of core clocks (override via +MAXK=)
  int cyc=0, hs_edges=0, distinct_pc=0, illn=0;
  logic hs_p=0; logic [31:0] pc_p=32'hffffffff;
  // sample a coarse PC histogram (16 buckets) to see execution spread
  logic [15:0] pc_seen;
  always_ff @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;
    if (hs && !hs_p) hs_edges <= hs_edges + 1;   hs_p <= hs;
    if (illegal) illn <= illn + 1;
    if (pc !== pc_p) begin
      pc_seen[pc[19:16]] <= 1'b1;    // bucket by a mid PC nibble
      pc_p <= pc;
    end
    if (cyc % 200000 == 199999)
      $display("[t=%0dk] pc=%08x hs_edges=%0d illegal=%0d", cyc/1000, pc, hs_edges, illn);
  end

  // ---- handshake probes: where does the reset-vector fetch die? ----------------
  int n_sdack=0, n_cgfxack=0, n_memack=0, n_memreq_rise=0;
  int n_vsdack=0, n_gnt_cgfx=0, n_gnt_vsd=0, n_scanreq=0, n_sdrd_cyc=0, n_vsdrd_cyc=0;
  logic memreq_p=0, sdack_p=0, cgfxack_p=0, memack_p=0, vsdack_p=0;
  logic [31:0] first_addr=32'hxxxxxxxx;
  always_ff @(posedge clk) if (!rst) begin
    if (dut.sd_ack   && !sdack_p)   n_sdack   <= n_sdack+1;    sdack_p   <= dut.sd_ack;
    if (dut.cgfx_ack && !cgfxack_p) n_cgfxack <= n_cgfxack+1;  cgfxack_p <= dut.cgfx_ack;
    if (dut.mem_ack  && !memack_p)  n_memack  <= n_memack+1;   memack_p  <= dut.mem_ack;
    if (dut.mem_req  && !memreq_p) begin n_memreq_rise<=n_memreq_rise+1; if (first_addr===32'hxxxxxxxx) first_addr<=dut.mem_addr; end
    memreq_p <= dut.mem_req;
    if (dut.vsd_ack   && !vsdack_p)   n_vsdack   <= n_vsdack+1;    vsdack_p   <= dut.vsd_ack;
    if (dut.u_arb.gnt==3'd3) n_gnt_cgfx <= n_gnt_cgfx+1;   // G_CGFX
    if (dut.u_arb.gnt==3'd2) n_gnt_vsd  <= n_gnt_vsd+1;    // G_VSD
    if (dut.scan_req) n_scanreq <= n_scanreq+1;
    if (dut.sd_rd)  n_sdrd_cyc  <= n_sdrd_cyc+1;    // phy read asserted (outer)
    if (dut.vsd_rd) n_vsdrd_cyc <= n_vsdrd_cyc+1;   // VSD channel read asserted (inner->outer)
    if (cyc==40000) $display("[probe@40k] mem_addr=%08x cgfx_rd=%0b vsd_rd=%0b vsd_wr=%0b scan_req=%0b gnt=%0d state=%0d",
       dut.mem_addr, dut.cgfx_rd, dut.vsd_rd, dut.vsd_wr, dut.scan_req, dut.u_arb.gnt, dut.state_w);
    // narrow cycle-by-cycle handshake window (entry into the deadlock)
    if (cyc>=20000 && cyc<20140)
      $display("[c=%0d] scan_req=%0b scan_ack=%0b | vsd_rd=%0b vsd_ack=%0b ognt=%0d | sd_rd=%0b sd_ack=%0b adapt=%0d ctl_ready=%0b",
        cyc, dut.scan_req, dut.scan_ack, dut.vsd_rd, dut.vsd_ack, dut.u_arb.gnt,
        dut.sd_rd, dut.sd_ack, dut.u_sdadapt.astate, dut.ctl_ready);
  end

  initial begin
    int seen;
    if ($value$plusargs("MAXK=%d", MAXK)) ;
    repeat(8) @(posedge clk); rst<=0; #200 rst_pon<=0;
    while (cyc < MAXK*1000) @(posedge clk);
    seen=0; for (int b=0;b<16;b++) if (pc_seen[b]) seen++;
    $display("== tb_yunit_top_boot: cyc=%0d hs_edges=%0d pc_buckets=%0d illegal=%0d final_pc=%08x",
             cyc, hs_edges, seen, illn, pc);
    $display("[RAM-probe] RAM accesses=%0d  MAX region-rel word offset=0x%0x (array is 0..0xffff; >0xffff => shrink unsafe)",
             n_ram_acc, max_ram_off);
    $display("[probes] memreq_rises=%0d first_addr=%08x mem_ack=%0d cgfx_ack=%0d sd_ack=%0d",
             n_memreq_rise, first_addr, n_memack, n_cgfxack, n_sdack);
    $display("[arb] vsd_ack=%0d gnt_cgfx_cyc=%0d gnt_vsd_cyc=%0d scanreq_cyc=%0d",
             n_vsdack, n_gnt_cgfx, n_gnt_vsd, n_scanreq);
    $display("[phy] sd_rd_cyc=%0d vsd_rd_cyc=%0d (of %0d)", n_sdrd_cyc, n_vsdrd_cyc, cyc);
    if (illn==0 && hs_edges>=8 && seen>=2 && pc!==32'h00000000)
      $display("== BOOT SMOKE PASS (CPU executes through SDRAM ROM; video raster runs; no illegal)");
    else
      $display("== BOOT SMOKE FAIL (illegal=%0d hs_edges=%0d buckets=%0d)", illn, hs_edges, seen);
    $finish;
  end
  initial begin #(64'd30000000000); $display("HARD TIMEOUT"); $finish; end
endmodule
`default_nettype wire
