// tb_vram_ddr_xdiff.sv — P1 increment-1 gate: CROSS-DIFF the DDR3 VRAM subsystem against the
// PROVEN SDRAM-backed vram_sdram_top. Drives IDENTICAL CPU-RMW / blitter-fb / autoerase
// stimulus into both; asserts (a) every CPU read returns bit-identical rdata, and (b) the two
// backing memories are bit-exact after accounting for the 4:1 packing (SDRAM: mem[entry]; DDR3:
// mem[entry>>2][16*(entry&3)+:16]). This is a DUAL-BACKING cross-diff (the SDRAM path is already
// proven) so it kills packing/lane/byte-enable bugs. Runs at two DDR3 latency profiles.
//   iverilog -g2012 -o x.vvp rtl/yunit/vram_sdram.sv rtl/yunit/vram_sdram_top.sv \
//     rtl/sdram/stv_vram_ddr_agent.sv rtl/sdram/stv_vram_ddr_top.sv sim/sdram_model.sv \
//     sim/ddr3_avalon_model.sv sim/tb_vram_ddr_xdiff.sv && vvp x.vvp
`timescale 1ns/1ps
`default_nettype none
module tb_vram_ddr_xdiff;
    localparam int VRAMW = 32'h40000;
    localparam [28:0] DDRB = 29'h6400000;

    reg clk = 0; always #5 clk = ~clk;
    reg rst = 1, sdram_por = 1;

    // ---- shared accessor stimulus (driven identically to both subsystems) ----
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
    reg         erase_start = 0;
    reg  [8:0]  erase_row0 = 0;
    reg  [9:0]  erase_lines = 0;
    reg  [7:0]  cfg_busy = 8'd2, cfg_rlat = 8'd3;
    reg  [7:0]  cfg_maxburst = 8'd0, cfg_gapevery = 8'd0;   // 0/0 = gapless (old); set to model real f2sdram
    reg         cfg_ignore_be = 1'b0;                       // 1 = model silicon that drops per-byte BE on 1-beat writes
    reg  [7:0]  cfg_write_lat = 8'd0;                        // >0 = model POSTED writes (accepted before committed)

    // ---- SDRAM golden: vram_sdram_top <-> sdram_model ----
    wire [31:0] s_rdata; wire s_done, s_fb_ack, s_erase_busy;
    wire [15:0] s_scan_data; wire s_scan_ack;
    wire [20:0] s_sd_addr; wire [15:0] s_sd_din; wire [1:0] s_sd_be; wire s_sd_rd, s_sd_wr;
    wire [15:0] s_sd_dout; wire s_sd_ack;
    vram_sdram_top #(.VRAMW(VRAMW), .SD_AW(21), .VRAM_BASE(21'd0)) u_golden (
        .clk(clk), .rst(rst), .req(req), .we(we), .widx(widx), .boff(boff), .sz(sz), .wd(wd),
        .videobank(videobank), .dma_palette(dma_palette), .rdata(s_rdata), .done(s_done),
        .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(s_fb_ack),
        .erase_start(erase_start), .erase_row0(erase_row0), .erase_lines(erase_lines), .erase_busy(s_erase_busy),
        .scan_req(1'b0), .scan_addr(18'd0), .scan_data(s_scan_data), .scan_ack(s_scan_ack),
        .sd_addr(s_sd_addr), .sd_din(s_sd_din), .sd_be(s_sd_be), .sd_rd(s_sd_rd), .sd_wr(s_sd_wr),
        .sd_dout(s_sd_dout), .sd_ack(s_sd_ack) );
    sdram_model #(.AW(21), .LATENCY(3)) u_sdr (
        .clk(clk), .rst(rst), .addr(s_sd_addr), .din(s_sd_din), .be(s_sd_be),
        .rd(s_sd_rd), .wr(s_sd_wr), .dout(s_sd_dout), .ack(s_sd_ack) );

    // ---- DDR3: stv_vram_ddr_top <-> ddr3_avalon_model ----
    wire [31:0] d_rdata; wire d_done, d_fb_ack, d_wr_busy, d_erase_busy;
    wire [15:0] d_scan_data; wire d_scan_ack;
    reg  d_scan_req = 0; reg [17:0] d_scan_addr = 0;
    wire [28:0] d_addr; wire [7:0] d_burst; wire d_rd, d_we; wire [63:0] d_din; wire [7:0] d_be;
    wire d_busy; wire [63:0] d_dout; wire d_dout_ready; wire [31:0] d_err;
    stv_vram_ddr_top #(.VRAMW(VRAMW), .VRAM_DDR_BASE(DDRB)) u_ddr (
        .clk(clk), .rst(rst), .sdram_por(sdram_por),
        .req(req), .we(we), .widx(widx), .boff(boff), .sz(sz), .wd(wd),
        .videobank(videobank), .dma_palette(dma_palette), .rdata(d_rdata), .done(d_done),
        .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(d_fb_ack), .wr_busy(d_wr_busy),
        .erase_start(erase_start), .erase_row0(erase_row0), .erase_lines(erase_lines), .erase_busy(d_erase_busy),
        .scan_req(d_scan_req), .scan_addr(d_scan_addr), .scan_data(d_scan_data), .scan_ack(d_scan_ack),
        .ddram_addr(d_addr), .ddram_burstcnt(d_burst), .ddram_rd(d_rd), .ddram_we(d_we),
        .ddram_din(d_din), .ddram_be(d_be),
        .ddram_busy(d_busy), .ddram_dout(d_dout), .ddram_dout_ready(d_dout_ready) );
    ddr3_avalon_model #(.BASE(DDRB), .SW(18)) u_ddrm (
        .clk(clk), .rst(sdram_por), .addr(d_addr), .burstcnt(d_burst), .rd(d_rd), .we(d_we),
        .din(d_din), .be(d_be), .busy(d_busy), .dout(d_dout), .dout_ready(d_dout_ready),
        .cfg_busy(cfg_busy), .cfg_rlat(cfg_rlat),
        .cfg_maxburst(cfg_maxburst), .cfg_gapevery(cfg_gapevery),
        .cfg_ignore_be(cfg_ignore_be), .cfg_write_lat(cfg_write_lat), .err_count(d_err) );

    integer tb_err = 0;
    integer c_burst_count = 0, burst_before = 0, burst_guard_block_cycles = 0;
    reg c_burst_q = 0;
    always @(posedge clk) begin
        c_burst_q <= u_ddr.c_is_burst;
        if (u_ddr.c_is_burst && !c_burst_q) c_burst_count <= c_burst_count + 1;
        // Count cycles where the pending C RMW read is otherwise issuable but the posted-range
        // hazard keeps L2 idle. An immediate request can contribute at most one pre-NBA sample,
        // so requiring several cycles below cannot false-pass on ordinary request registration.
        if (!rst && u_ddr.c_start && !u_ddr.c_wr && u_ddr.c_posted_hazard &&
            u_ddr.ls == 2'd0 && !u_ddr.tst_busy && !u_ddr.b_start && !u_ddr.a_rmw_lock)
            burst_guard_block_cycles = burst_guard_block_cycles + 1;
    end

    // latch each subsystem's rdata on its done (they complete at different times)
    reg s_seen, d_seen; reg [31:0] s_rd_l, d_rd_l; reg clr = 0;
    always @(posedge clk) begin
        if (clr) begin s_seen<=0; d_seen<=0; end
        else begin
            if (s_done) begin s_seen<=1; s_rd_l<=s_rdata; end
            if (d_done) begin d_seen<=1; d_rd_l<=d_rdata; end
        end
    end

    // CPU field op driven to BOTH; for reads, compare the returned rdata
    task cpu_op(input _we, input [27:0] _widx, input [3:0] _boff, input [5:0] _sz,
                input [31:0] _wd, input _vb, input [15:0] _pal);
        begin
            @(negedge clk); clr=1; @(negedge clk); clr=0;
            we=_we; widx=_widx; boff=_boff; sz=_sz; wd=_wd; videobank=_vb; dma_palette=_pal;
            @(negedge clk); req=1; @(negedge clk); req=0;
            wait (s_seen && d_seen);
            if (!_we && (s_rd_l !== d_rd_l)) begin
                tb_err=tb_err+1;
                $display("[xdiff] CPU-READ MISMATCH widx=%h boff=%0d sz=%0d vb=%0d: golden=%h ddr=%h",
                         _widx, _boff, _sz, _vb, s_rd_l, d_rd_l);
            end
            @(negedge clk);
        end
    endtask

    task fb_write(input [17:0] a, input [15:0] d);
        begin
            @(negedge clk); fb_addr=a; fb_wdata=d; fb_we=1;
            @(negedge clk); fb_we=0;
            fork
                wait (s_fb_ack);
                wait (d_fb_ack);
            join                                      // acks may pulse in either order
            repeat (4) @(negedge clk);
        end
    endtask

    task fb_drain;
        begin
            do @(negedge clk); while (d_wr_busy);
            repeat (2) @(negedge clk);
        end
    endtask

    task autoerase(input [8:0] row0, input [9:0] lines);
        begin
            @(negedge clk); erase_row0=row0; erase_lines=lines; erase_start=1;
            @(negedge clk); erase_start=0;
            wait (s_erase_busy); wait (!s_erase_busy);
            wait (!d_erase_busy);
            repeat (4) @(negedge clk);
        end
    endtask

    // direct backing-memory cross-diff for one entry (packing-aware)
    task chk_entry(input [17:0] e);
        reg [15:0] sv, dv; reg [63:0] beat;
        begin
            sv   = u_sdr.mem[e];
            beat = u_ddrm.mem[e[17:2]];         // beat = entry>>2 (window-local index == entry>>2 since offset math matches)
            case (e[1:0])
                2'd0: dv = beat[15:0];
                2'd1: dv = beat[31:16];
                2'd2: dv = beat[47:32];
                default: dv = beat[63:48];
            endcase
            if (sv !== dv) begin
                tb_err=tb_err+1;
                $display("[xdiff] MEM MISMATCH entry %h: golden=%h ddr=%h (beat %h lane %0d)", e, sv, dv, beat, e[1:0]);
            end
        end
    endtask

    // DDR3-direct entry check against an EXPLICIT expected value (golden-independent — used after a
    // core-rst pulse, which resets the golden's SDRAM model but NOT the DDR3 agent/mem on sdram_por).
    task chk_entry_val(input [17:0] e, input [15:0] expv);
        reg [15:0] dv; reg [63:0] beat;
        begin
            beat = u_ddrm.mem[e[17:2]];
            case (e[1:0])
                2'd0: dv = beat[15:0];  2'd1: dv = beat[31:16];
                2'd2: dv = beat[47:32]; default: dv = beat[63:48];
            endcase
            if (dv !== expv) begin
                tb_err=tb_err+1;
                $display("[xdiff] RESET-RMW MISMATCH entry %h: ddr=%h (want %h, beat %h lane %0d)", e, dv, expv, beat, e[1:0]);
            end
        end
    endtask

    // SPLIT-RESET SMOKE TEST ([[lessons_gate_fsm_not_output]]): pulse core rst while a scanout burst
    // is draining inside the agent (agent runs on sdram_por, so it keeps going while A/B/L2 snap to
    // IDLE on rst), then issue an A-side RMW write. Proves the subsystem RECOVERS cleanly across the
    // rst-vs-sdram_por seam: the write lands, the neighbor lane is preserved, no oracle protocol
    // violation, no hang. NOTE: this does NOT by itself force the L2 accept-while-agent-busy window
    // (the L_DONE bubble + latencies drain the orphaned burst first in this harness — verified: the
    // L2-accept-while-busy trigger never fires here), so the L2 !tst_busy acceptance guard is
    // correct-by-construction DEFENSIVE hardening for silicon timing, not proven load-bearing by this
    // gate. The gate's value is that the reset path recovers with no corruption/hang.
    task reset_mid_burst_write;
        integer eb;
        begin
            eb = d_err;
            cfg_ignore_be = 1'b1; cfg_maxburst = 8'd0; cfg_gapevery = 8'd0;
            fb_write(18'h1800, 16'h7777);                    // neighbor: beat 0x600 lane 0
            fb_drain();                                      // fb_ack is combiner-accept, not DDR commit
            @(negedge clk); d_scan_addr = 18'd0; d_scan_req = 1;  // scanout MISS on row 0 -> 32-beat sub-burst
            repeat (6) @(negedge clk);                       // burst in flight, agent tst_busy=1
            rst = 1; @(negedge clk); @(negedge clk); rst = 0; // core rst pulse (sdram_por stays 0)
            @(negedge clk); d_scan_req = 0;
            repeat (2) @(negedge clk);
            fb_write(18'h1801, 16'h8888);                    // RMW write lane 1 -> must preserve lane 0
            fb_drain();
            chk_entry_val(18'h1800, 16'h7777);               // neighbor survived reset + RMW
            chk_entry_val(18'h1801, 16'h8888);               // the write actually landed
            if (d_err !== eb) begin tb_err=tb_err+1; $display("[xdiff] FAIL: oracle violation across reset-mid-burst (%0d->%0d)", eb, d_err); end
            else $display("[xdiff] split-reset smoke: recovered clean (neighbor preserved, write landed, no violation)");
            cfg_ignore_be = 1'b0;
        end
    endtask

    // scanout read via the DDR3 burst-cache; compare to the golden VRAM (u_sdr.mem[entry])
    integer sc; reg scan_wedged;
    task scan_row(input [8:0] row, input integer ncol);
        reg [17:0] e; reg [15:0] got, exp; integer g;
        begin
            for (sc=0; sc<ncol && !scan_wedged; sc=sc+1) begin
                e = {row, sc[8:0]};
                @(negedge clk); d_scan_addr = e; d_scan_req = 1;
                g = 0; while (!d_scan_ack && g < 3000) begin @(posedge clk); g = g + 1; end
                if (!d_scan_ack) begin   // WEDGE: the row-fill never completed (real f2sdram under-delivered the burst)
                    tb_err=tb_err+1; scan_wedged=1'b1;
                    $display("[xdiff] SCAN WEDGE: no scan_ack for entry %h (row %0d col %0d) in 3000 clk -- row-fill never completed", e, row, sc);
                end else begin
                    got = d_scan_data;
                    exp = u_sdr.mem[e];
                    if (got !== exp) begin
                        tb_err=tb_err+1;
                        $display("[xdiff] SCAN MISMATCH entry %h (row %0d col %0d): golden=%h ddr-scan=%h", e, row, sc, exp, got);
                    end
                end
                @(negedge clk); d_scan_req = 0;
            end
        end
    endtask

    // Retarget scanout between the 32-beat pieces of a row fill. The cache must
    // finish/tag the original row; using live scan_addr for later pieces creates
    // one cache line containing 128-pixel chunks from two different rows.
    task scan_retarget_mid_fill;
        integer b, g;
        reg [15:0] got;
        begin
            for (b=0; b<128; b=b+1) begin
                u_ddrm.mem[(10<<7)+b] = {4{(16'hA000 | b[15:0])}};
                u_ddrm.mem[(11<<7)+b] = {4{(16'hB000 | b[15:0])}};
            end

            @(negedge clk); d_scan_addr={9'd10,9'd0}; d_scan_req=1'b1;
            wait (u_ddr.bts == 3'd2 && u_ddr.fillbeat < 8'd32);
            wait (u_ddr.fillbeat >= 8'd32);
            @(negedge clk); d_scan_req=1'b0;
            @(negedge clk); d_scan_addr={9'd11,9'd0}; d_scan_req=1'b1;

            g=0;
            while (!d_scan_ack && g<5000) begin @(posedge clk); g=g+1; end
            if (!d_scan_ack) begin
                tb_err=tb_err+1;
                $display("[xdiff] RETARGET WEDGE: no row-11 ack after a mid-fill page change");
            end else begin
                got=d_scan_data;
                if (got !== 16'hB000) begin
                    tb_err=tb_err+1;
                    $display("[xdiff] RETARGET MIX: row 11 col 0=%h, expected B000 (old row chunk leaked)", got);
                end
            end
            @(negedge clk); d_scan_req=1'b0;
            repeat (4) @(negedge clk);
        end
    endtask

    integer i;
    task run_suite(input [127:0] tag);
        begin
            // CPU writes: mix of sizes / offsets / videobank, then read them back (compared inside cpu_op)
            cpu_op(1'b1, 28'h00100, 4'd0,  6'd16, 32'h0000BEEF, 1'b0, 16'h0000);
            cpu_op(1'b0, 28'h00100, 4'd0,  6'd16, 32'h0,        1'b0, 16'h0000);
            cpu_op(1'b1, 28'h00101, 4'd4,  6'd8,  32'h000000A5, 1'b0, 16'h0000);
            cpu_op(1'b0, 28'h00101, 4'd4,  6'd8,  32'h0,        1'b0, 16'h0000);
            cpu_op(1'b1, 28'h00120, 4'd0,  6'd32, 32'hDEADBEEF, 1'b0, 16'h0000);
            cpu_op(1'b0, 28'h00120, 4'd0,  6'd32, 32'h0,        1'b0, 16'h0000);
            cpu_op(1'b1, 28'h00140, 4'd8,  6'd16, 32'h00001234, 1'b1, 16'hAB00);  // videobank=1 (palette fold)
            cpu_op(1'b0, 28'h00140, 4'd8,  6'd16, 32'h0,        1'b1, 16'h0000);
            cpu_op(1'b1, 28'h001FF, 4'd12, 6'd8,  32'h0000005A, 1'b0, 16'h0000);
            cpu_op(1'b0, 28'h001FF, 4'd12, 6'd8,  32'h0,        1'b0, 16'h0000);

            // blitter fb writes (full 16-bit words)
            fb_write(18'h00200, 16'hCAFE);
            fb_write(18'h00201, 16'h1234);
            fb_write(18'h00203, 16'hF00D);   // lane 3 of a beat

            // autoerase a few rows (row-copy sweep)
            autoerase(9'd4, 10'd3);

            // direct memory cross-diff over the touched entries + the autoerased rows' cols
            for (i=0; i<8; i=i+1) chk_entry(18'h00100 + i[17:0]);
            for (i=0; i<4; i=i+1) chk_entry(18'h00120 + i[17:0]);
            chk_entry(18'h00140); chk_entry(18'h00141); chk_entry(18'h001FF);
            chk_entry(18'h00200); chk_entry(18'h00201); chk_entry(18'h00203);
            for (i=0; i<512; i=i+64) begin
                chk_entry({9'd4, i[8:0]}); chk_entry({9'd5, i[8:0]}); chk_entry({9'd6, i[8:0]});
            end
            $display("[xdiff] %0s: suite done (errors so far=%0d, ddr_model_err=%0d)", tag, tb_err, d_err);
        end
    endtask

    initial begin
        rst=1; sdram_por=1; repeat (6) @(negedge clk); rst=0; sdram_por=0; repeat (4) @(negedge clk);

        cfg_busy=8'd2; cfg_rlat=8'd3; run_suite("lat{2,3}");
        // second pass at a different latency profile (writes accumulate; still must match golden)
        cfg_busy=8'd6; cfg_rlat=8'd6; run_suite("lat{6,6}");

        // ---- FAITHFUL f2sdram profile for scanout: cap bursts at 32 (NS-proven) + refresh gaps.
        // The current 128-beat row-fill UNDER-DELIVERS under a 32-beat cap -> must NOT wedge after
        // the sub-burst fix. (Before the fix this SCAN WEDGEs, reproducing the cab symptom.)
        cfg_maxburst = 8'd32; cfg_gapevery = 8'd7; scan_wedged = 1'b0;
        // scanout via the row-burst cache: row 0 (all cols incl. the CPU writes), row 1 (fb
        // writes), row 4 (autoerased). First col of each row = miss->row burst; rest hit.
        scan_row(9'd0, 512);
        scan_row(9'd1, 16);
        scan_row(9'd4, 16);
        // re-scan row 0 to prove the cache re-fills correctly after intervening rows
        scan_row(9'd0, 8);
        $display("[xdiff] scanout burst-cache: rows scanned (errors so far=%0d)", tb_err);

        // ---- WRITE-SIDE BE-DROP ROBUSTNESS (the cab white/purple root cause) -------------------
        // Model a silicon f2h_sdram1 that IGNORES per-byte write-enables on a single-beat write
        // (cfg_ignore_be=1). Each VRAM entry write is a masked 1-beat write into a beat SHARED by 4
        // entries; if BE is dropped, every write clobbers its 3 neighbor entries to 0. Drive SPARSE-
        // lane writes (individual entries of a beat) into BOTH backings and cross-diff against the
        // BE-correct SDRAM golden. PRE read-modify-write-fix this MISMATCHES (reproduces the cab
        // garbage); the RMW write fix (read beat -> merge lane -> write full beat, be=FF) makes the
        // DDR3 path immune to BE-drop so it matches the golden again.
        cfg_ignore_be = 1'b1; cfg_maxburst = 8'd0; cfg_gapevery = 8'd0; scan_wedged = 1'b0;
        // four entries sharing one beat (row 8, cols 0..3), written one lane at a time
        fb_write(18'h1000, 16'h1111); fb_write(18'h1001, 16'h2222);
        fb_write(18'h1002, 16'h3333); fb_write(18'h1003, 16'h4444);
        // partial beat: write lanes 0 and 2, then lane 1 -> must not disturb 0/2
        fb_write(18'h1010, 16'hAAAA); fb_write(18'h1012, 16'hCCCC); fb_write(18'h1011, 16'hBBBB);
        fb_drain();
        for (i=0;i<4;i=i+1) chk_entry(18'h1000 + i[17:0]);
        chk_entry(18'h1010); chk_entry(18'h1011); chk_entry(18'h1012);
        scan_row(9'd8, 20);   // end-to-end through the real scanout read path too
        $display("[xdiff] BE-drop robustness (cfg_ignore_be=1): checked (errors so far=%0d)", tb_err);
        cfg_ignore_be = 1'b0;

        // ---- POSTED-WRITE hazard = the cab "RAM CHIPS BAD" VRAM-test failure --------------------
        // The real f2h_sdram1 ACCEPTS a write before it commits (cfg_write_lat>0), so a per-entry RMW
        // that re-reads the shared beat for the next entry gets STALE data and clobbers the neighbor.
        // The VRAM test writes all 4 entries of every beat back-to-back = this exact pattern. The
        // A-side write/read FORWARDING must make same-beat accesses immune (merge the local copy,
        // never re-read DDR). Mutation coverage: force fwd_hit=0 in stv_vram_ddr_top and this FAILS.
        cfg_write_lat = 8'd200; cfg_maxburst = 8'd0; cfg_gapevery = 8'd0;   // latency > the write spacing
        fb_write(18'h1400, 16'hA1A1); fb_write(18'h1401, 16'hB2B2);   // 4 entries of one beat,
        fb_write(18'h1402, 16'hC3C3); fb_write(18'h1403, 16'hD4D4);   // written back-to-back (posted)
        fb_drain();                                                     // wait until the bridge accepts the combined beat
        repeat (240) @(negedge clk);                                   // let the posted write commit
        chk_entry_val(18'h1400, 16'hA1A1); chk_entry_val(18'h1401, 16'hB2B2);
        chk_entry_val(18'h1402, 16'hC3C3); chk_entry_val(18'h1403, 16'hD4D4);
        $display("[xdiff] posted-write forwarding (cfg_write_lat=200): checked (errors so far=%0d)", tb_err);
        cfg_write_lat = 8'd0;

        // ---- CROSS-WRITER POSTING: A-side and C-side partial updates share one DDR beat ---------
        // Local same-writer forwarding is insufficient when CPU/autoerase and the blitter touch
        // adjacent lanes before the previous full-beat RMW write lands.
        cfg_write_lat=8'd255; cfg_rlat=8'd6; cfg_maxburst=8'd32; cfg_gapevery=8'd0;
        u_sdr.mem[18'h1500]=16'h0101; u_sdr.mem[18'h1501]=16'h0202;
        u_sdr.mem[18'h1502]=16'h0303; u_sdr.mem[18'h1503]=16'h0404;
        u_ddrm.mem[18'h1500>>2]={16'h0404,16'h0303,16'h0202,16'h0101};
        cpu_op(1'b1,28'h00A80,4'd0,6'd8,32'h000000A1,1'b0,16'h0000);
        if (!u_ddr.fwd_valid || u_ddr.fwd_addr[16:0] != (18'h1500>>2)) begin
            tb_err=tb_err+1;
            $display("[xdiff] A->C setup failed: A forward valid=%b beat=%h want=%h",
                     u_ddr.fwd_valid,u_ddr.fwd_addr[16:0],(18'h1500>>2));
        end
        fb_write(18'h1501,16'hB2B2); fb_drain();
        // Once C consumes A's forward, C must retain ownership for another partial
        // update before DDR commits; otherwise the second update restores stale lanes.
        fb_write(18'h1502,16'hC3C3); fb_drain();
        repeat (300) @(negedge clk);
        chk_entry_val(18'h1500,16'hA101); chk_entry_val(18'h1501,16'hB2B2);
        chk_entry_val(18'h1502,16'hC3C3); chk_entry_val(18'h1503,16'h0404);

        u_sdr.mem[18'h1510]=16'h1111; u_sdr.mem[18'h1511]=16'h2222;
        u_sdr.mem[18'h1512]=16'h3333; u_sdr.mem[18'h1513]=16'h4444;
        u_ddrm.mem[18'h1510>>2]={16'h4444,16'h3333,16'h2222,16'h1111};
        fb_write(18'h1512,16'hC3C3); fb_drain();
        if (!u_ddr.c_fwd_v || u_ddr.c_fwd_beat != (18'h1510>>2)) begin
            tb_err=tb_err+1;
            $display("[xdiff] C->A setup failed: C forward valid=%b beat=%h want=%h",
                     u_ddr.c_fwd_v,u_ddr.c_fwd_beat,(18'h1510>>2));
        end
        cpu_op(1'b1,28'h00A89,4'd8,6'd8,32'h000000D4,1'b0,16'h0000);
        repeat (300) @(negedge clk);
        chk_entry_val(18'h1512,16'hC3C3); chk_entry_val(18'h1513,16'hD444);
        $display("[xdiff] cross-writer posted forwarding: checked (errors so far=%0d)",tb_err);
        cfg_write_lat=8'd0;

        // ---- PARTIAL AFTER BURSTS: tail forwarding plus retained disjoint posted ranges ----------
        // Two disjoint three-beat runs drain as consecutive C_BURSTs. The second completion must
        // widen, not replace, the first posted range. Revisit the newest tail through forwarding,
        // then revisit a non-tail beat in the older range and prove its RMW remains blocked.
        cfg_write_lat = 8'd255; cfg_busy=8'd200; cfg_maxburst = 8'd32; cfg_gapevery = 8'd0; cfg_rlat=8'd6;
        burst_before = c_burst_count;
        // Start one unrelated full-beat write under long backpressure. While C is occupied, both
        // runs accumulate in its FIFO; they then complete less than 255 cycles apart and therefore
        // genuinely overlap in the modeled posting window.
        for (i=0;i<4;i=i+1) fb_write(18'h1A00+i[17:0], 16'hA000+i[15:0]);
        for (i=0;i<12;i=i+1) fb_write(18'h1600+i[17:0], 16'hB000+i[15:0]);
        for (i=0;i<12;i=i+1) fb_write(18'h1800+i[17:0], 16'hC000+i[15:0]);
        fb_drain();
        cfg_busy=8'd2;
        if (c_burst_count < burst_before + 2) begin
            tb_err=tb_err+1;
            $display("[xdiff] PARTIAL-AFTER-BURST GATE ERROR: stimulus did not produce two C_BURSTs");
        end
        if (u_ddr.posted_base > (18'h1600 >> 2) || u_ddr.posted_last < (18'h1808 >> 2)) begin
            tb_err=tb_err+1;
            $display("[xdiff] POSTED-RANGE ERROR: disjoint older burst was forgotten (base=%h last=%h)",
                     u_ddr.posted_base,u_ddr.posted_last);
        end
        if (!u_ddr.c_fwd_v || u_ddr.c_fwd_beat != (18'h1808 >> 2)) begin
            tb_err=tb_err+1;
            $display("[xdiff] BURST-TAIL ERROR: latest tail forward beat=%h want=%h",
                     u_ddr.c_fwd_beat,(18'h1808 >> 2));
        end
        cfg_rlat=8'd6;              // revisit before the newest tail's 255-cycle commit
        fb_write(18'h1808, 16'hEEEE);
        fb_drain();
        // This older non-tail beat is not in the one-deep tail forward. Its RMW read must wait
        // behind the retained union, not just experience the normal request-registration cycle.
        burst_guard_block_cycles=0;
        fb_write(18'h1600, 16'hE111);
        fb_drain();
        if (burst_guard_block_cycles < 8) begin
            tb_err=tb_err+1;
            $display("[xdiff] BURST-GUARD ERROR: older non-tail RMW blocked only %0d cycles",
                     burst_guard_block_cycles);
        end
        repeat (300) @(negedge clk);
        chk_entry(18'h1600); chk_entry(18'h1601); chk_entry(18'h1602); chk_entry(18'h1603);
        chk_entry(18'h1808); chk_entry(18'h1809); chk_entry(18'h180A); chk_entry(18'h180B);
        $display("[xdiff] posted-burst tail forwarding + disjoint-range guard: checked (errors so far=%0d)", tb_err);
        cfg_write_lat = 8'd0; cfg_rlat=8'd6;

        // ---- WARM ROW COHERENCE: writes invalidate a previously filled scan cache row ---------
        for (i=0;i<128;i=i+1) begin
            u_ddrm.mem[(12<<7)+i]={4{16'h7100+i[15:0]}};
            u_sdr.mem[(12<<9)+(i<<2)+0]=16'h7100+i[15:0];
            u_sdr.mem[(12<<9)+(i<<2)+1]=16'h7100+i[15:0];
            u_sdr.mem[(12<<9)+(i<<2)+2]=16'h7100+i[15:0];
            u_sdr.mem[(12<<9)+(i<<2)+3]=16'h7100+i[15:0];
        end
        scan_row(9'd12,8);                  // warm rc_row=12
        cfg_write_lat=8'd200;
        fb_write({9'd12,9'd1},16'h7E57); fb_drain();
        repeat (240) @(negedge clk);
        scan_row(9'd12,8);                  // must refill, not return the warm copy
        $display("[xdiff] warm-row write invalidation: checked (errors so far=%0d)",tb_err);
        cfg_write_lat=8'd0;

        // ---- PAGE-FLIP RETARGET: a row fill may span the vblank request reset ------------------
        cfg_maxburst = 8'd32; cfg_gapevery = 8'd7;
        scan_retarget_mid_fill;
        $display("[xdiff] scan retarget coherence: checked (errors so far=%0d)", tb_err);

        // ---- RESET-MID-RMW: core rst pulse while the agent (sdram_por) drains a scanout burst ----
        // Must be LAST: the rst pulse resets the golden's SDRAM model, so only DDR3-direct checks
        // (chk_entry_val) are valid afterward. Exercises the L2 !tst_busy split-reset guard.
        reset_mid_burst_write;

        if (d_err !== 0) begin tb_err=tb_err+1; $display("[xdiff] FAIL: ddr3 oracle flagged %0d protocol violations", d_err); end
        if (tb_err == 0) $display("RESULT: PASS -- DDR3 VRAM subsystem bit-exact vs SDRAM golden (CPU RMW + fb + autoerase, 4:1 packing).");
        else             $display("RESULT: FAIL -- %0d error(s).", tb_err);
        $finish;
    end
    initial begin
        #5000000;
        $display("[xdiff] timeout state ats=%0d cst=%0d ls=%0d guard=%0d a_start=%b a_wr=%b a_lock=%b c_start=%b c_wr=%b c_busy=%b sd_rd=%b sd_wr=%b",
                 u_ddr.ats,u_ddr.cst,u_ddr.ls,u_ddr.posted_guard,u_ddr.a_start,u_ddr.a_wr,
                 u_ddr.a_rmw_lock,u_ddr.c_start,u_ddr.c_wr,u_ddr.c_busy,u_ddr.sd_rd,u_ddr.sd_wr);
        $display("RESULT: FAIL -- TIMEOUT"); $finish;
    end
endmodule
`default_nettype wire
