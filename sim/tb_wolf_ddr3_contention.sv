// tb_wolf_ddr3_contention.sv — ARB-UNDER-CONCURRENT-LOAD gate. The cab showed fuzzy snow +
// a black frame every ~50 frames on the FIRST build where VRAM and GFX share the one
// physical HPS DDR3 port through wolf_ddr3_arb. Until that build stv_vram_ddr_top owned
// DDRAM_* alone (cab-proven); the arb's own TB (tb_wolf_ddr3_arb) uses two generic agents
// with synthetic traffic. THIS TB is the missing gate: the REAL stv_vram_ddr_top (A side:
// CPU-VRAM RMW + blitter fb writes + per-line scanout row-burst cache) + the REAL
// wolf_gfx_ddr_top (B side: wolf_dma-cadence byte reads via its 32-byte line cache) + the
// REAL wolf_ddr3_arb, against the FAITHFUL ddr3_avalon_model at the same config the proven VRAM
// gates use (tb_vram_ddr_xdiff: cfg_busy=2 cfg_rlat=3 cfg_maxburst=32 cfg_gapevery=7
// cfg_ignore_be=1, cfg_write_lat high).
//
// STIMULUS (sustained, ~10+ frames of real wolf timing):
//   A: per active line, one row of scanout reads at yunit_scanline's exact cadence
//      (level-held scan_req, drop 1 cycle after each ack, NCOL = H_ACT+COL_TAP = 456
//      sequential cols — the first col of each row MISSES the row cache => 128-beat row
//      fill in <=32-beat sub-bursts, the real-time burst under test). Concurrently a
//      blitter-style fb_we write stream (RMW on the sd_* channel) draws into the
//      NON-displayed page, plus occasional CPU 16-bit field write/read pairs — page-
//      flipped per frame exactly like the game, so displayed rows are write-stable
//      (no oracle races) and every written page is scanned out one frame later.
//   B: continuous gfx byte reads, src_req level-held / addr advanced on ack (wolf_dma's
//      real big-blit cadence: 64-byte sequential runs + stride jumps), against a
//      preloaded pattern image. NOTE the current wolf_gfx_ddr_top serves these through
//      its 32-byte line cache (4-beat fills) — this TB exercises that cache under
//      contention too (hits ack without DDR traffic; misses burst 4 beats). +nogfx =
//      CONTROL run (B idle) for the A-side-only latency baseline.
//
// ORACLES (never weakened):
//   DATA    : every scan_data === shadow[entry] (shadow tracks every fb/CPU write);
//             every gfx byte === gfx_pat(addr); CPU read-back === shadow; END SWEEPS
//             cross-diff the model's whole VRAM window vs shadow AND the whole gfx
//             window vs the preload (cross-talk in EITHER direction = named FAIL).
//   PROTOCOL: ddr3_avalon_model err_count (cmd mutated during BUSY — the exact class an
//             arb grant-switch bug produces — region/base violations) must be 0.
//   DEADLINE: per-request latency from scan_req assert to scan_ack. Budget: 96 MHz core
//             clk, wolf H_TOTAL = 506 px at 8 MHz => 506*12 = 6072 clk/line. FAIL if
//             max > 5000, WARN if > 3000, count waits > 500; a line whose row service
//             exceeds 6072 (scanout falls behind the raster) is also a FAIL.
//   LIVENESS: any request (scan/fb/cpu/src) unserved > 100000 cycles = DEADLOCK FAIL
//             with a grant-pattern trace dump (last 256 arb signal changes).
//
// Run: sim/run_wolf_ddr3_contention.sh  (iverilog; contention + control, both must PASS)
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_ddr3_contention;
    // ---- geometry / timing (wolf_video.sv MAME midwunit set_raw; wolf_top NCOL) --------
    localparam int      VRAMW     = 32'h40000;      // 512 rows x 512 cols
    localparam [28:0]   VRAM_DDRB = 29'h6400000;    // byte 0x32000000 (shipped value)
    localparam [28:0]   GFX_DDRB  = 29'h6800000;    // byte 0x34000000 (shipped value)
    localparam integer  GFX_OFF   = 'h400000;       // gfx beat offset inside the model window
    localparam integer  GFX_BEATS = 'h10000;        // 512 KB gfx image (64K beats)
    localparam integer  NCOL      = 456;            // H_ACT(400) + COL_TAP(56) — wolf_top.sv
    localparam integer  LINES_ACT = 254;            // V active (wolf_video)
    localparam integer  LINES_VBL = 35;             // 289 total - 254 active
    localparam integer  LINE_CYC  = 6072;           // 506 px * 12 clk/px @96MHz
    localparam integer  LAT_FAIL  = 5000;
    localparam integer  LAT_WARN  = 3000;
    localparam integer  LAT_TRACK = 500;
    localparam integer  DEADLOCK_LIM = 100000;

    reg clk = 0; always #5 clk = ~clk;
    reg rst = 1, sdram_por = 1;
    integer cyc = 0; always @(posedge clk) cyc <= cyc + 1;

    // ---- A side: REAL stv_vram_ddr_top (accessor ports driven like tb_vram_ddr_xdiff) --
    reg         req = 0, we = 0;
    reg  [27:0] widx = 0;
    reg  [3:0]  boff = 0;
    reg  [5:0]  sz = 0;
    reg  [31:0] wd = 0;
    reg         videobank = 0;
    reg  [15:0] dma_palette = 0;
    reg         fb_we = 0;
    reg  [17:0] fb_addr = 0;
    reg  [15:0] fb_wdata = 0;
    reg         scan_req = 0;
    reg  [17:0] scan_addr = 0;
    wire [31:0] rdata;  wire done, fb_ack, erase_busy;
    wire [15:0] scan_data; wire scan_ack;

    wire [28:0] va_addr; wire [7:0] va_bc; wire va_rd, va_we;
    wire [63:0] va_din;  wire [7:0] va_be;
    wire        va_busy; wire [63:0] va_dout; wire va_drdy;
    stv_vram_ddr_top #(.VRAMW(VRAMW), .VRAM_DDR_BASE(VRAM_DDRB)) u_vram (
        .clk(clk), .rst(rst), .sdram_por(sdram_por),
        .req(req), .we(we), .widx(widx), .boff(boff), .sz(sz), .wd(wd),
        .videobank(videobank), .dma_palette(dma_palette), .rdata(rdata), .done(done),
        .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack),
        .erase_start(1'b0), .erase_row0(9'd0), .erase_lines(10'd0), .erase_busy(erase_busy),
        .scan_req(scan_req), .scan_addr(scan_addr), .scan_data(scan_data), .scan_ack(scan_ack),
        .ddram_addr(va_addr), .ddram_burstcnt(va_bc), .ddram_rd(va_rd), .ddram_we(va_we),
        .ddram_din(va_din), .ddram_be(va_be),
        .ddram_busy(va_busy), .ddram_dout(va_dout), .ddram_dout_ready(va_drdy) );

    // ---- B side: REAL wolf_gfx_ddr_top (blitter src port; cg/dl idle) ------------------
    reg         src_req = 0;
    reg  [31:0] src_addr = 0;
    wire [7:0]  src_data; wire src_ack;
    wire [7:0]  cg_data;  wire cg_ack; wire dl_ack;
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
        .ddram_busy(gb_busy), .ddram_dout(gb_dout), .ddram_dout_ready(gb_drdy) );

    // ---- the REAL arb: both subsystems -> ONE physical port ----------------------------
    wire [28:0] dd_addr; wire [7:0] dd_bc; wire dd_rd, dd_we;
    wire [63:0] dd_din;  wire [7:0] dd_be;
    wire        dd_busy; wire [63:0] dd_dout; wire dd_drdy;
    wolf_ddr3_arb u_arb (
        .clk(clk),
        .a_addr(va_addr), .a_burstcnt(va_bc), .a_rd(va_rd), .a_we(va_we),
        .a_din(va_din), .a_be(va_be),
        .a_busy(va_busy), .a_dout(va_dout), .a_dout_ready(va_drdy),
        .b_addr(gb_addr), .b_burstcnt(gb_bc), .b_rd(gb_rd), .b_we(gb_we),
        .b_din(gb_din), .b_be(gb_be),
        .b_busy(gb_busy), .b_dout(gb_dout), .b_dout_ready(gb_drdy),
        .ddram_addr(dd_addr), .ddram_burstcnt(dd_bc), .ddram_rd(dd_rd), .ddram_we(dd_we),
        .ddram_din(dd_din), .ddram_be(dd_be),
        .ddram_busy(dd_busy), .ddram_dout(dd_dout), .ddram_dout_ready(dd_drdy) );

    // ---- ONE physical DDR3 model, faithful f2sdram profile (xdiff scan-gate config) ----
    // SW=23: window [0x6400000, 0x6C00000) covers BOTH shipped bases (VRAM 0x6400000 +
    // 0x10000 beats, GFX 0x6800000 + 0x10000 beats) so real address decode is exercised.
    wire [31:0] derr;
    ddr3_avalon_model #(.BASE(VRAM_DDRB), .SW(23)) u_ddrm (
        .clk(clk), .rst(sdram_por), .addr(dd_addr), .burstcnt(dd_bc), .rd(dd_rd), .we(dd_we),
        .din(dd_din), .be(dd_be), .busy(dd_busy), .dout(dd_dout), .dout_ready(dd_drdy),
        .cfg_busy(8'd2), .cfg_rlat(8'd3),
        .cfg_maxburst(8'd32), .cfg_gapevery(8'd7),      // faithful f2sdram (xdiff scan gate)
        .cfg_ignore_be(1'b1), .cfg_write_lat(8'd255),   // measured bridge worst-case
        .err_count(derr) );

    // ---- shadow model + patterns --------------------------------------------------------
    reg [15:0] shadow [0:VRAMW-1];
    function [15:0] vpat(input [17:0] e);       // page bits (e[17:16]) folded into top bits
        vpat = e[15:0] ^ {e[17:16], 14'd0} ^ 16'h5A3C;
    endfunction
    function [7:0] gfx_pat(input [31:0] a);
        gfx_pat = a[7:0] ^ a[15:8] ^ {a[18:16], 5'h15};
    endfunction

    // ---- error / stat counters ----------------------------------------------------------
    integer errs_scan=0, errs_gfx=0, errs_cpu=0, errs_sweepv=0, errs_sweepg=0;
    integer n_scan=0, n_fill=0, nwait500=0, nfail_lat=0, lat_max=0, flat_max=0;
    integer svc_max=0, overruns=0;
    integer n_fb=0, n_cpu=0, gfx_reads=0, gmax=0;
    integer hist  [0:8191];
    integer fhist [0:8191];
    integer run_writers = 0;
    reg [8:0] ndbase = 9'd256;              // non-displayed page base (writers target this)
    integer dl_dumped = 0;

    // ---- grant-pattern trace (last 256 arb signal changes; dumped on failure) ----------
    localparam integer TRN = 256;
    integer    tr_cyc [0:TRN-1];
    reg [33:0] tr_sig [0:TRN-1];
    integer    tr_wp = 0, tr_cnt = 0;
    reg [33:0] tr_prev = {34{1'b1}};
    wire [33:0] tr_now = {u_arb.beats_left, dd_bc, u_arb.gnt,
                          va_rd, va_we, gb_rd, gb_we, dd_busy, dd_rd, dd_we, dd_drdy};
    always @(posedge clk) if (tr_now !== tr_prev) begin
        tr_prev <= tr_now;
        tr_cyc[tr_wp] <= cyc; tr_sig[tr_wp] <= tr_now;
        tr_wp <= (tr_wp + 1) % TRN;
        if (tr_cnt < TRN) tr_cnt <= tr_cnt + 1;
    end
    task dump_trace;
        integer i, idx; reg [33:0] s;
        begin
            $display("[trace] last %0d arb signal-changes:", tr_cnt);
            for (i = 0; i < tr_cnt; i = i + 1) begin
                idx = (tr_wp - tr_cnt + i + 2*TRN) % TRN;
                s = tr_sig[idx];
                $display("[trace] cyc=%0d gnt=%0d a_rd=%b a_we=%b b_rd=%b b_we=%b ddbusy=%b ddrd=%b ddwe=%b ddrdy=%b bc=%0d beats_left=%0d",
                         tr_cyc[idx], s[9:8], s[7], s[6], s[5], s[4], s[3], s[2], s[1], s[0],
                         s[17:10], s[25:18]);
            end
        end
    endtask

    task fail_deadlock(input [127:0] tag);
        begin
            $display("[FAIL:DEADLOCK] %0s unserved > %0d cycles at cyc=%0d", tag, DEADLOCK_LIM, cyc);
            dump_trace;
            $display("RESULT: FAIL -- DEADLOCK (%0s)", tag);
            $finish;
        end
    endtask

    // ---- arb occupancy accounting (main phase deltas taken in the report) --------------
    integer cycA=0, cycB=0, cycN=0, txnA=0, txnB=0;
    integer dbg_ack=0, dbg_bdrdy=0;                    // race-free clocked cross-checks
    always @(posedge clk) begin
        case (u_arb.gnt)
            2'd1: cycA <= cycA + 1;
            2'd2: cycB <= cycB + 1;
            default: cycN <= cycN + 1;
        endcase
        if ((dd_rd | dd_we) && !dd_busy) begin        // model edge-accept (one per txn)
            if (u_arb.gnt == 2'd1) txnA <= txnA + 1;
            if (u_arb.gnt == 2'd2) txnB <= txnB + 1;
        end
        if (src_ack)  dbg_ack   <= dbg_ack + 1;       // DUT ack pulses (clocked count)
        if (gb_drdy)  dbg_bdrdy <= dbg_bdrdy + 1;     // beats delivered to the gfx agent
    end

    // =====================================================================================
    // A-side drivers
    // =====================================================================================
    // blitter fb write: rising-edge latched by vram_sdram_top; hold until fb_ack, 1-cyc gap
    task fb_write_e(input [17:0] a, input [15:0] d);
        integer w;
        begin
            fb_addr <= a; fb_wdata <= d; fb_we <= 1'b1;
            @(posedge clk);
            w = 0;
            while (fb_ack !== 1'b1) begin
                w = w + 1;
                if (w > DEADLOCK_LIM) fail_deadlock("FB-WRITE");
                @(posedge clk);
            end
            fb_we <= 1'b0;
            shadow[a] = d;
            @(posedge clk);
        end
    endtask

    // CPU 16-bit aligned field write (vb=0 => the entry HIGH bytes; vram_sdram vnew0/vnew1)
    task cpu_write16(input [27:0] wi_, input [15:0] d);
        integer w; reg [17:0] e0;
        begin
            we<=1'b1; widx<=wi_; boff<=4'd0; sz<=6'd16; wd<={16'h0,d}; videobank<=1'b0;
            req<=1'b1; @(posedge clk); req<=1'b0;
            w = 0;
            while (done !== 1'b1) begin
                w = w + 1;
                if (w > DEADLOCK_LIM) fail_deadlock("CPU-WR");
                @(posedge clk);
            end
            e0 = {wi_[16:0], 1'b0};
            shadow[e0][15:8]       = d[7:0];
            shadow[e0+18'd1][15:8] = d[15:8];
            @(posedge clk);
        end
    endtask

    task cpu_read16(input [27:0] wi_);
        integer w; reg [17:0] e0; reg [15:0] expv;
        begin
            we<=1'b0; widx<=wi_; boff<=4'd0; sz<=6'd16; wd<=32'd0; videobank<=1'b0;
            req<=1'b1; @(posedge clk); req<=1'b0;
            w = 0;
            while (done !== 1'b1) begin
                w = w + 1;
                if (w > DEADLOCK_LIM) fail_deadlock("CPU-RD");
                @(posedge clk);
            end
            e0 = {wi_[16:0], 1'b0};
            expv = {shadow[e0+18'd1][15:8], shadow[e0][15:8]};
            if (rdata[15:0] !== expv) begin
                errs_cpu = errs_cpu + 1;
                if (errs_cpu <= 20)
                    $display("[FAIL:CPU-DATA] cyc=%0d wi=%h got=%h want=%h", cyc, wi_, rdata[15:0], expv);
            end
            @(posedge clk);
        end
    endtask

    // scanout read at yunit_scanline's cadence: level-held req, drop 1 cycle after ack
    task scan_read(input [8:0] row, input [8:0] col, input integer isfill);
        integer w, lat; reg [15:0] expv;
        begin
            scan_addr <= {row, col};
            scan_req  <= 1'b1;
            w = 0;
            @(posedge clk);
            while (scan_ack !== 1'b1) begin
                w = w + 1;
                if (w > DEADLOCK_LIM) fail_deadlock("SCANOUT");
                if (w == LAT_FAIL + 1 && dl_dumped == 0) begin
                    dl_dumped = 1;
                    $display("[FAIL:DEADLINE-live] scan row=%0d col=%0d still unserved after %0d cycles (cyc=%0d) -- grant trace:",
                             row, col, LAT_FAIL, cyc);
                    dump_trace;
                end
                @(posedge clk);
            end
            expv = shadow[{row, col}];
            if (scan_data !== expv) begin
                errs_scan = errs_scan + 1;
                if (errs_scan <= 20)
                    $display("[FAIL:SCAN-DATA] cyc=%0d row=%0d col=%0d got=%h want=%h", cyc, row, col, scan_data, expv);
            end
            lat = w + 1;
            n_scan = n_scan + 1;
            hist[(lat > 8191) ? 8191 : lat] = hist[(lat > 8191) ? 8191 : lat] + 1;
            if (lat > lat_max)   lat_max = lat;
            if (lat > LAT_TRACK) nwait500 = nwait500 + 1;
            if (lat > LAT_FAIL)  nfail_lat = nfail_lat + 1;
            if (isfill) begin
                n_fill = n_fill + 1;
                fhist[(lat > 8191) ? 8191 : lat] = fhist[(lat > 8191) ? 8191 : lat] + 1;
                if (lat > flat_max) flat_max = lat;
            end
            scan_req <= 1'b0;
            @(posedge clk);
        end
    endtask

    // ---- blitter fb writer process: draws into the NON-displayed page continuously -----
    integer wrow, wcol, wcnt;
    reg [17:0] we_;
    initial begin
        wait (run_writers == 1);
        wrow = 0; wcol = 0; wcnt = 0;
        while (run_writers == 1) begin
            we_ = {ndbase + wrow[8:0], wcol[8:0]};
            fb_write_e(we_, wcnt[15:0] ^ vpat(we_));
            n_fb = n_fb + 1;
            wcnt = wcnt + 1;
            wcol = wcol + 1;
            if (wcol == 400) begin
                wcol = 0;
                wrow = (wrow == 239) ? 0 : wrow + 1;
            end
        end
        fb_we <= 1'b0;
    end

    // ---- CPU field-op process: sparse write/read pairs in rows 240..253 of the nd page --
    integer ccnt;
    reg [17:0] ce0; reg [27:0] cwi;
    initial begin
        wait (run_writers == 1);
        ccnt = 0;
        while (run_writers == 1) begin
            repeat (1500) @(posedge clk);
            if (run_writers == 1) begin
                ce0 = {ndbase + 9'd240 + 9'((ccnt % 14)), ccnt[7:0], 1'b0};  // even col 0..510
                cwi = {10'd0, ce0[17:1]};                                // wi = entry>>1
                cpu_write16(cwi, ccnt[15:0] ^ 16'h9E37);
                repeat (50) @(posedge clk);
                cpu_read16(cwi);
                n_cpu = n_cpu + 1;
                ccnt = ccnt + 1;
            end
        end
    end

    // =====================================================================================
    // B-side driver: wolf_dma big-blit cadence — src_req LEVEL-held, addr advances on ack
    // (sequential byte runs of 64 with stride jumps, wrapped in the 512KB preload image)
    // =====================================================================================
    integer gfx_en;
    integer ga, gseq, gw;
    initial begin
        gfx_en = $test$plusargs("nogfx") ? 0 : 1;
        if (gfx_en) begin
            wait (run_writers == 1);
            ga = 0; gseq = 0;
            src_req <= 1'b1;
            while (run_writers == 1) begin
                src_addr <= ga[31:0];
                @(posedge clk);
                gw = 0;
                while (src_ack !== 1'b1) begin
                    gw = gw + 1;
                    if (gw > DEADLOCK_LIM) fail_deadlock("GFX-SRC");
                    @(posedge clk);
                end
                if (src_data !== gfx_pat(ga[31:0])) begin
                    errs_gfx = errs_gfx + 1;
                    if (errs_gfx <= 20)
                        $display("[FAIL:GFX-DATA] cyc=%0d addr=%h got=%h want=%h",
                                 cyc, ga[31:0], src_data, gfx_pat(ga[31:0]));
                end
                gfx_reads = gfx_reads + 1;
                if (gw + 1 > gmax) gmax = gw + 1;
                gseq = gseq + 1;
                if (gseq % 64 == 0) ga = (ga + 32'h0002_4F31) & 32'h0007_FFFF;  // stride jump
                else                ga = (ga + 1) & 32'h0007_FFFF;
            end
            src_req <= 1'b0;
        end
    end

    // =====================================================================================
    // main sequence: reset -> preload -> frames -> sweeps -> report
    // =====================================================================================
    integer nframes;
    integer i, f, l, c, gi, gj;
    integer line_start, line_end, svc, fills0;
    reg [8:0]  dbase, srow;
    reg [63:0] g64, beat;
    reg [15:0] dv;
    integer cum, p50, p99, fp50, fp99;
    integer m_cycA0, m_cycB0, m_cycN0, m_txnA0, m_txnB0, m_cyc0;
    integer fail;

    initial begin
        if (!$value$plusargs("frames=%d", nframes)) nframes = 10;
        for (i = 0; i < 8192; i = i + 1) begin hist[i] = 0; fhist[i] = 0; end
        for (i = 0; i < VRAMW; i = i + 1) shadow[i] = 16'd0;

        rst = 1; sdram_por = 1;
        repeat (6) @(negedge clk);
        rst = 0; sdram_por = 0;
        repeat (4) @(negedge clk);

        // GFX preload: directly into the model's mem (the gfx ROM is download-time data;
        // its write path has its own e2e gate — here it is the READ image under contention)
        for (gi = 0; gi < GFX_BEATS; gi = gi + 1) begin
            for (gj = 0; gj < 8; gj = gj + 1) g64[8*gj +: 8] = gfx_pat(gi*8 + gj);
            u_ddrm.mem[GFX_OFF + gi] = g64;
        end
        $display("[tb] gfx image preloaded: %0d beats at model offset %h", GFX_BEATS, GFX_OFF);

        // VRAM preload THROUGH THE A SIDE (real RMW/forwarding path): rows 0..509 pattern
        // (+preload_rows=N shrinks it for fast debug probes — the shadow stays exact
        //  either way, unpreloaded rows are all-0 in both shadow and model)
        if (!$value$plusargs("preload_rows=%d", i)) i = 510;
        $display("[tb] preloading VRAM rows 0..%0d via A-side fb writes (this is the long part)...", i-1);
        for (l = 0; l < i; l = l + 1)
            for (c = 0; c < 512; c = c + 1)
                fb_write_e({l[8:0], c[8:0]}, vpat({l[8:0], c[8:0]}));
        repeat (600) @(posedge clk);          // drain the last posted write
        $display("[tb] preload done at cyc=%0d (ddr model err=%0d)", cyc, derr);

        // main phase
        m_cycA0 = cycA; m_cycB0 = cycB; m_cycN0 = cycN;
        m_txnA0 = txnA; m_txnB0 = txnB; m_cyc0 = cyc;
        run_writers = 1;
        for (f = 0; f < nframes; f = f + 1) begin
            dbase  = f[0] ? 9'd256 : 9'd0;    // displayed page this frame
            ndbase = f[0] ? 9'd0   : 9'd256;  // writers draw here (flip at vblank start)
            line_end = cyc + LINES_VBL*LINE_CYC;          // vblank first (models the flip)
            while (cyc < line_end) @(posedge clk);
            fills0 = flat_max;
            for (l = 0; l < LINES_ACT; l = l + 1) begin
                line_start = cyc;
                srow = dbase + l[8:0];
                for (c = 0; c < NCOL; c = c + 1)
                    scan_read(srow, c[8:0], (c == 0));
                svc = cyc - line_start;
                if (svc > svc_max) svc_max = svc;
                if (svc > LINE_CYC) begin
                    overruns = overruns + 1;
                    if (overruns <= 10)
                        $display("[FAIL:DEADLINE-overrun] frame=%0d line=%0d row-service=%0d > %0d budget",
                                 f, l, svc, LINE_CYC);
                end
                while (cyc < line_start + LINE_CYC) @(posedge clk);
            end
            $display("[tb] frame %0d done cyc=%0d: fill_max=%0d svc_max=%0d gfx_reads=%0d fb=%0d cpu=%0d scan_errs=%0d gfx_errs=%0d",
                     f, cyc, flat_max, svc_max, gfx_reads, n_fb, n_cpu, errs_scan, errs_gfx);
        end
        run_writers = 0;
        repeat (2500) @(posedge clk);         // let in-flight ops + posted writes drain

        // ---- END SWEEP 1: whole VRAM window in the model vs shadow (4:1 packing) -------
        for (i = 0; i < VRAMW; i = i + 1) begin
            beat = u_ddrm.mem[i >> 2];
            case (i[1:0])
                2'd0: dv = beat[15:0];  2'd1: dv = beat[31:16];
                2'd2: dv = beat[47:32]; default: dv = beat[63:48];
            endcase
            if (dv !== shadow[i]) begin
                errs_sweepv = errs_sweepv + 1;
                if (errs_sweepv <= 20)
                    $display("[FAIL:SWEEP-VRAM] entry %h: ddr=%h shadow=%h (beat %h lane %0d) -- cross-talk or lost write",
                             i[17:0], dv, shadow[i], beat, i[1:0]);
            end
        end
        // ---- END SWEEP 2: whole gfx window vs the preload (VRAM->GFX cross-talk) -------
        for (gi = 0; gi < GFX_BEATS; gi = gi + 1) begin
            for (gj = 0; gj < 8; gj = gj + 1) g64[8*gj +: 8] = gfx_pat(gi*8 + gj);
            if (u_ddrm.mem[GFX_OFF + gi] !== g64) begin
                errs_sweepg = errs_sweepg + 1;
                if (errs_sweepg <= 20)
                    $display("[FAIL:SWEEP-GFX] beat %h: ddr=%h want=%h -- VRAM traffic clobbered the gfx image",
                             gi, u_ddrm.mem[GFX_OFF + gi], g64);
            end
        end

        // ---- percentiles ----------------------------------------------------------------
        cum = 0; p50 = -1; p99 = -1;
        for (i = 0; i <= 8191; i = i + 1) begin
            cum = cum + hist[i];
            if (p50 < 0 && cum*2   >= n_scan)    p50 = i;
            if (p99 < 0 && cum*100 >= n_scan*99) p99 = i;
        end
        cum = 0; fp50 = -1; fp99 = -1;
        for (i = 0; i <= 8191; i = i + 1) begin
            cum = cum + fhist[i];
            if (fp50 < 0 && cum*2   >= n_fill)    fp50 = i;
            if (fp99 < 0 && cum*100 >= n_fill*99) fp99 = i;
        end

        $display("[stat] mode=%0s frames=%0d", gfx_en ? "CONTENTION(A+B)" : "CONTROL(B-idle)", nframes);
        $display("[stat] scan reqs=%0d  lat p50=%0d p99=%0d max=%0d  (budget/line=%0d, FAIL>%0d, WARN>%0d)",
                 n_scan, p50, p99, lat_max, LINE_CYC, LAT_FAIL, LAT_WARN);
        $display("[stat] row fills=%0d  fill-lat p50=%0d p99=%0d max=%0d", n_fill, fp50, fp99, flat_max);
        $display("[stat] waits>%0d: %0d   lat>%0d: %0d   line-service max=%0d  overruns(> %0d)=%0d",
                 LAT_TRACK, nwait500, LAT_FAIL, nfail_lat, svc_max, LINE_CYC, overruns);
        $display("[stat] main-phase arb occupancy: A=%0d B=%0d idle=%0d cycles (of %0d); txns A=%0d B=%0d",
                 cycA-m_cycA0, cycB-m_cycB0, cycN-m_cycN0, cyc-m_cyc0, txnA-m_txnA0, txnB-m_txnB0);
        $display("[stat] traffic: fb writes=%0d cpu op-pairs=%0d gfx byte reads=%0d (gfx max lat=%0d)",
                 n_fb, n_cpu, gfx_reads, gmax);
        $display("[stat] gfx path: src_ack pulses=%0d, DDR beats to gfx agent=%0d (line-cache hit ratio %0d%%)",
                 dbg_ack, dbg_bdrdy, (dbg_ack > 0) ? (100 - (100*(dbg_bdrdy/4))/((dbg_ack==0)?1:dbg_ack)) : 0);
        $display("[stat] data errs: scan=%0d gfx=%0d cpu=%0d sweep_vram=%0d sweep_gfx=%0d  ddr-protocol errs=%0d",
                 errs_scan, errs_gfx, errs_cpu, errs_sweepv, errs_sweepg, derr);

        fail = 0;
        if (errs_scan  != 0) begin fail = 1; $display("[verdict] FAIL DATA: scanout returned wrong VRAM data (stale/cross-talk)"); end
        if (errs_gfx   != 0) begin fail = 1; $display("[verdict] FAIL DATA: gfx byte reads corrupted under contention"); end
        if (errs_cpu   != 0) begin fail = 1; $display("[verdict] FAIL DATA: CPU field read-back mismatch"); end
        if (errs_sweepv!= 0) begin fail = 1; $display("[verdict] FAIL DATA: VRAM end-sweep mismatch (lost/clobbered writes)"); end
        if (errs_sweepg!= 0) begin fail = 1; $display("[verdict] FAIL DATA: gfx image clobbered (VRAM->GFX cross-talk)"); end
        if (derr       != 0) begin fail = 1; $display("[verdict] FAIL PROTOCOL: %0d Avalon violations (cmd mutated during BUSY / region)", derr); end
        if (lat_max > LAT_FAIL) begin fail = 1; $display("[verdict] FAIL DEADLINE: max scan latency %0d > %0d", lat_max, LAT_FAIL); end
        if (overruns != 0)      begin fail = 1; $display("[verdict] FAIL DEADLINE: %0d line(s) overran the %0d-cycle budget", overruns, LINE_CYC); end

        if (fail) begin
            if (dl_dumped == 0) dump_trace;
            $display("RESULT: FAIL -- see [FAIL:*] signatures above");
        end
        else if (lat_max > LAT_WARN)
            $display("RESULT: PASS (WARN: max scan latency %0d > %0d)", lat_max, LAT_WARN);
        else
            $display("RESULT: PASS -- arb serves scanout deadline + zero data/protocol errors under concurrent GFX load");
        $finish;
    end

    // debug probe: +dumpat=N dumps the arb signal-change trace once cyc reaches N
    integer dumpat;
    initial begin
        if ($value$plusargs("dumpat=%d", dumpat)) begin
            wait (cyc >= dumpat);
            $display("[probe] trace dump at cyc=%0d", cyc);
            dump_trace;
        end
    end

    initial begin
        #600_000_000;
        $display("RESULT: FAIL -- GLOBAL TIMEOUT");
        $finish;
    end
endmodule
`default_nettype wire
