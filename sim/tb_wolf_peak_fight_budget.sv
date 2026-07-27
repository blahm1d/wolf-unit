// Replay one ranked MAME-captured UMK3 DMA queue through the real DMA, graphics
// DDR path, framebuffer DDR path, scanout contention, and shared arbiter.
// +TRACE selects fight, attract/background, or biography captures; +RANK selects
// the candidate frame. Release runs pin the exact blit count, accepted-write
// count, and ordered address/data FNV-1a hash, then require both the modeled Wolf
// completion cadence and the production video-frame deadline to be met.
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_peak_fight_budget;
  import wolf_pkg::*;

`ifdef OPENICE_PHYSICAL_DMA_IRQ
  localparam bit TB_TIMED_IRQ_PUMP = 1'b0;
`else
  localparam bit TB_TIMED_IRQ_PUMP = 1'b1;
`endif

  localparam int     VRAMW     = 32'h80000;      // real wolf_mem VRAM_WORDS (512K entries)
  localparam [28:0]  VRAM_DDRB = 29'h6400000;
  localparam [28:0]  GFX_DDRB  = 29'h6800000;
  // Kept inside this model's 64 MB window; functionally represents the
  // production DCS client's separate DDR region behind the outer arbiter.
  localparam [28:0]  DCS_STRESS_DDRB = 29'h6b80000;
  localparam integer GFX_OFF   = 'h400000;       // gfx beat offset inside the model window
  localparam int     GFX_NB    = 32'h1800000;    // 24MB covers groups 0..4 (top 0x17FFFFF)
  localparam integer NCOL      = 456;            // H_ACT+COL_TAP (contention-gate value)
  localparam integer LINES_ACT = 254;
  localparam integer LINES_TOT = 289;
  localparam integer PX_CYC    = 10;             // production: 80MHz / 8MHz dot
  localparam integer FRAME_CYC = 506 * LINES_TOT * PX_CYC;
  integer target_frame = 1;
  integer expected_blits = 0;
  integer expected_writes = 0;
  reg [63:0] expected_hash = 64'd0;
  integer timed_replay = 0;
  integer irq_replay = 0;
  integer exact_replay = 0;
  integer require_irq_command_clear = 0;
  integer allow_timer_overrun = 0;
  integer dcs_stress = 0;
  integer dcs_gap = 0;
  integer cg_stress = 0;
  integer cg_gap = 0;
  integer cpu_clear = 0;
  integer cpu_clear_row0 = 0;
  integer cpu_clear_lines = 0;
  integer queue_trace = 0;
  integer final_scan = 0;
  integer final_scan_row0 = 0;
  integer final_scan_cols = 456;
  integer final_scan_first_addr = -1;
  integer final_scan_phys_row = 0;
  integer backdrop_diag_check = 0;
  integer stop_inject_go = 0;
  integer stop_inject_delay = 0;
  integer stop_inject_started = 0;
  integer stop_inject_done = 0;
  integer deferred_stops = 0;
  integer max_sim_cycles = 0;
  integer ledger_on = 0;
  integer ledger_fh = 0;
  reg [8*512-1:0] ledger_path = "";

  logic clk = 0;  always #5 clk = ~clk;
  logic rst = 1, sdram_por = 1;

  // ---- wolf_dma (the replayed blitter) --------------------------------------------------
  logic        reg_we = 0;
  logic [3:0]  reg_addr = '0;
  logic [15:0] reg_wdata = '0;
  logic [15:0] reg_rdata;
  logic        src_req;  logic [31:0] src_addr;  logic [7:0] src_data;  logic src_ack;
  logic        src_active;
  logic        src_stream;
  logic        fb_we;    logic [FB_ADDR_W-1:0] fb_addr;  logic [15:0] fb_wdata;  logic fb_ack;
  logic        busy, blit_irq;  logic vram_wr_busy;   // handshake: write path draining -> blit holds "done"
  logic [15:0] dma_palette;
`ifdef DIAG_FLIP
  logic        dbg_exec_start, dbg_exec_done;
  logic [31:0] dbg_exec_src;
`endif
`ifdef MUTATE_TIMEOUT_PAIR_KILL
  localparam bit TB_DRAIN_QUEUED_ON_STOP = 1'b0;
`else
  localparam bit TB_DRAIN_QUEUED_ON_STOP = 1'b1;
`endif
  wolf_dma #(.TIMED_IRQ_PUMP(TB_TIMED_IRQ_PUMP),
             .DRAIN_QUEUED_ON_STOP(TB_DRAIN_QUEUED_ON_STOP)) u_dma (
    .clk(clk), .rst(rst),
    .reg_we(reg_we), .reg_addr(reg_addr), .reg_wdata(reg_wdata), .reg_rdata(reg_rdata),
    .src_req(src_req), .src_addr(src_addr), .src_active(src_active),
    .src_stream(src_stream),
    .src_data(src_data), .src_ack(src_ack),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack),
    .wr_busy(vram_wr_busy),
    .busy(busy), .blit_irq(blit_irq), .dma_palette(dma_palette)
`ifdef DIAG_FLIP
    , .dbg_exec_start(dbg_exec_start), .dbg_exec_done(dbg_exec_done),
      .dbg_exec_src(dbg_exec_src)
`endif
  );

  // ---- A side: REAL stv_vram_ddr_top — fb writes from the dma + raster scanout ----------
  logic        scan_req = 0;
  logic [18:0] scan_addr = '0;
  wire  [15:0] scan_data;  wire scan_ack;
  wire  [31:0] va_rdata;   wire va_done, erase_busy;
  wire  [28:0] va_addr; wire [7:0] va_bc; wire va_rd, va_we;
  wire  [63:0] va_din;  wire [7:0] va_be;
  wire         va_busy; wire [63:0] va_dout; wire va_drdy;
  logic        cpu_req = 0;
  logic        cpu_we = 0;
  logic [27:0] cpu_widx = 0;
  logic [3:0]  cpu_boff = 0;
  logic [5:0]  cpu_sz = 0;
  logic [31:0] cpu_wd = 0;
  wire [31:0]  cpu_rdata;
  wire         cpu_done;
  stv_vram_ddr_top #(.VRAMW(VRAMW), .VRAM_DDR_BASE(VRAM_DDRB)) u_vram (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .req(cpu_req), .we(cpu_we), .widx(cpu_widx), .boff(cpu_boff), .sz(cpu_sz), .wd(cpu_wd),
    .videobank(1'b0), .dma_palette(dma_palette), .rdata(cpu_rdata), .done(cpu_done),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack), .wr_busy(vram_wr_busy),
    .erase_start(1'b0), .erase_row0(9'd0), .erase_lines(10'd0), .erase_busy(erase_busy),
    .scan_req(scan_req), .scan_addr(scan_addr), .scan_data(scan_data), .scan_ack(scan_ack),
    .ddram_addr(va_addr), .ddram_burstcnt(va_bc), .ddram_rd(va_rd), .ddram_we(va_we),
    .ddram_din(va_din), .ddram_be(va_be),
    .ddram_busy(va_busy), .ddram_dout(va_dout), .ddram_dout_ready(va_drdy));

  // ---- B side: REAL wolf_gfx_ddr_top (src from the dma; cg/dl idle as in the pan) -------
  logic       cg_req = 0;
  logic [25:0] cg_addr = 0;
  wire [7:0]  cg_data;  wire cg_ack;  wire dl_ack;
  wire [25:0] dbg_wbeats; wire [15:0] dbg_srd, dbg_cgrd;
  wire [28:0] gb_addr; wire [7:0] gb_bc; wire gb_rd, gb_we;
  wire [63:0] gb_din;  wire [7:0] gb_be;
  wire        gb_busy; wire [63:0] gb_dout; wire gb_drdy;
  wire        gfx_dcs_safe;
  wolf_gfx_ddr_top #(.GFX_DDR_BASE(GFX_DDRB), .USE_STREAM_HINT(1'b1)) u_gfx (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .src_req(src_req), .src_addr(src_addr), .src_active(src_active),
    .src_stream(src_stream),
    .src_data(src_data), .src_ack(src_ack), .dcs_safe(gfx_dcs_safe),
    .cg_req(cg_req), .cg_addr(cg_addr), .cg_data(cg_data), .cg_ack(cg_ack),
    .dl_wr(1'b0), .dl_addr(25'd0), .dl_data(8'd0), .dl_ack(dl_ack),
    .dbg_wbeats(dbg_wbeats), .dbg_srd(dbg_srd), .dbg_cgrd(dbg_cgrd),
    .ddram_addr(gb_addr), .ddram_burstcnt(gb_bc), .ddram_rd(gb_rd), .ddram_we(gb_we),
    .ddram_din(gb_din), .ddram_be(gb_be),
    .ddram_busy(gb_busy), .ddram_dout(gb_dout), .ddram_dout_ready(gb_drdy));

  // ---- Production two-arbiter topology + one faithful physical model --------------------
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

  // Optional lower-priority DCS traffic. This uses the same single-outstanding
  // agent as production and can run continuously (DCS_GAP=0) as a conservative
  // contention bound; ordinary release replay leaves it idle.
  logic        ds_req = 0;
  logic [25:0] ds_taddr = 0;
  wire [63:0]  ds_rdata;
  wire         ds_rvalid, ds_agent_busy;
  wire [28:0]  ds_addr; wire [7:0] ds_bc; wire ds_rd, ds_we;
  wire [63:0]  ds_din;  wire [7:0] ds_be;
  wire         ds_busy; wire [63:0] ds_dout; wire ds_drdy;
  integer      ds_gap_count = 0;
  integer      ds_reads = 0;
  integer      cg_gap_count = 0;
  integer      cg_reads = 0;
  stv_vram_ddr_agent #(.VRAM_DDR_BASE(DCS_STRESS_DDRB)) u_dcs_stress_agent (
    .clk(clk), .sdram_por(sdram_por),
    .tst_wr_req(1'b0), .tst_rd_req(ds_req), .tst_addr(ds_taddr),
    .tst_wdata(64'd0), .tst_be(8'hff), .tst_burstcnt(8'd1),
    .tst_rdata(ds_rdata), .tst_rd_valid(ds_rvalid), .tst_busy(ds_agent_busy), .tst_wnext(),
    .ddram_addr(ds_addr), .ddram_burstcnt(ds_bc), .ddram_rd(ds_rd), .ddram_we(ds_we),
    .ddram_din(ds_din), .ddram_be(ds_be),
    .ddram_busy(ds_busy), .ddram_dout(ds_dout), .ddram_dout_ready(ds_drdy));

  always @(posedge clk) begin
    if (sdram_por) begin
      ds_req <= 1'b0;
      ds_taddr <= 26'd0;
      ds_gap_count <= 0;
      ds_reads <= 0;
    end else begin
      ds_req <= 1'b0;
      if (ds_rvalid) ds_reads <= ds_reads + 1;
      if (dcs_stress && !ds_agent_busy && !ds_req) begin
        if (ds_gap_count >= dcs_gap) begin
          ds_req <= 1'b1;
          ds_taddr <= ds_taddr + 26'd1;
          ds_gap_count <= 0;
        end else begin
          ds_gap_count <= ds_gap_count + 1;
        end
      end
    end
  end

  // Optional CPU graphics-window traffic. Real Hangtime reads image maps and
  // graphics metadata through this client while DMA consumes compressed source
  // bytes. A large odd stride keeps the stress stream on cache misses instead of
  // repeatedly hitting the DMA's current eight-byte line.
  always @(posedge clk) begin
    if (rst) begin
      cg_req <= 1'b0;
      cg_addr <= 26'd0;
      cg_gap_count <= 0;
      cg_reads <= 0;
    end else if (cg_req) begin
      if (cg_ack) begin
        cg_req <= 1'b0;
        cg_addr <= cg_addr + 26'h001001;
        cg_gap_count <= 0;
        cg_reads <= cg_reads + 1;
      end
    end else if (cg_stress) begin
      if (cg_gap_count >= cg_gap) begin
        cg_req <= 1'b1;
        cg_gap_count <= 0;
      end else begin
        cg_gap_count <= cg_gap_count + 1;
      end
    end
  end

  wire [28:0] pd_addr; wire [7:0] pd_bc; wire pd_rd, pd_we;
  wire [63:0] pd_din;  wire [7:0] pd_be;
  wire        pd_busy; wire [63:0] pd_dout; wire pd_drdy;
  wolf_ddr3_arb #(.HONOR_B_ALLOW(1'b1)) u_outer_arb (
    .clk(clk), .b_allow(gfx_dcs_safe),
    .a_addr(dd_addr), .a_burstcnt(dd_bc), .a_rd(dd_rd), .a_we(dd_we),
    .a_din(dd_din), .a_be(dd_be), .a_busy(dd_busy), .a_dout(dd_dout), .a_dout_ready(dd_drdy),
    .b_addr(ds_addr), .b_burstcnt(ds_bc), .b_rd(ds_rd), .b_we(ds_we),
    .b_din(ds_din), .b_be(ds_be), .b_busy(ds_busy), .b_dout(ds_dout), .b_dout_ready(ds_drdy),
    .ddram_addr(pd_addr), .ddram_burstcnt(pd_bc), .ddram_rd(pd_rd), .ddram_we(pd_we),
    .ddram_din(pd_din), .ddram_be(pd_be),
    .ddram_busy(pd_busy), .ddram_dout(pd_dout), .ddram_dout_ready(pd_drdy));

  wire [31:0] derr;
  reg [7:0] c_busy_p = 8'd2;
  reg [7:0] c_rlat_p = 8'd3;
  reg [7:0] c_gap_p  = 8'd7;
  reg [11:0] c_wlat_p = 12'd255;
  initial begin
    if (!$value$plusargs("CBUSY=%d", c_busy_p)) c_busy_p = 8'd2;
    if (!$value$plusargs("CRLAT=%d", c_rlat_p)) c_rlat_p = 8'd3;
    if (!$value$plusargs("CGAP=%d",  c_gap_p))  c_gap_p  = 8'd7;
    if (!$value$plusargs("CWLAT=%d", c_wlat_p)) c_wlat_p = 12'd255;
    if (!$value$plusargs("DCS_STRESS=%d", dcs_stress)) dcs_stress = 0;
    if (!$value$plusargs("DCS_GAP=%d", dcs_gap)) dcs_gap = 0;
    if (!$value$plusargs("CG_STRESS=%d", cg_stress)) cg_stress = 0;
    if (!$value$plusargs("CG_GAP=%d", cg_gap)) cg_gap = 0;
    if (!$value$plusargs("CPU_CLEAR=%d", cpu_clear)) cpu_clear = 0;
    if (!$value$plusargs("CPU_CLEAR_ROW0=%d", cpu_clear_row0)) cpu_clear_row0 = 0;
    if (!$value$plusargs("CPU_CLEAR_LINES=%d", cpu_clear_lines)) cpu_clear_lines = 0;
  end
  ddr3_avalon_model #(.BASE(VRAM_DDRB), .SW(23), .CFG_W(12)) u_ddrm (
    .clk(clk), .rst(sdram_por), .addr(pd_addr), .burstcnt(pd_bc), .rd(pd_rd), .we(pd_we),
    .din(pd_din), .be(pd_be), .busy(pd_busy), .dout(pd_dout), .dout_ready(pd_drdy),
    .cfg_busy(c_busy_p), .cfg_rlat(c_rlat_p), .cfg_maxburst(8'd32), .cfg_gapevery(c_gap_p),
    .cfg_ignore_be(1'b1), .cfg_write_lat(c_wlat_p), .err_count(derr));

  // ---- preloads (por held high; model mem persists across por like the proven TBs) ------
  logic [7:0]  gfxb   [0:GFX_NB-1];
  reg [8*512-1:0] gfx_path = "sim/build/umk3_gfx.hex";
  reg [8*512-1:0] expected_vram_path = "";
  reg [8*512-1:0] expected_vram_pairs_path = "";
  logic [15:0] expected_vram [0:VRAMW-1];
  integer expected_pairs_fh, expected_pairs_code;
  integer expected_pairs_addr, expected_pairs_data;
  reg [8*128-1:0] expected_pairs_line;
  initial begin
    if (!$value$plusargs("GFX=%s", gfx_path))
      gfx_path = "sim/build/umk3_gfx.hex";
    $readmemh(gfx_path, gfxb);
    if ($value$plusargs("EXPECTED_VRAM=%s", expected_vram_path)) begin
      for (int ve = 0; ve < VRAMW; ve++) expected_vram[ve] = 16'd0;
      $readmemh(expected_vram_path, expected_vram);
    end else if ($value$plusargs("EXPECTED_VRAM_PAIRS=%s", expected_vram_pairs_path)) begin
      for (int ve = 0; ve < VRAMW; ve++) expected_vram[ve] = 16'd0;
      expected_pairs_fh = $fopen(expected_vram_pairs_path, "r");
      if (expected_pairs_fh == 0) begin
        $display("RESULT: FAIL -- cannot read expected VRAM pairs at %0s",
                 expected_vram_pairs_path);
        $finish;
      end
      while ($fgets(expected_pairs_line, expected_pairs_fh) != 0) begin
        expected_pairs_code = $sscanf(expected_pairs_line, "%h %h",
                                      expected_pairs_addr, expected_pairs_data);
        if (expected_pairs_code == 2 &&
            expected_pairs_addr >= 0 && expected_pairs_addr < VRAMW)
          expected_vram[expected_pairs_addr] = expected_pairs_data[15:0];
      end
      $fclose(expected_pairs_fh);
    end
    #1;
    for (int e = 0; e < VRAMW; e += 4)
      u_ddrm.mem[e>>2] = 64'd0;
    for (int b = 0; b < GFX_NB; b += 8)
      u_ddrm.mem[GFX_OFF + (b>>3)] = {gfxb[b+7], gfxb[b+6], gfxb[b+5], gfxb[b+4],
                                      gfxb[b+3], gfxb[b+2], gfxb[b+1], gfxb[b]};
    $display("preload done: clean VRAM + %0d gfx bytes from %0s", GFX_NB, gfx_path);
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
      if (!timed_replay && !irq_replay && !exact_replay)
        while (busy !== 1'b0) @(posedge clk);
      reg_we <= 1'b1; reg_addr <= aw; reg_wdata <= dw;
      @(posedge clk);
      reg_we <= 1'b0;
      @(posedge clk);
    end
  endtask

  // Load all 18 captured logical registers. Clips are reached through bank 0;
  // top/bottom and the ordinary register file are reached through bank 1.
  task automatic replay_blit(
    input [15:0] v0,  input [15:0] v1,  input [15:0] v2,
    input [15:0] v3,  input [15:0] v4,  input [15:0] v5,
    input [15:0] v6,  input [15:0] v7,  input [15:0] v8,
    input [15:0] v9,  input [15:0] v10, input [15:0] v11,
    input [15:0] v12, input [15:0] v13, input [15:0] v14,
    input [15:0] v15, input [15:0] v16, input [15:0] v17);
    begin
      dma_write(4'hF, v15 & 16'hFFDF);
      dma_write(4'hC, v16);
      dma_write(4'hD, v17);
      dma_write(4'hF, v15 | 16'h0020);
      dma_write(4'hC, v12);
      dma_write(4'hD, v13);
      dma_write(4'h0, v0);
      dma_write(4'h2, v2);
      dma_write(4'h3, v3);
      dma_write(4'h4, v4);
      dma_write(4'h5, v5);
      dma_write(4'h6, v6);
      dma_write(4'h7, v7);
      dma_write(4'h8, v8);
      dma_write(4'h9, v9);
      dma_write(4'hA, v10);
      dma_write(4'hB, v11);
      dma_write(4'hE, v14);
      dma_write(4'hF, v15 | 16'h0020);
      dma_write(4'h1, v1);
    end
  endtask

  // Reproduce MAIN.ASM:660-662 exactly: after the game's display-list
  // watchdog expires, it writes zero to DMACTRL twice.  The delay is measured
  // from a selected captured GO so a replay can place the stop at the same
  // point relative to the serialized renderer as the MAME trace.
  task automatic inject_double_stop(input integer delay_cycles);
    begin
      repeat (delay_cycles) @(posedge clk);
      $display("STOP_INJECT_BEGIN cycle=%0d go=%0d q=%0d state=%0d busy=%0b",
               sim_cycles, stop_inject_go, u_dma.normal_q_count,
               u_dma.state, busy);
      while (reg_we) @(posedge clk);
      @(negedge clk);
      reg_addr = 4'h1;
      reg_wdata = 16'h0000;
      reg_we = 1'b1;
      @(negedge clk);
      reg_we = 1'b0;
      @(negedge clk);
      reg_we = 1'b1;
      @(negedge clk);
      reg_we = 1'b0;
      stop_inject_done = 1;
      $display("STOP_INJECT_END cycle=%0d deferred=%0d q=%0d state=%0d busy=%0b",
               sim_cycles, deferred_stops, u_dma.normal_q_count,
               u_dma.state, busy);
    end
  endtask

  task automatic scan_read(input [18:0] address, output [15:0] data);
    begin
      @(negedge clk);
      scan_addr <= address;
      scan_req <= 1'b1;
      @(negedge clk);
      while (!scan_ack) @(negedge clk);
      data = scan_data;
      scan_req <= 1'b0;
      @(negedge clk);
    end
  endtask

  // Model the TMS34010 FILL L used by MAIN.ASM before DISPLAY builds the DMA
  // queue. One 32-bit CPU operation clears the pixel byte in four consecutive
  // framebuffer entries; the palette byte is intentionally preserved.
  task automatic cpu_clear_four(input [18:0] first_entry);
    begin
      @(negedge clk);
      cpu_we <= 1'b1;
      cpu_widx <= {10'd0, first_entry[18:1]};
      cpu_boff <= 4'd0;
      cpu_sz <= 6'd32;
      cpu_wd <= 32'd0;
      cpu_req <= 1'b1;
      @(negedge clk);
      cpu_req <= 1'b0;
      while (!cpu_done) @(negedge clk);
      @(negedge clk);
    end
  endtask

  // ---- main ------------------------------------------------------------------------------
  integer fh, code, nblit = 0;
  reg [8*512-1:0] trace_path = "sim/traces/umk3_peak_fight_regs.txt";
  integer capture_frame, mame_frame, capture_index, capture_cycle;
  integer sim_cycles = 0, frame_start = 0, frame_finish = 0, render_cycles = 0;
  integer command_pixels = 0, modeled_pixels = 0, mame_budget_cycles = 0;
  integer xstep_value = 0, ystep_value = 0;
  integer target_cycle = 0, schedule_lag = 0, max_schedule_lag = 0;
  integer prev_state = -1, trig_entries = 0, setup_entries = 0, trigger_pulses = 0;
  integer irq_command_busy_mismatches = 0;
  integer first_irq_command_busy_cycle = -1;
  logic   prev_blit_irq = 1'b0;
  integer max_normal_q_count = 0;
  integer max_normal_q_wptr = 0, max_normal_q_rptr = 0;
  integer setup_mismatches = 0, first_setup_mismatch = -1;
  integer final_scan_checks = 0, final_scan_errors = 0;
  reg [15:0] final_scan_data;
  int blit_cycles = 0, fbpx = 0;
  localparam [63:0] FNV_OFFSET = 64'hcbf29ce484222325;
  localparam [63:0] FNV_PRIME  = 64'h00000100000001b3;
  reg [63:0] write_hash;
  wire [63:0] write_token =
      {{(64-FB_ADDR_W-16){1'b0}}, fb_addr, fb_wdata};
  wire [63:0] src_token = {24'd0, src_addr, src_data};
  integer blit_src_reads = 0, blit_fb_writes = 0;
  reg [31:0] blit_src_first, blit_src_last;
  reg [FB_ADDR_W-1:0] blit_dst_first, blit_dst_last;
  reg [63:0] blit_src_hash, blit_write_hash;
  int stcnt [0:31];
  reg [8*512-1:0] line;
  reg [31:0] v0, v1, v2, v3, v4, v5, v6, v7, v8;
  reg [31:0] v9, v10, v11, v12, v13, v14, v15, v16, v17;
  reg [15:0] expected_cmd [0:1023];
  reg [15:0] expected_lrskip [0:1023];
  reg [31:0] expected_src [0:1023];
  reg [15:0] expected_x [0:1023];
  reg [15:0] expected_y [0:1023];
  reg [15:0] expected_w [0:1023];
  reg [15:0] expected_h [0:1023];
  reg [15:0] expected_pal [0:1023];
  reg [15:0] expected_color [0:1023];
  reg [15:0] expected_xstep [0:1023];
  reg [15:0] expected_ystep [0:1023];
  reg [15:0] expected_top [0:1023];
  reg [15:0] expected_bottom [0:1023];
  reg [15:0] expected_left [0:1023];
  reg [15:0] expected_right [0:1023];
  integer prev_normal_q_count = 0, prev_normal_q_wptr = 0, prev_normal_q_rptr = 0;
`ifdef DIAG_FLIP
  integer bd_marker_starts = 0, bd_marker_dones = 0;
  integer bd_marker_src_count = 0, bd_marker_fb_count = 0;
  integer bd_marker_src_last = 0, bd_marker_fb_last = 0;
  logic   bd_marker_active = 0;
`endif

  always @(posedge clk) begin
    sim_cycles = sim_cycles + 1;
    if (rst) begin
      write_hash = FNV_OFFSET;
      prev_blit_irq <= 1'b0;
    end else begin
      // MAME's dma_done clears DMA_COMMAND[15] and then raises the interrupt.
      // Open Ice reads that bit in HHC.ASM:SkipQIt and
      // HHUTIL.ASM:DMAQWAIT, so an IRQ edge with CPU-visible busy still set
      // changes its direct-vs-queued display path.
      if (blit_irq && !prev_blit_irq &&
          u_dma.regf[DMA_COMMAND][15]) begin
        irq_command_busy_mismatches++;
        if (first_irq_command_busy_cycle < 0)
          first_irq_command_busy_cycle = sim_cycles;
      end
      prev_blit_irq <= blit_irq;
      if (u_dma.trig_w) trigger_pulses++;
      if (u_dma.stop_w_raw && u_dma.queued_stop_defer_w)
        deferred_stops++;
      if (max_sim_cycles != 0 && sim_cycles >= max_sim_cycles) begin
        $display("RESULT: FAIL -- simulation watchdog cycle=%0d state=%0d busy=%0b q=%0d triggers=%0d setups=%0d inject_done=%0d deferred=%0d",
                 sim_cycles, u_dma.state, busy, u_dma.normal_q_count,
                 trigger_pulses, setup_entries, stop_inject_done,
                 deferred_stops);
        $finish;
      end
      if (queue_trace && u_dma.trig_w && trigger_pulses >= 165)
        $display("QTRACE GO=%0d state=%0d busy=%b q=%0d wp=%0d rp=%0d cmd=%04h src=%08h",
                 trigger_pulses-1, u_dma.state, u_dma.busy_r,
                 u_dma.normal_q_count, u_dma.normal_q_wptr, u_dma.normal_q_rptr,
                 reg_wdata, {u_dma.r_offhi, u_dma.r_offlo});
      if (u_dma.state != prev_state) begin
        if (u_dma.state == 1) trig_entries++;
        if (u_dma.state == 2) begin
          if (queue_trace && setup_entries >= 165)
            $display("QTRACE SETUP=%0d q=%0d wp=%0d rp=%0d cmd=%04h src=%08h x=%04h y=%04h queued=%b",
                     setup_entries, u_dma.normal_q_count,
                     u_dma.normal_q_wptr, u_dma.normal_q_rptr,
                     u_dma.s_cmd, {u_dma.s_offhi, u_dma.s_offlo},
                     u_dma.s_xstart, u_dma.s_ystart, u_dma.setup_from_normal_q_r);
          if (setup_entries < 1024 &&
              ((u_dma.s_cmd !== expected_cmd[setup_entries]) ||
               (u_dma.s_lrskip !== expected_lrskip[setup_entries]) ||
               ({u_dma.s_offhi, u_dma.s_offlo} !== expected_src[setup_entries]) ||
               (u_dma.s_xstart !== expected_x[setup_entries]) ||
               (u_dma.s_ystart !== expected_y[setup_entries]) ||
               (u_dma.s_width !== expected_w[setup_entries]) ||
               (u_dma.s_height !== expected_h[setup_entries]) ||
               (u_dma.s_pal !== expected_pal[setup_entries]) ||
               (u_dma.s_color !== expected_color[setup_entries]) ||
               (u_dma.s_scalex !== expected_xstep[setup_entries]) ||
               (u_dma.s_scaley !== expected_ystep[setup_entries]) ||
               (u_dma.s_top !== expected_top[setup_entries]) ||
               (u_dma.s_bot !== expected_bottom[setup_entries]) ||
               (u_dma.s_left !== expected_left[setup_entries]) ||
               (u_dma.s_right !== expected_right[setup_entries]))) begin
            if (first_setup_mismatch < 0) first_setup_mismatch = setup_entries;
            setup_mismatches++;
            $display("SETUP_MISMATCH index=%0d q=%0d wptr=%0d rptr=%0d expected=%04h/%08h x=%04h y=%04h got=%04h/%08h x=%04h y=%04h",
                     setup_entries, u_dma.normal_q_count,
                     u_dma.normal_q_wptr, u_dma.normal_q_rptr,
                     expected_cmd[setup_entries], expected_src[setup_entries],
                     expected_x[setup_entries], expected_y[setup_entries],
                     u_dma.s_cmd, {u_dma.s_offhi, u_dma.s_offlo},
                     u_dma.s_xstart, u_dma.s_ystart);
          end
          setup_entries++;
        end
        prev_state = u_dma.state;
      end
      if (u_dma.normal_q_count > max_normal_q_count)
        max_normal_q_count = u_dma.normal_q_count;
      if (u_dma.normal_q_wptr > max_normal_q_wptr)
        max_normal_q_wptr = u_dma.normal_q_wptr;
      if (u_dma.normal_q_rptr > max_normal_q_rptr)
        max_normal_q_rptr = u_dma.normal_q_rptr;
      if (queue_trace && trigger_pulses >= 165 &&
          ((u_dma.normal_q_count != prev_normal_q_count) ||
           (u_dma.normal_q_wptr != prev_normal_q_wptr) ||
           (u_dma.normal_q_rptr != prev_normal_q_rptr)))
        $display("QTRACE FIFO state=%0d q=%0d->%0d wp=%0d->%0d rp=%0d->%0d",
                 u_dma.state, prev_normal_q_count, u_dma.normal_q_count,
                 prev_normal_q_wptr, u_dma.normal_q_wptr,
                 prev_normal_q_rptr, u_dma.normal_q_rptr);
      prev_normal_q_count = u_dma.normal_q_count;
      prev_normal_q_wptr = u_dma.normal_q_wptr;
      prev_normal_q_rptr = u_dma.normal_q_rptr;
      if (busy) begin blit_cycles++; stcnt[u_dma.state]++; end
      if (fb_ack) begin
        write_hash = (write_hash ^ write_token) * FNV_PRIME;
        fbpx++;
      end
`ifdef DIAG_FLIP
      if (dbg_exec_start && dbg_exec_src == 32'h001f509f) begin
        bd_marker_active = 1'b1;
        bd_marker_starts++;
        bd_marker_src_count = 0;
        bd_marker_fb_count = 0;
      end
      if (bd_marker_active && src_req && src_ack)
        bd_marker_src_count++;
      if (bd_marker_active && fb_we && fb_ack)
        bd_marker_fb_count++;
      if (bd_marker_active && dbg_exec_done) begin
        bd_marker_active = 1'b0;
        bd_marker_dones++;
        bd_marker_src_last = bd_marker_src_count;
        bd_marker_fb_last = bd_marker_fb_count;
      end
`endif
      if (ledger_on && src_req && src_ack) begin
        if (blit_src_reads == 0) blit_src_first = src_addr;
        blit_src_last = src_addr;
        blit_src_hash = (blit_src_hash ^ src_token) * FNV_PRIME;
        blit_src_reads++;
      end
      if (ledger_on && fb_ack) begin
        if (blit_fb_writes == 0) blit_dst_first = fb_addr;
        blit_dst_last = fb_addr;
        blit_write_hash = (blit_write_hash ^ write_token) * FNV_PRIME;
        blit_fb_writes++;
      end
    end
  end
  initial begin
    if (!$value$plusargs("RANK=%d", target_frame)) target_frame = 1;
    if (!$value$plusargs("TRACE=%s", trace_path))
      trace_path = "sim/traces/umk3_peak_fight_regs.txt";
    if (!$value$plusargs("EXPECT_BLITS=%d", expected_blits)) expected_blits = 0;
    if (!$value$plusargs("EXPECT_WRITES=%d", expected_writes)) expected_writes = 0;
    if (!$value$plusargs("EXPECT_HASH=%h", expected_hash)) expected_hash = 64'd0;
    if (!$value$plusargs("TIMED_REPLAY=%d", timed_replay)) timed_replay = 0;
    if (!$value$plusargs("IRQ_REPLAY=%d", irq_replay)) irq_replay = 0;
    if (!$value$plusargs("EXACT_REPLAY=%d", exact_replay)) exact_replay = 0;
    if (!$value$plusargs("REQUIRE_IRQ_COMMAND_CLEAR=%d",
                         require_irq_command_clear))
      require_irq_command_clear = 0;
    if ((timed_replay + irq_replay + exact_replay) > 1) begin
      $display("RESULT: FAIL -- TIMED_REPLAY, IRQ_REPLAY, and EXACT_REPLAY are mutually exclusive");
      $finish;
    end
    if (!$value$plusargs("ALLOW_TIMER_OVERRUN=%d", allow_timer_overrun))
      allow_timer_overrun = 0;
    if (!$value$plusargs("QUEUE_TRACE=%d", queue_trace)) queue_trace = 0;
    if (!$value$plusargs("FINAL_SCAN=%d", final_scan)) final_scan = 0;
    if (!$value$plusargs("FINAL_SCAN_ROW0=%d", final_scan_row0)) final_scan_row0 = 0;
    if (!$value$plusargs("FINAL_SCAN_COLS=%d", final_scan_cols)) final_scan_cols = 456;
    if (!$value$plusargs("FINAL_SCAN_FIRST_ADDR=%h", final_scan_first_addr))
      final_scan_first_addr = -1;
    if (!$value$plusargs("BACKDROP_DIAG_CHECK=%d", backdrop_diag_check))
      backdrop_diag_check = 0;
    if (!$value$plusargs("STOP_INJECT_GO=%d", stop_inject_go))
      stop_inject_go = 0;
    if (!$value$plusargs("STOP_INJECT_DELAY=%d", stop_inject_delay))
      stop_inject_delay = 0;
    if (!$value$plusargs("MAX_SIM_CYCLES=%d", max_sim_cycles))
      max_sim_cycles = 0;
    if ($value$plusargs("LEDGER=%s", ledger_path)) begin
      ledger_on = 1;
      ledger_fh = $fopen(ledger_path, "w");
      if (ledger_fh == 0) begin
        $display("RESULT: FAIL -- cannot create ledger at %0s", ledger_path);
        $finish;
      end
      if (timed_replay || irq_replay) begin
        $display("RESULT: FAIL -- per-blit ledger requires serialized replay");
        $finish;
      end
      $fwrite(ledger_fh,
        "# ord frame index cmd lrskip source x y width height palette color xstep ystep config top bottom left right src_reads src_first src_last src_fnv64 fb_accepts dst_first dst_last fb_accept_fnv64\n");
    end
    for (int st = 0; st < 32; st++) stcnt[st] = 0;
    repeat (5) @(posedge clk);
    sdram_por <= 0;
    repeat (20000) @(posedge clk);
    rst <= 0;
    repeat (10) @(posedge clk);
    scanout_on <= !final_scan;

    if (cpu_clear && cpu_clear_lines > 0) begin
      // Seed only the pixel byte, reproducing stale pixels from the previous
      // use of this hidden page without inventing palette contents.
      for (int cr = 0; cr < cpu_clear_lines; cr++)
        for (int cb = 0; cb < 128; cb++)
          u_ddrm.mem[(((cpu_clear_row0 + cr) * 512) >> 2) + cb] =
              64'hA500_A500_A500_A500;
      for (int cr = 0; cr < cpu_clear_lines; cr++)
        for (int ce = 0; ce < 512; ce += 4)
          cpu_clear_four(((cpu_clear_row0 + cr) * 512) + ce);
      cpu_we <= 1'b0;
      $display("CPU CLEAR: row0=%0d lines=%0d operations=%0d",
               cpu_clear_row0, cpu_clear_lines, cpu_clear_lines * 128);
    end

    fh = $fopen(trace_path, "r");
    if (fh == 0) begin
      $display("RESULT: FAIL -- no DMA capture at %0s", trace_path);
      $finish;
    end
    while ($fgets(line, fh) != 0) begin
      code = $sscanf(line,
        "BLIT %d %d %d %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %d",
        capture_frame, mame_frame, capture_index,
        v0, v1, v2, v3, v4, v5, v6, v7, v8,
        v9, v10, v11, v12, v13, v14, v15, v16, v17, capture_cycle);
      if (code >= 21 && capture_frame == target_frame) begin
        if (nblit == 0) begin
          // replay_blit programs 20 register words at two clocks each before
          // its COMMAND write. In exact mode, define frame_start at that first
          // GO edge so every later captured GO can land at its measured offset.
          frame_start = sim_cycles + (exact_replay ? 40 : 0);
          target_cycle = sim_cycles + 100;
        end
        if (timed_replay) begin
          while (sim_cycles < target_cycle) @(posedge clk);
          schedule_lag = sim_cycles - target_cycle;
          if (schedule_lag > max_schedule_lag)
            max_schedule_lag = schedule_lag;
        end else if (exact_replay) begin
          if (code != 22) begin
            $display("RESULT: FAIL -- EXACT_REPLAY requires a capture-cycle field");
            $finish;
          end
          target_cycle = frame_start + capture_cycle - 40;
          while (sim_cycles < target_cycle) @(posedge clk);
          schedule_lag = sim_cycles - target_cycle;
          if (schedule_lag > max_schedule_lag)
            max_schedule_lag = schedule_lag;
        end
        // The first command is launched by the assembly's software trap. Each
        // later command is submitted by dma_irq only after the hardware line
        // asserts. This mode therefore reproduces the real NDSP1.ASM ordering
        // without prescribing the interrupt times in the testbench.
        if (irq_replay && nblit != 0)
          while (blit_irq !== 1'b1) @(posedge clk);
        xstep_value = (v10[15:0] == 0) ? 256 : v10[15:0];
        ystep_value = (v11[15:0] == 0) ? 256 : v11[15:0];
        if (xstep_value == 256 && ystep_value == 256)
          command_pixels = v6[9:0] * v7[9:0];
        else
          command_pixels = ((v6[9:0] << 8) / xstep_value) *
                           ((v7[9:0] << 8) / ystep_value);
        modeled_pixels = modeled_pixels + command_pixels;
        // midtunit_v.cpp schedules completion at 41ns * width * height.
        // At 80MHz that is 3.28 clocks per geometric pixel, rounded up.
        mame_budget_cycles = mame_budget_cycles + ((command_pixels * 328 + 99) / 100);
        if (ledger_on) begin
          blit_src_reads = 0;
          blit_fb_writes = 0;
          blit_src_first = 32'hFFFFFFFF;
          blit_src_last = 32'hFFFFFFFF;
          blit_dst_first = {FB_ADDR_W{1'b1}};
          blit_dst_last = {FB_ADDR_W{1'b1}};
          blit_src_hash = FNV_OFFSET;
          blit_write_hash = FNV_OFFSET;
        end
        if (nblit < 1024) begin
          expected_cmd[nblit] = v1[15:0];
          expected_lrskip[nblit] = v0[15:0];
          expected_src[nblit] = {v3[15:0], v2[15:0]};
          expected_x[nblit] = v4[15:0];
          expected_y[nblit] = v5[15:0];
          expected_w[nblit] = v6[15:0];
          expected_h[nblit] = v7[15:0];
          expected_pal[nblit] = v8[15:0];
          expected_color[nblit] = v9[15:0];
          expected_xstep[nblit] = v10[15:0];
          expected_ystep[nblit] = v11[15:0];
          expected_top[nblit] = v12[15:0];
          expected_bottom[nblit] = v13[15:0];
          expected_left[nblit] = v16[15:0];
          expected_right[nblit] = v17[15:0];
        end
        replay_blit(v0, v1, v2, v3, v4, v5, v6, v7, v8,
                    v9, v10, v11, v12, v13, v14, v15, v16, v17);
        nblit++;
        if (!stop_inject_started && stop_inject_go != 0 &&
            nblit == stop_inject_go) begin
          stop_inject_started = 1;
          fork
            inject_double_stop(stop_inject_delay);
          join_none
        end
        if (ledger_on) begin
          // busy remains asserted until this command's writes have been admitted
          // by the VRAM combiner. DDR acceptance and model commit occur later and
          // require separate downstream instrumentation.
          while (busy !== 1'b0) @(posedge clk);
          @(negedge clk);
          $fwrite(ledger_fh,
            "%0d %0d %0d %04h %04h %08h %04h %04h %04h %04h %04h %04h %04h %04h %04h %04h %04h %04h %04h",
            nblit, mame_frame, capture_index, v1[15:0], v0[15:0],
            {v3[15:0], v2[15:0]}, v4[15:0], v5[15:0], v6[15:0], v7[15:0],
            v8[15:0], v9[15:0], v10[15:0], v11[15:0], v15[15:0],
            v12[15:0], v13[15:0], v16[15:0], v17[15:0]);
          $fwrite(ledger_fh, " %0d %08h %08h %08h%08h",
            blit_src_reads, blit_src_first, blit_src_last,
            blit_src_hash[63:32], blit_src_hash[31:0]);
          $fwrite(ledger_fh, " %0d %05h %05h %08h%08h\n",
            blit_fb_writes, blit_dst_first, blit_dst_last,
            blit_write_hash[63:32], blit_write_hash[31:0]);
        end
        if (timed_replay)
          target_cycle = target_cycle + ((command_pixels * 328 + 99) / 100);
      end
    end
    $fclose(fh);
    if (ledger_fh != 0) $fclose(ledger_fh);
    if (stop_inject_started)
      while (!stop_inject_done) @(posedge clk);
    while (busy !== 1'b0) @(posedge clk);
    frame_finish = sim_cycles;
    render_cycles = frame_finish - frame_start;
    if (final_scan) begin
      if (final_scan_first_addr >= 0) begin
        scan_read(final_scan_first_addr[18:0], final_scan_data);
        final_scan_checks++;
        if (final_scan_data !== expected_vram[final_scan_first_addr]) begin
          $display("FINAL_SCAN_MISMATCH first=%05h got=%04h expected=%04h",
                   final_scan_first_addr[18:0], final_scan_data,
                   expected_vram[final_scan_first_addr]);
          final_scan_errors++;
        end
      end
      for (int sr = 0; sr < 254; sr++) begin
        // Wolf VRAM has 512 physical rows. Open Ice page 0 starts at row 511
        // and wraps through row 0; compare the same masked address used by
        // MAME, wolf_video, and the 19-bit scan channel.
        final_scan_phys_row = (final_scan_row0 + sr) & 511;
        for (int sc = 0; sc < final_scan_cols; sc++) begin
          scan_read(19'((final_scan_phys_row * 512) + sc), final_scan_data);
          final_scan_checks++;
          if (final_scan_data !== expected_vram[(final_scan_phys_row * 512) + sc]) begin
            if (final_scan_errors < 12)
              $display("FINAL_SCAN_MISMATCH logical_row=%0d physical_row=%0d col=%0d got=%04h expected=%04h",
                       final_scan_row0 + sr, final_scan_phys_row, sc,
                       final_scan_data,
                       expected_vram[(final_scan_phys_row * 512) + sc]);
            final_scan_errors++;
          end
        end
      end
      $display("FINAL SCAN: row0=%0d cols=%0d checks=%0d errors=%0d",
               final_scan_row0, final_scan_cols, final_scan_checks, final_scan_errors);
    end

    $display("replayed trace %0s rank %0d: %0d blits; ddr-protocol errs=%0d",
             trace_path, target_frame, nblit, derr);
    $display("THROUGHPUT: %0d cycles for %0d fb pixels = %0d.%02d clk/px (blit window only)",
              blit_cycles, fbpx, blit_cycles/fbpx, (blit_cycles*100/fbpx)%100);
    $display("DEADLINE: render=%0d cycles budget=%0d margin=%0d cycles",
             render_cycles, FRAME_CYC, FRAME_CYC-render_cycles);
    $display("WOLF TIMER: pixels=%0d modeled=%0d busy=%0d margin=%0d cycles",
             modeled_pixels, mame_budget_cycles, blit_cycles,
             mame_budget_cycles-blit_cycles);
    $display("WRITE ORACLE: blits=%0d writes=%0d fnv64=%016h",
             nblit, fbpx, write_hash);
    $display("REPLAY: timed=%0d irq=%0d exact=%0d trigger_pulses=%0d trig_entries=%0d setup_entries=%0d maxq=%0d max_wptr=%0d max_rptr=%0d setup_mismatches=%0d first_mismatch=%0d max_schedule_lag=%0d",
               timed_replay, irq_replay, exact_replay,
               trigger_pulses, trig_entries, setup_entries,
              max_normal_q_count, max_normal_q_wptr, max_normal_q_rptr,
              setup_mismatches, first_setup_mismatch, max_schedule_lag);
    $display("DCS CONTENTION: enabled=%0d gap=%0d completed_reads=%0d",
             dcs_stress, dcs_gap, ds_reads);
    $display("CPU GFX CONTENTION: enabled=%0d gap=%0d completed_reads=%0d",
             cg_stress, cg_gap, cg_reads);
    $display("QUEUE TELEMETRY: highwater=%0d overflow=%0d",
             u_dma.normal_q_highwater_r, u_dma.normal_q_overflow_r);
    $display("IRQ STATUS: busy_mismatches=%0d first_cycle=%0d",
             irq_command_busy_mismatches, first_irq_command_busy_cycle);
    $display("STOP INJECTION: enabled=%0d after_go=%0d delay=%0d deferred=%0d",
             stop_inject_started, stop_inject_go, stop_inject_delay,
             deferred_stops);
`ifdef DIAG_FLIP
    $display("BACKDROP MARKERS: starts=%0d dones=%0d source_reads=%0d fb_accepts=%0d",
             bd_marker_starts, bd_marker_dones, bd_marker_src_last, bd_marker_fb_last);
`endif
    for (int st = 0; st < 22; st++)
      if (stcnt[st] > 1000) $display("  state[%0d]: %0d cycles (%0d%%)", st, stcnt[st], stcnt[st]*100/blit_cycles);
    if (expected_blits != 0 && nblit != expected_blits)
      $display("RESULT: FAIL -- expected %0d blits, captured %0d", expected_blits, nblit);
    else if ((timed_replay || irq_replay || exact_replay) && trigger_pulses != nblit)
      $display("RESULT: FAIL -- replay issued %0d commands but observed %0d DMA triggers",
               nblit, trigger_pulses);
    else if ((timed_replay || irq_replay || exact_replay) && setup_entries != nblit)
      $display("RESULT: FAIL -- expected %0d DMA setups, observed %0d",
               nblit, setup_entries);
    else if (setup_mismatches != 0)
      $display("RESULT: FAIL -- %0d command images diverged at setup (first index %0d)",
               setup_mismatches, first_setup_mismatch);
    else if (expected_writes != 0 && fbpx != expected_writes)
      $display("RESULT: FAIL -- expected %0d framebuffer writes, accepted %0d", expected_writes, fbpx);
    else if (expected_hash != 64'd0 && write_hash != expected_hash)
      $display("RESULT: FAIL -- ordered write hash %016h != expected %016h",
               write_hash, expected_hash);
    else if (derr != 0)
      $display("RESULT: FAIL -- DDR protocol errors=%0d", derr);
    else if (u_dma.normal_q_overflow_r)
      $display("RESULT: FAIL -- normal command queue overflowed (highwater=%0d)",
               u_dma.normal_q_highwater_r);
    else if (require_irq_command_clear && irq_command_busy_mismatches != 0)
      $display("RESULT: FAIL -- %0d DMA IRQ rises left CPU-visible COMMAND busy",
               irq_command_busy_mismatches);
    else if (final_scan_errors != 0)
      $display("RESULT: FAIL -- final scanout mismatched %0d/%0d pixels",
               final_scan_errors, final_scan_checks);
`ifdef DIAG_FLIP
    else if (backdrop_diag_check &&
             (bd_marker_starts != 1 || bd_marker_dones != 1 ||
              bd_marker_src_last != 12313 || bd_marker_fb_last != 6864))
      $display("RESULT: FAIL -- backdrop markers expected 1/1/12313/6864, got %0d/%0d/%0d/%0d",
               bd_marker_starts, bd_marker_dones,
               bd_marker_src_last, bd_marker_fb_last);
`endif
    else if (!allow_timer_overrun && blit_cycles > mame_budget_cycles)
      $display("RESULT: FAIL -- DMA missed the modeled Wolf completion cadence by %0d cycles",
               blit_cycles-mame_budget_cycles);
    else if (render_cycles > FRAME_CYC)
      $display("RESULT: FAIL -- live-fight render missed one-frame deadline by %0d cycles",
               render_cycles-FRAME_CYC);
    else
      $display("PASS: live-fight frame retires inside the production frame budget");
    $finish;
  end

  initial begin
    repeat (25_000_000) @(posedge clk);
    $display("RESULT: FAIL -- global timeout (nblit=%0d)", nblit);
    $finish;
  end
endmodule
`default_nettype wire
