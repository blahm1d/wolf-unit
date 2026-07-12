// tb_wolf_replay_contend.sv — THE MERGED INSTRUMENT: real captured attract blits
// (frame 200 of the cab-corrupt graveyard pan) replayed through the REAL wolf_dma +
// wolf_gfx_ddr_top (single-beat cache) WHILE the REAL stv_vram_ddr_top serves raster-
// cadence scanout AND the blits' own fb writes, all through the REAL wolf_ddr3_arb
// into ONE faithful ddr3_avalon_model. Then the final VRAM is diffed entry-exact
// against MAME's frame-201 dump.
//
// WHY: every subsystem passes in isolation (f200 replay bit-exact w/o contention;
// generic contention gate 0-err at saturating synthetic load) yet the cab corrupts
// exactly these blits. The real pan pattern — 24x1 strips with a distant line-cache
// miss at every strip boundary, racing scanout bursts + fb writes for arb grants —
// is the load shape no synthetic gate reproduces. This TB is that shape, verbatim.
//
// ORACLE: sim/build/f200_post_entries.hex (MAME VRAM at end of frame 200). Preloads:
// f200_base_entries.hex -> the vram agent's DDR3 window (4 entries/beat @0x6400000,
// stv layout), umk3_gfx.hex (first 24MB) -> the gfx window (@0x6800000). PASS = 0
// entry mismatches. Every mismatch reports entry/x/y + whether the replay wrote it.
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_replay_contend;
  import wolf_pkg::*;

  localparam int     VRAMW     = 32'h80000;      // real wolf_mem VRAM_WORDS (512K entries)
  localparam [28:0]  VRAM_DDRB = 29'h6400000;
  localparam [28:0]  GFX_DDRB  = 29'h6800000;
  localparam integer GFX_OFF   = 'h400000;       // gfx beat offset inside the model window
  localparam int     GFX_NB    = 32'h1800000;    // 24MB covers groups 0..4 (top 0x17FFFFF)
  localparam integer NCOL      = 456;            // H_ACT+COL_TAP (contention-gate value)
  localparam integer LINES_ACT = 254;
  localparam integer LINES_TOT = 289;
  localparam integer PX_CYC    = 12;             // 96MHz / 8MHz dot

  logic clk = 0;  always #5 clk = ~clk;
  logic rst = 1, sdram_por = 1;

  // ---- wolf_dma (the replayed blitter) --------------------------------------------------
  logic        reg_we = 0;
  logic [3:0]  reg_addr = '0;
  logic [15:0] reg_wdata = '0;
  logic [15:0] reg_rdata;
  logic        src_req;  logic [31:0] src_addr;  logic [7:0] src_data;  logic src_ack;
  logic        fb_we;    logic [FB_ADDR_W-1:0] fb_addr;  logic [15:0] fb_wdata;  logic fb_ack;
  logic        busy, blit_irq;
  logic [15:0] dma_palette;
  wolf_dma u_dma (
    .clk(clk), .rst(rst),
    .reg_we(reg_we), .reg_addr(reg_addr), .reg_wdata(reg_wdata), .reg_rdata(reg_rdata),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack),
    .wr_busy(1'b0), .busy(busy), .blit_irq(blit_irq), .dma_palette(dma_palette));

  // ---- A side: REAL stv_vram_ddr_top — fb writes from the dma + raster scanout ----------
  logic        scan_req = 0;
  logic [18:0] scan_addr = '0;
  wire  [15:0] scan_data;  wire scan_ack;
  wire  [31:0] va_rdata;   wire va_done, erase_busy;
  wire  [28:0] va_addr; wire [7:0] va_bc; wire va_rd, va_we;
  wire  [63:0] va_din;  wire [7:0] va_be;
  wire         va_busy; wire [63:0] va_dout; wire va_drdy;
  stv_vram_ddr_top #(.VRAMW(VRAMW), .VRAM_DDR_BASE(VRAM_DDRB)) u_vram (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .req(1'b0), .we(1'b0), .widx(28'd0), .boff(4'd0), .sz(6'd0), .wd(32'd0),
    .videobank(1'b0), .dma_palette(dma_palette), .rdata(va_rdata), .done(va_done),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack),
    .erase_start(1'b0), .erase_row0(9'd0), .erase_lines(10'd0), .erase_busy(erase_busy),
    .scan_req(scan_req), .scan_addr(scan_addr), .scan_data(scan_data), .scan_ack(scan_ack),
    .ddram_addr(va_addr), .ddram_burstcnt(va_bc), .ddram_rd(va_rd), .ddram_we(va_we),
    .ddram_din(va_din), .ddram_be(va_be),
    .ddram_busy(va_busy), .ddram_dout(va_dout), .ddram_dout_ready(va_drdy));

  // ---- B side: REAL wolf_gfx_ddr_top (src from the dma; cg/dl idle as in the pan) -------
  wire [7:0]  cg_data;  wire cg_ack;  wire dl_ack;
  wire [25:0] dbg_wbeats; wire [15:0] dbg_srd, dbg_cgrd;
  wire [28:0] gb_addr; wire [7:0] gb_bc; wire gb_rd, gb_we;
  wire [63:0] gb_din;  wire [7:0] gb_be;
  wire        gb_busy; wire [63:0] gb_dout; wire gb_drdy;
  wolf_gfx_ddr_top #(.GFX_DDR_BASE(GFX_DDRB)) u_gfx (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .cg_req(1'b0), .cg_addr(26'd0), .cg_data(cg_data), .cg_ack(cg_ack),
    .dl_wr(1'b0), .dl_addr(25'd0), .dl_data(8'd0), .dl_ack(dl_ack),
    .dbg_wbeats(dbg_wbeats), .dbg_srd(dbg_srd), .dbg_cgrd(dbg_cgrd),
    .ddram_addr(gb_addr), .ddram_burstcnt(gb_bc), .ddram_rd(gb_rd), .ddram_we(gb_we),
    .ddram_din(gb_din), .ddram_be(gb_be),
    .ddram_busy(gb_busy), .ddram_dout(gb_dout), .ddram_dout_ready(gb_drdy));

  // ---- REAL arb + ONE faithful model (xdiff/contention config) ---------------------------
  wire [28:0] dd_addr; wire [7:0] dd_bc; wire dd_rd, dd_we;
  wire [63:0] dd_din;  wire [7:0] dd_be;
  wire        dd_busy; wire [63:0] dd_dout; wire dd_drdy;
  wolf_ddr3_arb u_arb (
    .clk(clk),
    .a_addr(va_addr), .a_burstcnt(va_bc), .a_rd(va_rd), .a_we(va_we),
    .a_din(va_din), .a_be(va_be), .a_busy(va_busy), .a_dout(va_dout), .a_dout_ready(va_drdy),
    .b_addr(gb_addr), .b_burstcnt(gb_bc), .b_rd(gb_rd), .b_we(gb_we),
    .b_din(gb_din), .b_be(gb_be), .b_busy(gb_busy), .b_dout(gb_dout), .b_dout_ready(gb_drdy),
    .ddram_addr(dd_addr), .ddram_burstcnt(dd_bc), .ddram_rd(dd_rd), .ddram_we(dd_we),
    .ddram_din(dd_din), .ddram_be(dd_be),
    .ddram_busy(dd_busy), .ddram_dout(dd_dout), .ddram_dout_ready(dd_drdy));

  wire [31:0] derr;
  // f2h-bridge latency is plusarg-swept to find the cab regime (+cbusy +crlat +cgap)
  reg [7:0] c_busy_p = 8'd2, c_rlat_p = 8'd3, c_gap_p = 8'd7;
  initial begin
    if (!$value$plusargs("cbusy=%d", c_busy_p)) c_busy_p = 8'd2;
    if (!$value$plusargs("crlat=%d", c_rlat_p)) c_rlat_p = 8'd3;
    if (!$value$plusargs("cgap=%d",  c_gap_p))  c_gap_p  = 8'd7;
  end
  ddr3_avalon_model #(.BASE(VRAM_DDRB), .SW(23)) u_ddrm (
    .clk(clk), .rst(sdram_por), .addr(dd_addr), .burstcnt(dd_bc), .rd(dd_rd), .we(dd_we),
    .din(dd_din), .be(dd_be), .busy(dd_busy), .dout(dd_dout), .dout_ready(dd_drdy),
    .cfg_busy(c_busy_p), .cfg_rlat(c_rlat_p), .cfg_maxburst(8'd32), .cfg_gapevery(c_gap_p),
    .cfg_ignore_be(1'b1), .cfg_write_lat(8'd255), .err_count(derr));

  // ---- preloads (por held high; model mem persists across por like the proven TBs) ------
  logic [15:0] base_e [0:VRAMW-1];
  logic [15:0] post_e [0:VRAMW-1];
  logic [7:0]  gfxb   [0:GFX_NB-1];
  initial begin
    $readmemh("sim/build/f200_base_entries.hex", base_e);
    $readmemh("sim/build/f200_post_entries.hex", post_e);
    $readmemh("sim/build/umk3_gfx.hex", gfxb);      // reads first 24MB of the 32MB image
    #1;
    for (int e = 0; e < VRAMW; e += 4)
      u_ddrm.mem[e>>2] = {base_e[e+3], base_e[e+2], base_e[e+1], base_e[e]};
    for (int b = 0; b < GFX_NB; b += 8)
      u_ddrm.mem[GFX_OFF + (b>>3)] = {gfxb[b+7], gfxb[b+6], gfxb[b+5], gfxb[b+4],
                                      gfxb[b+3], gfxb[b+2], gfxb[b+1], gfxb[b]};
    $display("preload done: %0d vram entries + %0d gfx bytes", VRAMW, GFX_NB);
  end

  // ---- raster-cadence scanout (runs the whole time, like the cab) -----------------------
  // Displayed page rows 0..253, NCOL sequential cols/line at dot cadence, vblank idle.
  logic scanout_on = 0;
  initial forever begin
    @(posedge clk);
    if (scanout_on) begin
      for (int ln = 0; ln < LINES_TOT; ln++) begin
        if (ln < LINES_ACT) begin
          for (int c = 0; c < NCOL; c++) begin
            scan_addr <= 19'((ln * 512) + c);
            scan_req  <= 1'b1;
            @(posedge clk);
            while (!scan_ack) @(posedge clk);
            scan_req <= 1'b0;
            // pad to the dot cadence (PX_CYC clks/pixel incl. the handshake)
            repeat (PX_CYC - 2) @(posedge clk);
          end
          // horizontal blank remainder
          repeat ((506 - NCOL) * PX_CYC) @(posedge clk);
        end else begin
          repeat (506 * PX_CYC) @(posedge clk);   // vblank line
        end
      end
    end
  end

  // ---- blit feed (same contract as tb_wolf_dma_ddr3_realgfx) ----------------------------
  task automatic dma_write(input [3:0] aw, input [15:0] dw);
    begin
      while (busy !== 1'b0) @(posedge clk);
      reg_we <= 1'b1; reg_addr <= aw; reg_wdata <= dw;
      @(posedge clk);
      reg_we <= 1'b0;
      @(posedge clk);
    end
  endtask

  // ---- main ------------------------------------------------------------------------------
  integer fh, code, nw = 0, nblit = 0;
  // throughput oracle: cycles spent while the blitter is busy / pixels written
  int blit_cycles = 0, fbpx = 0; logic ack_q2 = 0;
  int stcnt [0:31];
  // ---- per-cause blit-stall decomposition (S_WR=15 write, S_PXB1=14 source read) ----
  // classify each stall cycle by wolf_ddr3_arb grant: G_NONE=0, G_A=1(VRAM), G_B=2(GFX)
  int wr_stall=0, wr_gfx=0, wr_vram=0, wr_pipe=0;    // write: gfx=cross-lane contention, vram=own inflight, pipe=combiner/L2 handshake
  int rd_stall=0, rd_vram=0, rd_gfx=0, rd_pipe=0;    // read:  vram=cross-lane contention, gfx=own inflight, pipe=gfx cache/handshake
  int nburst=0, burstbeats=0, nsingle=0;  reg [2:0] cst_q=0;   // C-lane drain shape (are runs bursting?)
  always @(posedge clk) if (!rst) begin
    cst_q <= u_vram.cst;
    if (u_vram.cst == 3'd4 && cst_q == 3'd0) begin nburst++; burstbeats += u_vram.c_blen; end  // C_IDLE->C_BURST
    if (u_vram.cst == 3'd3 && cst_q == 3'd0) nsingle++;                                          // C_IDLE->C_WR (single beat)
    if (busy) begin blit_cycles++; stcnt[u_dma.state]++; end
    if (fb_ack && !ack_q2) fbpx++;  ack_q2 <= fb_ack;
    if (u_dma.state == 5'd15 && fb_we && !fb_ack) begin        // S_WR write stall
      wr_stall++;
      if      (u_arb.gnt == 2'd2) wr_gfx++;                    // arb serving GFX -> write waits (contention)
      else if (u_arb.gnt == 2'd1) wr_vram++;                   // arb serving VRAM -> own write in flight
      else                        wr_pipe++;                   // arb idle -> combiner/L2 round-trip
    end
    if (u_dma.state == 5'd14 && src_req && !src_ack) begin     // S_PXB1 source-read stall
      rd_stall++;
      if      (u_arb.gnt == 2'd1) rd_vram++;                   // arb serving VRAM -> read waits (contention)
      else if (u_arb.gnt == 2'd2) rd_gfx++;                    // arb serving GFX -> own read in flight
      else                        rd_pipe++;                   // arb idle -> gfx cache/handshake
    end
  end
  reg [8*16-1:0] tok;
  reg [31:0] a_v, d_v;
  integer errors = 0, wrote_wrong = 0, missing_write = 0;
  logic [15:0] fin;
  initial begin
    repeat (5) @(posedge clk);
    sdram_por <= 0;
    repeat (20000) @(posedge clk);
    rst <= 0;
    repeat (10) @(posedge clk);
    scanout_on <= 1;

    fh = $fopen("sim/build/stim_f200.txt", "r");
    if (fh == 0) begin $display("FATAL: no stim"); $finish; end
    while (!$feof(fh)) begin
      code = $fscanf(fh, " %s %h %h", tok, a_v, d_v);
      if (code == 3 && tok[7:0] == "W") begin
        dma_write(a_v[3:0], d_v[15:0]);
        nw++;
        if (a_v[3:0] == 4'h1 && d_v[15]) nblit++;
      end
    end
    while (busy !== 1'b0) @(posedge clk);
    repeat (3000) @(posedge clk);          // drain posted writes + straggler flush
    scanout_on <= 0;
    repeat (2000) @(posedge clk);

    // ---- verdict: model VRAM window vs MAME post entries -------------------------------
    for (int e = 0; e < VRAMW; e++) begin
      fin = u_ddrm.mem[e>>2] >> ((e & 2'b11) * 16);
      if (fin !== post_e[e]) begin
        if (errors < 20)
          $display("MISMATCH entry %05X (x=%0d y=%0d): base=%04X post=%04X got=%04X",
                   e, e & 'h1FF, e >> 9, base_e[e], post_e[e], fin);
        errors++;
        if (fin !== base_e[e]) wrote_wrong++; else missing_write++;
      end
    end
    $display("replayed %0d blits (%0d reg writes); ddr-protocol errs=%0d", nblit, nw, derr);
    $display("THROUGHPUT: %0d cycles for %0d fb pixels = %0d.%02d clk/px (blit window only)",
              blit_cycles, fbpx, blit_cycles/fbpx, (blit_cycles*100/fbpx)%100);
    for (int st = 0; st < 22; st++)
      if (stcnt[st] > 1000) $display("  state[%0d]: %0d cycles (%0d%%)", st, stcnt[st], stcnt[st]*100/blit_cycles);
    $display("C-DRAIN SHAPE: %0d bursts (%0d beats, avg %0d.%0d) + %0d single-beat writes",
             nburst, burstbeats, (nburst?burstbeats/nburst:0), (nburst?(burstbeats*10/nburst)%10:0), nsingle);
    $display("--- STALL DECOMPOSITION (by wolf_ddr3_arb grant during the stall) ---");
    $display("WRITE stall (S_WR/fb_ack) = %0d cyc = %0d%% of blit window", wr_stall, wr_stall*100/blit_cycles);
    if (wr_stall>0) $display("   gfx-contention=%0d%%  own-vram-inflight=%0d%%  combiner/L2-pipe=%0d%%",
                             wr_gfx*100/wr_stall, wr_vram*100/wr_stall, wr_pipe*100/wr_stall);
    $display("READ  stall (S_PXB1/src_ack) = %0d cyc = %0d%% of blit window", rd_stall, rd_stall*100/blit_cycles);
    if (rd_stall>0) $display("   vram-contention=%0d%%  own-gfx-inflight=%0d%%  gfx-cache/pipe=%0d%%",
                             rd_vram*100/rd_stall, rd_gfx*100/rd_stall, rd_pipe*100/rd_stall);
    if (errors == 0)
      $display("PASS: tb_wolf_replay_contend — frame-200 replay UNDER CONTENTION entry-exact (%0d entries)", VRAMW);
    else
      $display("RESULT: FAIL — %0d entries diverge (wrote-wrong=%0d, missing-write=%0d)",
               errors, wrote_wrong, missing_write);
    $finish;
  end

  initial begin
    repeat (80_000_000) @(posedge clk);
    $display("RESULT: FAIL -- global timeout (nblit=%0d nw=%0d)", nblit, nw);
    $finish;
  end
endmodule
`default_nettype wire
