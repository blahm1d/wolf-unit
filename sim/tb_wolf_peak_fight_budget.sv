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
  integer allow_timer_overrun = 0;
  integer dcs_stress = 0;
  integer dcs_gap = 0;
  integer queue_trace = 0;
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
  logic        fb_we;    logic [FB_ADDR_W-1:0] fb_addr;  logic [15:0] fb_wdata;  logic fb_ack;
  logic        busy, blit_irq;  logic vram_wr_busy;   // handshake: write path draining -> blit holds "done"
  logic [15:0] dma_palette;
  wolf_dma u_dma (
    .clk(clk), .rst(rst),
    .reg_we(reg_we), .reg_addr(reg_addr), .reg_wdata(reg_wdata), .reg_rdata(reg_rdata),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack),
    .wr_busy(vram_wr_busy),
    .busy(busy), .blit_irq(blit_irq), .dma_palette(dma_palette));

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
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack), .wr_busy(vram_wr_busy),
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

  wire [28:0] pd_addr; wire [7:0] pd_bc; wire pd_rd, pd_we;
  wire [63:0] pd_din;  wire [7:0] pd_be;
  wire        pd_busy; wire [63:0] pd_dout; wire pd_drdy;
  wolf_ddr3_arb u_outer_arb (
    .clk(clk),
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
  initial begin
    if (!$value$plusargs("CBUSY=%d", c_busy_p)) c_busy_p = 8'd2;
    if (!$value$plusargs("CRLAT=%d", c_rlat_p)) c_rlat_p = 8'd3;
    if (!$value$plusargs("CGAP=%d",  c_gap_p))  c_gap_p  = 8'd7;
    if (!$value$plusargs("DCS_STRESS=%d", dcs_stress)) dcs_stress = 0;
    if (!$value$plusargs("DCS_GAP=%d", dcs_gap)) dcs_gap = 0;
  end
  ddr3_avalon_model #(.BASE(VRAM_DDRB), .SW(23)) u_ddrm (
    .clk(clk), .rst(sdram_por), .addr(pd_addr), .burstcnt(pd_bc), .rd(pd_rd), .we(pd_we),
    .din(pd_din), .be(pd_be), .busy(pd_busy), .dout(pd_dout), .dout_ready(pd_drdy),
    .cfg_busy(c_busy_p), .cfg_rlat(c_rlat_p), .cfg_maxburst(8'd32), .cfg_gapevery(c_gap_p),
    .cfg_ignore_be(1'b1), .cfg_write_lat(8'd255), .err_count(derr));

  // ---- preloads (por held high; model mem persists across por like the proven TBs) ------
  logic [7:0]  gfxb   [0:GFX_NB-1];
  initial begin
    $readmemh("sim/build/umk3_gfx.hex", gfxb);
    #1;
    for (int e = 0; e < VRAMW; e += 4)
      u_ddrm.mem[e>>2] = 64'd0;
    for (int b = 0; b < GFX_NB; b += 8)
      u_ddrm.mem[GFX_OFF + (b>>3)] = {gfxb[b+7], gfxb[b+6], gfxb[b+5], gfxb[b+4],
                                      gfxb[b+3], gfxb[b+2], gfxb[b+1], gfxb[b]};
    $display("preload done: clean VRAM + %0d gfx bytes", GFX_NB);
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
      if (!timed_replay) while (busy !== 1'b0) @(posedge clk);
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

  // ---- main ------------------------------------------------------------------------------
  integer fh, code, nblit = 0;
  reg [8*512-1:0] trace_path = "sim/traces/umk3_peak_fight_regs.txt";
  integer capture_frame, mame_frame, capture_index;
  integer sim_cycles = 0, frame_start = 0, frame_finish = 0, render_cycles = 0;
  integer command_pixels = 0, modeled_pixels = 0, mame_budget_cycles = 0;
  integer xstep_value = 0, ystep_value = 0;
  integer target_cycle = 0, schedule_lag = 0, max_schedule_lag = 0;
  integer prev_state = -1, trig_entries = 0, setup_entries = 0, trigger_pulses = 0;
  integer max_normal_q_count = 0;
  integer max_normal_q_wptr = 0, max_normal_q_rptr = 0;
  integer setup_mismatches = 0, first_setup_mismatch = -1;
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

  always @(posedge clk) begin
    sim_cycles = sim_cycles + 1;
    if (rst) begin
      write_hash = FNV_OFFSET;
    end else begin
      if (u_dma.trig_w) trigger_pulses++;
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
    if (!$value$plusargs("ALLOW_TIMER_OVERRUN=%d", allow_timer_overrun))
      allow_timer_overrun = 0;
    if (!$value$plusargs("QUEUE_TRACE=%d", queue_trace)) queue_trace = 0;
    if ($value$plusargs("LEDGER=%s", ledger_path)) begin
      ledger_on = 1;
      ledger_fh = $fopen(ledger_path, "w");
      if (ledger_fh == 0) begin
        $display("RESULT: FAIL -- cannot create ledger at %0s", ledger_path);
        $finish;
      end
      if (timed_replay) begin
        $display("RESULT: FAIL -- per-blit ledger requires untimed replay");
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
    scanout_on <= 1;

    fh = $fopen(trace_path, "r");
    if (fh == 0) begin
      $display("RESULT: FAIL -- no DMA capture at %0s", trace_path);
      $finish;
    end
    while (!$feof(fh)) begin
      code = $fgets(line, fh);
      code = $sscanf(line,
        "BLIT %d %d %d %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h",
        capture_frame, mame_frame, capture_index,
        v0, v1, v2, v3, v4, v5, v6, v7, v8,
        v9, v10, v11, v12, v13, v14, v15, v16, v17);
      if (code == 21 && capture_frame == target_frame) begin
        if (nblit == 0) begin
          frame_start = sim_cycles;
          target_cycle = sim_cycles + 100;
        end
        if (timed_replay) begin
          while (sim_cycles < target_cycle) @(posedge clk);
          schedule_lag = sim_cycles - target_cycle;
          if (schedule_lag > max_schedule_lag)
            max_schedule_lag = schedule_lag;
        end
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
    while (busy !== 1'b0) @(posedge clk);
    frame_finish = sim_cycles;
    render_cycles = frame_finish - frame_start;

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
    $display("TIMED REPLAY: enabled=%0d trigger_pulses=%0d trig_entries=%0d setup_entries=%0d maxq=%0d max_wptr=%0d max_rptr=%0d setup_mismatches=%0d first_mismatch=%0d max_schedule_lag=%0d",
              timed_replay, trigger_pulses, trig_entries, setup_entries,
              max_normal_q_count, max_normal_q_wptr, max_normal_q_rptr,
              setup_mismatches, first_setup_mismatch, max_schedule_lag);
    $display("DCS CONTENTION: enabled=%0d gap=%0d completed_reads=%0d",
             dcs_stress, dcs_gap, ds_reads);
    $display("QUEUE TELEMETRY: highwater=%0d overflow=%0d",
             u_dma.normal_q_highwater_r, u_dma.normal_q_overflow_r);
    for (int st = 0; st < 22; st++)
      if (stcnt[st] > 1000) $display("  state[%0d]: %0d cycles (%0d%%)", st, stcnt[st], stcnt[st]*100/blit_cycles);
    if (expected_blits != 0 && nblit != expected_blits)
      $display("RESULT: FAIL -- expected %0d blits, captured %0d", expected_blits, nblit);
    else if (timed_replay && trigger_pulses != nblit)
      $display("RESULT: FAIL -- replay issued %0d commands but observed %0d DMA triggers",
               nblit, trigger_pulses);
    else if (timed_replay && setup_entries != nblit)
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
