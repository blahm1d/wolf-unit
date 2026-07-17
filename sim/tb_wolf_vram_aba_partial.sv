// Focused framebuffer posted-write oracle.
//
// The framebuffer input is a 16-bit lane stream, while DDR stores four lanes per
// 64-bit beat.  This test drives the real stv_vram_ddr_top through the real
// wolf_ddr3_arb into ddr3_avalon_model with cfg_write_lat=255 and cfg_ignore_be=1.
// It covers two related A/B/A shapes:
//
//   * Strict partial A,B,A: A and B each flush with a sparse mask.  The second A
//     is accepted while the first A is still in the model's posted slot.  In this
//     model, B's later write acceptance commits A before A is re-read, so this
//     shape must preserve every lane even without a deep forwarding table.
//   * Posted-tail A,B,A: sparse 16-bit writes assemble two full adjacent beats in
//     descending order.  They drain as one physical burst in ascending address
//     order, making A the posted tail.  A later sparse update to another A lane
//     arrives before A lands.  Normally the combiner merges from c_fwd; if that
//     fast path is absent, the posted-range guard must defer the DDR read.  Removing
//     both protections loses the earlier accepted A lanes.
//
// Concurrent scan row fills and a second real DDR agent on arb side B make the
// first group run under both internal scanout and external-port contention.
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_vram_aba_partial;
    localparam integer VRAMW = 32'h40000;
    localparam [28:0] DDR_BASE = 29'h6400000;
    localparam integer TRACK_MAX = 9;
    localparam integer TIMEOUT_CYCLES = 200000;
    localparam [25:0] EXT_BASE = 26'h20000;

    logic clk = 1'b0;
    always #5 clk = ~clk;
    logic rst = 1'b1;
    logic sdram_por = 1'b1;
    integer cycles = 0;
    always @(posedge clk) cycles <= cycles + 1;

    // ---------------- real VRAM subsystem (arb side A) ----------------
    logic        fb_we = 1'b0;
    logic [18:0] fb_addr = 19'd0;
    logic [15:0] fb_wdata = 16'd0;
    wire         fb_ack;
    wire         wr_busy;
    wire [2:0]   dbg_cst;

    logic        scan_req = 1'b0;
    logic [18:0] scan_addr = 19'd0;
    wire [15:0]  scan_data;
    wire         scan_ack;
    wire [31:0]  unused_rdata;
    wire         unused_done;
    wire         unused_erase_busy;

    wire [28:0] va_addr;
    wire [7:0]  va_burstcnt;
    wire        va_rd, va_we;
    wire [63:0] va_din;
    wire [7:0]  va_be;
    wire        va_busy;
    wire [63:0] va_dout;
    wire        va_dout_ready;

    stv_vram_ddr_top #(
        .VRAMW(VRAMW),
        .VRAM_DDR_BASE(DDR_BASE),
        .POSTED_WRITE_GUARD(255)
    ) u_vram (
        .clk(clk), .rst(rst), .sdram_por(sdram_por),
        .req(1'b0), .we(1'b0), .widx(28'd0), .boff(4'd0), .sz(6'd0), .wd(32'd0),
        .videobank(1'b0), .dma_palette(16'd0), .rdata(unused_rdata), .done(unused_done),
        .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(fb_ack),
        .wr_busy(wr_busy), .dbg_cst(dbg_cst),
        .erase_start(1'b0), .erase_row0(9'd0), .erase_lines(10'd0),
        .erase_busy(unused_erase_busy),
        .scan_req(scan_req), .scan_addr(scan_addr), .scan_data(scan_data), .scan_ack(scan_ack),
        .ddram_addr(va_addr), .ddram_burstcnt(va_burstcnt),
        .ddram_rd(va_rd), .ddram_we(va_we), .ddram_din(va_din), .ddram_be(va_be),
        .ddram_busy(va_busy), .ddram_dout(va_dout), .ddram_dout_ready(va_dout_ready)
    );

    // ---------------- real agent providing arb side B read contention ----------------
    logic        ext_rd_req = 1'b0;
    logic [25:0] ext_addr = 26'd0;
    logic [7:0]  ext_burstcnt = 8'd1;
    wire [63:0]  ext_rdata;
    wire         ext_rd_valid;
    wire         ext_busy;
    wire [28:0]  vb_addr;
    wire [7:0]   vb_burstcnt;
    wire         vb_rd, vb_we;
    wire [63:0]  vb_din;
    wire [7:0]   vb_be;
    wire         vb_busy;
    wire [63:0]  vb_dout;
    wire         vb_dout_ready;

    stv_vram_ddr_agent #(.VRAM_DDR_BASE(DDR_BASE)) u_ext_agent (
        .clk(clk), .sdram_por(sdram_por),
        .tst_wr_req(1'b0), .tst_rd_req(ext_rd_req), .tst_addr(ext_addr),
        .tst_wdata(64'd0), .tst_be(8'hFF), .tst_burstcnt(ext_burstcnt),
        .tst_rdata(ext_rdata), .tst_rd_valid(ext_rd_valid), .tst_busy(ext_busy),
        .tst_wnext(),
        .ddram_addr(vb_addr), .ddram_burstcnt(vb_burstcnt),
        .ddram_rd(vb_rd), .ddram_we(vb_we), .ddram_din(vb_din), .ddram_be(vb_be),
        .ddram_busy(vb_busy), .ddram_dout(vb_dout), .ddram_dout_ready(vb_dout_ready)
    );

    // ---------------- real two-way arbiter and delayed posted-write model --------------
    wire [28:0] dd_addr;
    wire [7:0]  dd_burstcnt;
    wire        dd_rd, dd_we;
    wire [63:0] dd_din;
    wire [7:0]  dd_be;
    wire        dd_busy;
    wire [63:0] dd_dout;
    wire        dd_dout_ready;

    wolf_ddr3_arb u_arb (
        .clk(clk),
        .a_addr(va_addr), .a_burstcnt(va_burstcnt), .a_rd(va_rd), .a_we(va_we),
        .a_din(va_din), .a_be(va_be), .a_busy(va_busy),
        .a_dout(va_dout), .a_dout_ready(va_dout_ready),
        .b_addr(vb_addr), .b_burstcnt(vb_burstcnt), .b_rd(vb_rd), .b_we(vb_we),
        .b_din(vb_din), .b_be(vb_be), .b_busy(vb_busy),
        .b_dout(vb_dout), .b_dout_ready(vb_dout_ready),
        .ddram_addr(dd_addr), .ddram_burstcnt(dd_burstcnt),
        .ddram_rd(dd_rd), .ddram_we(dd_we), .ddram_din(dd_din), .ddram_be(dd_be),
        .ddram_busy(dd_busy), .ddram_dout(dd_dout), .ddram_dout_ready(dd_dout_ready)
    );

    wire [31:0] model_errors;
    logic [7:0] cfg_busy = 8'd4;
    ddr3_avalon_model #(.BASE(DDR_BASE), .SW(18), .INIT_MEM(0)) u_ddrm (
        .clk(clk), .rst(sdram_por),
        .addr(dd_addr), .burstcnt(dd_burstcnt), .rd(dd_rd), .we(dd_we),
        .din(dd_din), .be(dd_be), .busy(dd_busy),
        .dout(dd_dout), .dout_ready(dd_dout_ready),
        .cfg_busy(cfg_busy), .cfg_rlat(8'd6),
        .cfg_maxburst(8'd32), .cfg_gapevery(8'd7),
        .cfg_ignore_be(1'b1), .cfg_write_lat(8'd255),
        .err_count(model_errors)
    );

    // ---------------- accepted-lane scoreboard -----------------------------------------
    logic        track_valid [0:TRACK_MAX-1];
    logic [16:0] track_beat  [0:TRACK_MAX-1];
    logic [63:0] expected    [0:TRACK_MAX-1];
    integer track_count = 0;
    integer accepted_lanes = 0;
    integer errors = 0;
    integer tail_slot = -1;

    function automatic [63:0] put_lane(
        input [63:0] base,
        input [1:0] lane,
        input [15:0] value
    );
        begin
            put_lane = base;
            case (lane)
                2'd0: put_lane[15:0]  = value;
                2'd1: put_lane[31:16] = value;
                2'd2: put_lane[47:32] = value;
                2'd3: put_lane[63:48] = value;
            endcase
        end
    endfunction

    function automatic [15:0] get_lane(input [63:0] beat, input [1:0] lane);
        begin
            case (lane)
                2'd0: get_lane = beat[15:0];
                2'd1: get_lane = beat[31:16];
                2'd2: get_lane = beat[47:32];
                default: get_lane = beat[63:48];
            endcase
        end
    endfunction

    function automatic integer find_track(input [16:0] beat);
        integer i;
        begin
            find_track = -1;
            for (i = 0; i < TRACK_MAX; i = i + 1)
                if (track_valid[i] && track_beat[i] == beat) find_track = i;
        end
    endfunction

    task automatic seed_track(input [16:0] beat, input [63:0] value, output integer slot);
        begin
            slot = track_count;
            if (track_count >= TRACK_MAX) begin
                $display("[setup] FAIL: scoreboard exhausted");
                errors = errors + 1;
                slot = TRACK_MAX - 1;
            end else begin
                track_valid[track_count] = 1'b1;
                track_beat[track_count] = beat;
                expected[track_count] = value;
                u_ddrm.mem[beat] = value;
                track_count = track_count + 1;
            end
        end
    endtask

    task automatic fb_write_lane(
        input [16:0] beat,
        input [1:0] lane,
        input [15:0] value
    );
        integer guard;
        integer slot;
        begin
            slot = find_track(beat);
            if (slot < 0) begin
                $display("[setup] FAIL: write to untracked beat=%05x", beat);
                errors = errors + 1;
            end
            @(negedge clk);
            fb_addr = {beat, lane};
            fb_wdata = value;
            fb_we = 1'b1;
            guard = 0;
            while (fb_ack !== 1'b1 && guard < TIMEOUT_CYCLES) begin
                @(negedge clk);
                guard = guard + 1;
            end
            if (fb_ack !== 1'b1) begin
                $display("[fb] FAIL: timeout beat=%05x lane=%0d", beat, lane);
                errors = errors + 1;
            end else if (slot >= 0) begin
                expected[slot] = put_lane(expected[slot], lane, value);
                accepted_lanes = accepted_lanes + 1;
                $display("[accept %0d] beat=%05x lane=%0d data=%04x expected_now=%016x",
                         accepted_lanes, beat, lane, value, expected[slot]);
            end
            fb_we = 1'b0;
            @(negedge clk);
        end
    endtask

    integer posted_windows = 0;
    task automatic require_posted(input [16:0] beat, input [255:0] tag);
        integer guard;
        integer found;
        begin
            guard = 0;
            found = 0;
            while (!found && guard < TIMEOUT_CYCLES) begin
                @(negedge clk);
                if (u_ddrm.pw_v && u_ddrm.pw_i == beat) found = 1;
                guard = guard + 1;
            end
            if (!found) begin
                $display("[window] FAIL: %0s never observed beat=%05x accepted-but-unlanded",
                         tag, beat);
                errors = errors + 1;
            end else begin
                posted_windows = posted_windows + 1;
                $display("[window] %0s observed beat=%05x accepted-but-unlanded (remaining=%0d)",
                         tag, beat, u_ddrm.pw_c);
            end
        end
    endtask

    task automatic wait_drain_and_land(input [255:0] tag);
        integer guard;
        begin
            guard = 0;
            while (wr_busy && guard < TIMEOUT_CYCLES) begin
                @(negedge clk);
                guard = guard + 1;
            end
            if (wr_busy) begin
                $display("[drain] FAIL: %0s write path did not drain", tag);
                errors = errors + 1;
            end
            guard = 0;
            while (u_ddrm.pw_v && guard < 1024) begin
                @(negedge clk);
                guard = guard + 1;
            end
            if (u_ddrm.pw_v) begin
                $display("[drain] FAIL: %0s posted write did not land", tag);
                errors = errors + 1;
            end
            repeat (4) @(negedge clk);
        end
    endtask

    task automatic check_slot(input integer slot, input [255:0] tag);
        reg [63:0] got;
        begin
            got = u_ddrm.mem[track_beat[slot]];
            if (got !== expected[slot]) begin
                errors = errors + 1;
                if (slot == tail_slot)
                    $display("[oracle] STALE-MERGE beat=%05x final=%016x expected=%016x (%0s)",
                             track_beat[slot], got, expected[slot], tag);
                else
                    $display("[oracle] FAIL beat=%05x final=%016x expected=%016x (%0s)",
                             track_beat[slot], got, expected[slot], tag);
            end else begin
                $display("[oracle] PASS beat=%05x final=%016x expected=%016x (%0s)",
                         track_beat[slot], got, expected[slot], tag);
            end
        end
    endtask

    // ---------------- contention helpers -----------------------------------------------
    function automatic [63:0] scan_pattern(input [8:0] row, input [6:0] beat);
        reg [15:0] x;
        begin
            x = 16'h9000 ^ {row, beat};
            scan_pattern = {x ^ 16'h3333, x ^ 16'h2222, x ^ 16'h1111, x};
        end
    endfunction

    function automatic [63:0] ext_pattern(input [25:0] off);
        begin
            ext_pattern = 64'hC0DE_0000_0000_0000 ^ {38'd0, off};
        end
    endfunction

    integer scan_checks = 0;
    task automatic scan_check(input [8:0] row, input [8:0] col, input [15:0] want);
        integer guard;
        begin
            @(negedge clk);
            scan_addr = {1'b0, row, col};
            scan_req = 1'b1;
            guard = 0;
            while (scan_ack !== 1'b1 && guard < TIMEOUT_CYCLES) begin
                @(negedge clk);
                guard = guard + 1;
            end
            if (scan_ack !== 1'b1) begin
                $display("[scan] FAIL: timeout row=%0d col=%0d", row, col);
                errors = errors + 1;
            end else if (scan_data !== want) begin
                $display("[scan] FAIL: row=%0d col=%0d got=%04x expected=%04x",
                         row, col, scan_data, want);
                errors = errors + 1;
            end else begin
                scan_checks = scan_checks + 1;
                $display("[scan] PASS row=%0d col=%0d data=%04x", row, col, scan_data);
            end
            scan_req = 1'b0;
            @(negedge clk);
        end
    endtask

    integer ext_read_beats = 0;
    task automatic ext_read(input [25:0] start, input [7:0] count);
        integer got;
        integer guard;
        begin
            while (ext_busy) @(negedge clk);
            @(negedge clk);
            ext_addr = start;
            ext_burstcnt = count;
            ext_rd_req = 1'b1;
            @(negedge clk);
            ext_rd_req = 1'b0;
            got = 0;
            guard = 0;
            while (got < count && guard < TIMEOUT_CYCLES) begin
                @(negedge clk);
                if (ext_rd_valid) begin
                    if (ext_rdata !== ext_pattern(start + got)) begin
                        $display("[arb-B] FAIL: beat=%0d got=%016x expected=%016x",
                                 got, ext_rdata, ext_pattern(start + got));
                        errors = errors + 1;
                    end
                    got = got + 1;
                    ext_read_beats = ext_read_beats + 1;
                end
                guard = guard + 1;
            end
            if (got != count) begin
                $display("[arb-B] FAIL: read returned %0d/%0d beats", got, count);
                errors = errors + 1;
            end else begin
                $display("[arb-B] PASS: %0d beats from offset=%06x", count, start);
            end
            while (ext_busy) @(negedge clk);
        end
    endtask

    // ---------------- coverage monitors ------------------------------------------------
    integer arb_a_cycles = 0;
    integer arb_b_cycles = 0;
    integer scan_fill_beats = 0;
    integer vram_write_beats = 0;
    integer c_bursts = 0;
    integer tail_forward_hits = 0;
    integer tail_guard_waits = 0;
    integer tail_stale_reads = 0;
    logic [2:0] prev_cst = 3'd0;
    logic hazard_active = 1'b0;
    logic [16:0] hazard_beat = 17'd0;
    logic guard_wait_latched = 1'b0;
    logic stale_read_latched = 1'b0;
    logic forward_latched = 1'b0;

    always @(posedge clk) begin
        if (!rst && !sdram_por) begin
            if (u_arb.gnt == 2'd1) arb_a_cycles <= arb_a_cycles + 1;
            if (u_arb.gnt == 2'd2) arb_b_cycles <= arb_b_cycles + 1;
            if (dd_we && !dd_busy && u_arb.gnt == 2'd1) begin
                vram_write_beats <= vram_write_beats + 1;
                if (dd_be !== 8'hFF) begin
                    $display("[protocol] FAIL: VRAM physical write used be=%02x", dd_be);
                    errors = errors + 1;
                end
            end
        end
    end

    always @(negedge clk) begin
        if (!rst && !sdram_por) begin
            if (u_vram.b_rd_valid) scan_fill_beats = scan_fill_beats + 1;
            if (dbg_cst == 3'd4 && prev_cst != 3'd4) begin
                c_bursts = c_bursts + 1;
                $display("[coverage] C_BURST start base=%05x len=%0d dir=%0d",
                         u_vram.c_burst_addr[16:0], u_vram.c_blen, u_vram.c_dir);
            end
            prev_cst = dbg_cst;

            if (hazard_active && !forward_latched && dbg_cst == 3'd0 &&
                u_vram.hd_valid && !u_vram.hd_full &&
                u_vram.hd_beat == hazard_beat && u_vram.c_own_fwd_hit) begin
                forward_latched = 1'b1;
                tail_forward_hits = tail_forward_hits + 1;
                $display("[coverage] posted-tail A consumed c_fwd at beat=%05x", hazard_beat);
            end
            if (hazard_active && !guard_wait_latched && dbg_cst == 3'd1 &&
                u_vram.c_addr[16:0] == hazard_beat &&
                u_vram.c_posted_hazard && u_ddrm.pw_v && u_ddrm.pw_i == hazard_beat) begin
                guard_wait_latched = 1'b1;
                tail_guard_waits = tail_guard_waits + 1;
                $display("[coverage] C_RD entered while tail beat=%05x remained in posted range", hazard_beat);
            end
            if (hazard_active && !stale_read_latched && u_vram.c_rd_valid &&
                u_vram.c_addr[16:0] == hazard_beat &&
                u_ddrm.pw_v && u_ddrm.pw_i == hazard_beat) begin
                stale_read_latched = 1'b1;
                tail_stale_reads = tail_stale_reads + 1;
                $display("[coverage] stale DDR RMW data returned for posted tail beat=%05x", hazard_beat);
            end
        end
    end

    // Strictly partial A,B,A.  A is visibly pending when the second A lane is
    // accepted, but B drains before that second A and therefore commits A in the
    // model's one-slot posted chain.
    task automatic run_partial_aba(
        input [16:0] beat_a,
        input [16:0] beat_b,
        input [1:0] lane_a0,
        input [1:0] lane_b,
        input [1:0] lane_a1,
        input [15:0] data_a0,
        input [15:0] data_b,
        input [15:0] data_a1,
        input integer slot_a,
        input integer slot_b,
        input [255:0] tag
    );
        begin
            $display("\n[case] %0s strict-partial A=%05x B=%05x A", tag, beat_a, beat_b);
            fb_write_lane(beat_a, lane_a0, data_a0);
            fb_write_lane(beat_b, lane_b, data_b);
            require_posted(beat_a, tag);
            fb_write_lane(beat_a, lane_a1, data_a1);
            wait_drain_and_land(tag);
            check_slot(slot_a, tag);
            check_slot(slot_b, tag);
        end
    endtask

    integer i;
    integer s0a, s0b, s1a, s1b, s2a, s2b, sta, stb, stp;
    reg [63:0] p;
    reg [8:0] tail_row;
    reg [8:0] tail_col;
    initial begin
        for (i = 0; i < TRACK_MAX; i = i + 1) begin
            track_valid[i] = 1'b0;
            track_beat[i] = 17'd0;
            expected[i] = 64'd0;
        end

        // Initialize every location that can be read; INIT_MEM=0 keeps the test fast
        // and makes an accidental read outside these regions show up as X.
        for (i = 0; i < 128; i = i + 1) begin
            u_ddrm.mem[(300 << 7) + i] = scan_pattern(9'd300, i[6:0]);
            u_ddrm.mem[(301 << 7) + i] = scan_pattern(9'd301, i[6:0]);
        end
        for (i = 0; i < 32; i = i + 1)
            u_ddrm.mem[EXT_BASE + i] = ext_pattern(EXT_BASE + i);

        seed_track(17'h01010, 64'h4444_3333_2222_1111, s0a);
        seed_track(17'h01220, 64'h8888_7777_6666_5555, s0b);
        seed_track(17'h02021, 64'h1357_2468_ABCD_0123, s1a);
        seed_track(17'h02444, 64'hFACE_CAFE_BEEF_0BAD, s1b);
        seed_track(17'h03030, 64'h0F0F_1E1E_2D2D_3C3C, s2a);
        seed_track(17'h03555, 64'hAAAA_5555_CCCC_3333, s2b);
        seed_track(17'h05001, 64'h0A03_0A02_0A01_0A00, sta);
        seed_track(17'h05000, 64'h0B03_0B02_0B01_0B00, stb);
        seed_track(17'h05888, 64'h0D03_0D02_0D01_0D00, stp);
        tail_slot = sta;

        repeat (8) @(negedge clk);
        sdram_por = 1'b0;
        rst = 1'b0;
        repeat (8) @(negedge clk);

        // The first strict-partial sequence runs while two real scan fills and two
        // side-B read bursts contend for the same physical model.
        fork
            begin
                p = scan_pattern(9'd300, 7'd9);
                scan_check(9'd300, 9'd37, get_lane(p, 2'd1));
                p = scan_pattern(9'd301, 7'd17);
                scan_check(9'd301, 9'd71, get_lane(p, 2'd3));
            end
            begin
                ext_read(EXT_BASE, 8'd16);
                ext_read(EXT_BASE + 16, 8'd16);
            end
            begin
                run_partial_aba(17'h01010, 17'h01220, 2'd0, 2'd2, 2'd3,
                                16'hA0A0, 16'hB2B2, 16'hA3A3, s0a, s0b, "partial-aba-0");
            end
        join

        run_partial_aba(17'h02021, 17'h02444, 2'd3, 2'd0, 2'd1,
                        16'hA7A7, 16'hB0B0, 16'hA1A1, s1a, s1b, "partial-aba-1");
        run_partial_aba(17'h03030, 17'h03555, 2'd1, 2'd3, 2'd2,
                        16'hA1C1, 16'hB3D3, 16'hA2E2, s2a, s2b, "transparent-sparse");

        // Mutation-killing A,B,A.  Every fb request is still a 16-bit lane write.
        // Sparse lane order assembles two full beats, A then adjacent-lower B.  The
        // combiner recognizes a descending run and the physical ascending burst leaves
        // A as its one posted tail.  The final sparse A update must preserve A's three
        // other accepted lanes by forwarding the tail, not by reading stale DDR.
        $display("\n[case] posted-tail-aba A=05001 B=05000 A (descending two-beat burst)");
        // Keep C occupied on an unrelated sparse RMW while A/B/A accumulate.  This is
        // the real backlog condition under which the write FIFO's registered run
        // detector has settled before it is allowed to drain.
        cfg_busy = 8'd200;
        fb_write_lane(17'h05888, 2'd0, 16'hD0D0);
        fb_write_lane(17'h05001, 2'd0, 16'hA101);
        while (dbg_cst != 3'd1) @(negedge clk);
        cfg_busy = 8'd4;
        fb_write_lane(17'h05001, 2'd2, 16'hA303);
        fb_write_lane(17'h05001, 2'd3, 16'hA404);
        fb_write_lane(17'h05001, 2'd1, 16'hA202);
        fb_write_lane(17'h05000, 2'd3, 16'hB808);
        fb_write_lane(17'h05000, 2'd1, 16'hB606);
        fb_write_lane(17'h05000, 2'd0, 16'hB505);
        fb_write_lane(17'h05000, 2'd2, 16'hB707);

        if (u_vram.wf_occ < 1 || u_vram.wf_beat[u_vram.wf_rp] != 17'h05001 ||
            u_vram.wc_mask != 4'hF || u_vram.wc_beat != 17'h05000) begin
            $display("[coverage] FAIL: second A was not preceded by queued full A/B (occ=%0d head=%05x wc=%05x/%x)",
                     u_vram.wf_occ, u_vram.wf_beat[u_vram.wf_rp], u_vram.wc_beat, u_vram.wc_mask);
            errors = errors + 1;
        end else begin
            $display("[coverage] first A queued at FIFO head and B sealed before second A acceptance");
        end
        hazard_beat = 17'h05001;
        hazard_active = 1'b1;
        guard_wait_latched = 1'b0;
        stale_read_latched = 1'b0;
        forward_latched = 1'b0;
        fb_write_lane(17'h05001, 2'd2, 16'hAE2E);
        require_posted(17'h05001, "posted-tail-aba");
        wait_drain_and_land("posted-tail-aba");
        hazard_active = 1'b0;
        check_slot(sta, "posted-tail-aba");
        check_slot(stb, "posted-tail-aba");
        check_slot(stp, "posted-tail-blocker");

        // Read the final A beat through the real scan row cache as an end-to-end check.
        tail_row = 17'h05001 >> 7;
        tail_col = (17'h05001 & 17'h0007F) << 2;
        scan_check(tail_row, tail_col + 9'd0, expected[sta][15:0]);
        scan_check(tail_row, tail_col + 9'd1, expected[sta][31:16]);
        scan_check(tail_row, tail_col + 9'd2, expected[sta][47:32]);
        scan_check(tail_row, tail_col + 9'd3, expected[sta][63:48]);

        if (accepted_lanes != 19) begin
            $display("[coverage] FAIL: accepted_lanes=%0d expected=19", accepted_lanes);
            errors = errors + 1;
        end
        if (posted_windows != 4) begin
            $display("[coverage] FAIL: posted windows=%0d expected=4", posted_windows);
            errors = errors + 1;
        end
        if (c_bursts < 1) begin
            $display("[coverage] FAIL: no C_BURST observed");
            errors = errors + 1;
        end
        if (scan_fill_beats < 384) begin
            // 300, 301, and the final tail row each require a 128-beat fill.
            $display("[coverage] FAIL: scan fill beats=%0d expected>=384", scan_fill_beats);
            errors = errors + 1;
        end
        if (ext_read_beats != 32 || arb_a_cycles == 0 || arb_b_cycles == 0) begin
            $display("[coverage] FAIL: ext_beats=%0d arbA=%0d arbB=%0d",
                     ext_read_beats, arb_a_cycles, arb_b_cycles);
            errors = errors + 1;
        end
        if (tail_forward_hits == 0 && tail_guard_waits == 0 && tail_stale_reads == 0) begin
            $display("[coverage] FAIL: posted-tail revisit used no forwarding/guard/read path");
            errors = errors + 1;
        end
        if (model_errors != 0) begin
            $display("[protocol] FAIL: ddr3_avalon_model err_count=%0d", model_errors);
            errors = errors + 1;
        end

        $display("[stats] accepted=%0d posted_windows=%0d C_bursts=%0d vram_write_beats=%0d",
                 accepted_lanes, posted_windows, c_bursts, vram_write_beats);
        $display("[stats] scan_fill_beats=%0d scan_checks=%0d ext_read_beats=%0d arbA_cycles=%0d arbB_cycles=%0d",
                 scan_fill_beats, scan_checks, ext_read_beats, arb_a_cycles, arb_b_cycles);
        $display("[stats] tail_forward_hits=%0d tail_guard_waits=%0d tail_stale_reads=%0d model_errors=%0d",
                 tail_forward_hits, tail_guard_waits, tail_stale_reads, model_errors);

        if (errors == 0)
            $display("RESULT: PASS -- framebuffer A/B/A accepted-lane order preserved in every final 64-bit beat");
        else
            $display("RESULT: FAIL -- %0d error(s), tail_stale_reads=%0d", errors, tail_stale_reads);
        $finish;
    end

    initial begin
        repeat (1_000_000) @(posedge clk);
        $display("RESULT: FAIL -- TIMEOUT at cycle=%0d cst=%0d ls=%0d wr_busy=%b pw_v=%b",
                 cycles, dbg_cst, u_vram.ls, wr_busy, u_ddrm.pw_v);
        $finish;
    end
endmodule

`default_nettype wire
