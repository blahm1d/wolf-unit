// stv_vram_ddr_top.sv — VRAM-in-DDR3 subsystem (P1). Drop-in for vram_sdram_top: same
// accessor ports, but VRAM lives in the HPS DDR3 (f2h_sdram1) — freeing the SDRAM port so
// the scanout no longer starves the CPU.
//
// INCREMENT 2 (this file): the scanout is now served by a ROW-BURST CACHE (the bandwidth win).
// yunit_scanline (the proven W3 double-buffer) is UNCHANGED and still issues one scan_req per
// column; on the first miss of a row the cache bursts the WHOLE row (128 beats = 512 entries)
// from DDR3 in ONE transaction, then serves every column of that row from a 128x64b BRAM at a
// ~2-clk hit. So a line costs ~1 burst instead of 512 single reads.
//
// Two requesters share the single DDR3 agent (single-outstanding), muxed by a grant-held L2
// arbiter (scanout burst = priority; it is real-time but rare — once per row):
//   A = the proven vram_sdram_top (CPU field RMW + blitter fb + autoerase) with its scanout
//       port tied off; its single 16-bit sd_* word port is translated to single-beat DDR3
//       accesses via the 4:1 packing (entry>>2 = beat, entry[1:0] = lane, 2-byte lane BE).
//   B = the scanout row cache: burst-fills a row, serves scan_req from cache.
//
// 4:1 packing: entry = (row<<9)|col ; beat = entry>>2 ; lane = entry[1:0]. A 512-entry row =
// 128 contiguous beats at beat_base = row<<7. Reset: accessor engines + A/B/L2 on core rst;
// the persistent DDR agent on sdram_por (P0022).
`default_nettype none
module stv_vram_ddr_top #(
    parameter int VRAMW = 32'h40000,
    parameter [28:0] VRAM_DDR_BASE = 29'h6400000
)(
    input  logic         clk,
    input  logic         rst,
    input  logic         sdram_por,
    // CPU field access
    input  logic         req,
    input  logic         we,
    input  logic [27:0]  widx,
    input  logic [3:0]   boff,
    input  logic [5:0]   sz,
    input  logic [31:0]  wd,
    input  logic         videobank,
    input  logic [15:0]  dma_palette,
    output logic [31:0]  rdata,
    output logic         done,
    // blitter framebuffer write
    input  logic         fb_we,
    input  logic [18:0]  fb_addr,
    input  logic [15:0]  fb_wdata,
    output logic         fb_ack,
    output logic         wr_busy,     // write path still draining (combiner/FIFO/C-lane) — for the blit-done handshake
    // autoerase sweep
    input  logic         erase_start,
    input  logic [8:0]   erase_row0,
    input  logic [9:0]   erase_lines,
    output logic         erase_busy,
    // video scanout read
    input  logic         scan_req,
    input  logic [18:0]  scan_addr,
    output logic [15:0]  scan_data,
    output logic         scan_ack,
    // DDR3 Avalon master
    output logic [28:0]  ddram_addr,
    output logic [ 7:0]  ddram_burstcnt,
    output logic         ddram_rd,
    output logic         ddram_we,
    output logic [63:0]  ddram_din,
    output logic [ 7:0]  ddram_be,
    input  logic         ddram_busy,
    input  logic [63:0]  ddram_dout,
    input  logic         ddram_dout_ready
);
    function automatic logic [7:0] lane_be(input [1:0] l);
        case (l) 2'd0: lane_be=8'h03; 2'd1: lane_be=8'h0C; 2'd2: lane_be=8'h30; default: lane_be=8'hC0; endcase
    endfunction

    // ================= A: proven accessors (scanout tied off) -> single 16b sd_* port =========
    logic [20:0] sd_addr;  logic [15:0] sd_din;  logic [1:0] sd_be;  logic sd_rd, sd_wr;
    logic [15:0] sd_dout;  logic sd_ack;
    vram_sdram_top #(.VRAMW(VRAMW), .SD_AW(21), .VRAM_BASE(21'd0)) u_acc (
        .clk(clk), .rst(rst),
        .req(req), .we(we), .widx(widx), .boff(boff), .sz(sz), .wd(wd),
        .videobank(videobank), .dma_palette(dma_palette), .rdata(rdata), .done(done),
        .fb_we(1'b0), .fb_addr(19'd0), .fb_wdata(16'd0), .fb_ack(),   // W-THRU2: fb bypasses the sd path
        .erase_start(erase_start), .erase_row0(erase_row0), .erase_lines(erase_lines), .erase_busy(erase_busy),
        .scan_req(1'b0), .scan_addr(19'd0), .scan_data(), .scan_ack(),
        .sd_addr(sd_addr), .sd_din(sd_din), .sd_be(sd_be), .sd_rd(sd_rd), .sd_wr(sd_wr),
        .sd_dout(sd_dout), .sd_ack(sd_ack) );

    // A-side request to the L2 arbiter (levels held until *_done)
    logic        a_start, a_wr;
    logic [25:0] a_addr;
    logic [63:0] a_wdata;
    logic [ 7:0] a_be;
    logic        a_done, a_rd_valid;   // driven by L2
    logic [63:0] a_rdata;              // driven by L2
    logic [1:0]  a_lane;
    logic [15:0] rmw_din;              // write data held across the read-modify-write
    logic [63:0] rmw_beat;             // the beat being merged (DDR read OR the write-forward copy)
    // WRITE = READ-MODIFY-WRITE of the shared 64-bit beat (4 VRAM entries/beat), be=FF, PLUS a 1-deep
    // WRITE/READ FORWARD of the last beat this side wrote. Two silicon hazards motivate it:
    //   (a) BE: a masked single-beat write relies on the bridge honoring per-byte write-enables on a
    //       1-beat burst, which the real f2h_sdram1 does NOT -> full-beat be=FF write instead.
    //   (b) POSTED WRITES: the bridge accepts a write before the data lands, so a per-entry RMW that
    //       RE-READS the beat for the next entry can read STALE DDR data and clobber the neighbor.
    //       This failed the cab's VRAM self-test ("RAM CHIPS BAD"): the game writes all 4 entries of
    //       every beat back-to-back. FORWARDING makes same-beat accesses use the local copy (fwd_beat)
    //       instead of re-reading DDR -> correct independent of commit latency. The full-beat write
    //       still goes to DDR every time (persist + scanout). Sim's DDR model commits instantly so it
    //       exposed NEITHER hazard -- the same charitable-oracle gap for both.
    wire  [63:0] rmw_merged = (a_lane==2'd0) ? {rmw_beat[63:16], rmw_din}
                            : (a_lane==2'd1) ? {rmw_beat[63:32], rmw_din, rmw_beat[15:0]}
                            : (a_lane==2'd2) ? {rmw_beat[63:48], rmw_din, rmw_beat[31:0]}
                            :                  {rmw_din, rmw_beat[47:0]};
    logic [63:0] fwd_beat;             // local copy of the last beat this side wrote
    logic [25:0] fwd_addr;  logic fwd_valid;
    wire         fwd_hit = fwd_valid && (fwd_addr == {9'd0, sd_addr[18:2]});
    localparam [2:0] A_IDLE=3'd0, A_WAIT=3'd1, A_ACK=3'd2, A_RMW_RD=3'd3, A_RMW_MRG=3'd4;
    logic [2:0] ats;
    // ATOMIC RMW: the CPU RMW is read-then-write across TWO L2 grants; A drops a_start between
    // them (L2 bubbles to IDLE). Without a lock, C (higher L2 priority than A) can WRITE the very
    // beat A just read into its rmw_beat -> A's write-back then clobbers C with the stale base.
    // Single-beat C drains a 1-beat window (rarely lands on A's beat); an 8-beat burst holds the
    // port long enough to reliably hit it (contention-gate DATA corruption, 2026-07-11). a_rmw_lock
    // spans read-done -> write-accepted and makes A outrank C in the L2 (B/scanout still outranks A).
    logic a_rmw_lock;
    always_ff @(posedge clk) begin
        if (rst) begin
            ats<=A_IDLE; a_start<=1'b0; a_wr<=1'b0; a_addr<=26'd0; a_wdata<=64'd0; a_be<=8'd0;
            a_lane<=2'd0; rmw_din<=16'd0; rmw_beat<=64'd0; sd_ack<=1'b0; sd_dout<=16'd0;
            fwd_beat<=64'd0; fwd_addr<=26'd0; fwd_valid<=1'b0; a_rmw_lock<=1'b0;
        end else begin
            sd_ack <= 1'b0;
            // W-THRU2: a C (fb-combine) write can supersede the beat A remembers;
            // never let A merge a CPU RMW into a stale forward copy.
            if (c_start && c_wr) fwd_valid <= 1'b0;
            case (ats)
                A_IDLE: begin
                    if (sd_rd) begin
                        a_lane<=sd_addr[1:0]; a_addr<={9'd0,sd_addr[18:2]};
                        if (fwd_hit) begin              // READ-FORWARD: last-written beat, no DDR read
                            case (sd_addr[1:0])
                                2'd0: sd_dout<=fwd_beat[15:0]; 2'd1: sd_dout<=fwd_beat[31:16];
                                2'd2: sd_dout<=fwd_beat[47:32]; default: sd_dout<=fwd_beat[63:48];
                            endcase
                            sd_ack<=1'b1; ats<=A_ACK;
                        end else begin
                            a_wr<=1'b0; a_start<=1'b1; ats<=A_WAIT;
                        end
                    end else if (sd_wr) begin
                        a_lane<=sd_addr[1:0]; a_addr<={9'd0,sd_addr[18:2]}; rmw_din<=sd_din;
                        if (fwd_hit) begin              // WRITE-FORWARD: merge into the local copy
                            rmw_beat<=fwd_beat; a_rmw_lock<=1'b1; ats<=A_RMW_MRG;  // lock C out of this beat too
                        end else begin
                            a_wr<=1'b0; a_start<=1'b1; ats<=A_RMW_RD;   // miss: read the beat from DDR first
                        end
                    end
                end
                A_WAIT: begin                   // completion of a plain READ (sd_rd) OR the RMW full-beat WRITE
                    if (a_rd_valid) case (a_lane)
                        2'd0: sd_dout<=a_rdata[15:0]; 2'd1: sd_dout<=a_rdata[31:16];
                        2'd2: sd_dout<=a_rdata[47:32]; default: sd_dout<=a_rdata[63:48];
                    endcase
                    if (a_done) begin a_start<=1'b0; a_wr<=1'b0; a_rmw_lock<=1'b0; sd_ack<=1'b1; ats<=A_ACK; end
                end
                A_RMW_RD: begin                 // RMW step 1: read the shared beat from DDR (miss, a_wr=0)
                    if (a_rd_valid) rmw_beat<=a_rdata;
                    // LOCK A above C now: the merged write-back MUST land before any C write to this
                    // beat. a_start still drops for the 1-cyc bubble, but a_rmw_lock keeps C out.
                    if (a_done) begin a_start<=1'b0; a_rmw_lock<=1'b1; ats<=A_RMW_MRG; end
                end
                A_RMW_MRG: begin                // RMW step 2: merge the lane, write the FULL beat + remember it
                    a_wdata<=rmw_merged; a_be<=8'hFF; a_wr<=1'b1; a_start<=1'b1; ats<=A_WAIT;
                    fwd_beat<=rmw_merged; fwd_addr<=a_addr; fwd_valid<=1'b1;
                end
                A_ACK: ats<=A_IDLE;            // 1-cyc bubble so sd_rd/sd_wr clear
                default: ats<=A_IDLE;
            endcase
        end
    end

    // ================= B: scanout row-burst cache ============================================
    (* ramstyle="no_rw_check" *) logic [63:0] rc [0:127];   // one row = 128 beats x 4 entries
    logic [9:0]  rc_row;  logic rc_valid;
    wire  [9:0]  req_row = scan_addr[18:9];   // continuous (NOT `logic = ...`, which is init-only)
    wire  [8:0]  req_col = scan_addr[8:0];
    logic [63:0] rc_q;  wire [6:0] rc_raddr = req_col[8:2];  logic [1:0] rc_rlane;
    always_ff @(posedge clk) rc_q <= rc[rc_raddr];          // reads the CURRENT scan col's beat (1 clk)

    logic        b_start;
    logic [25:0] b_addr;
    logic [7:0]  b_burstlen;           // per-sub-burst length (to L2)
    logic        b_done, b_rd_valid;   // driven by L2
    logic [63:0] b_rdata;              // driven by L2
    logic [7:0]  fillbeat;
    // A row = 128 beats, but the REAL HPS f2sdram UNDER-DELIVERS a burst longer than its max
    // (NS ran 32-beat bursts on HW; the 128-beat request stalled the fill on silicon -> the
    // pulsing-line-on-white hang, reproduced in tb_vram_ddr_xdiff with the 32-cap oracle). Fill
    // the row in <=BMAX sub-bursts, re-requesting from wherever fillbeat reached.
    localparam [7:0] BMAX = 8'd32;
    localparam [2:0] B_IDLE=3'd0, B_REQ=3'd1, B_FILL=3'd2, B_HIT=3'd3, B_WAIT=3'd4;
    logic [2:0] bts;
    always_ff @(posedge clk) begin
        if (rst) begin
            bts<=B_IDLE; b_start<=1'b0; b_addr<=26'd0; b_burstlen<=8'd0; rc_valid<=1'b0; rc_row<=10'd0;
            fillbeat<=8'd0; rc_rlane<=2'd0; scan_ack<=1'b0; scan_data<=16'd0;
        end else begin
            scan_ack <= 1'b0;
            case (bts)
                B_IDLE: if (scan_req) begin
                    if (rc_valid && (rc_row==req_row)) begin        // HIT (rc_raddr combinational -> rc_q aligned by B_HIT)
                        rc_rlane<=req_col[1:0]; bts<=B_HIT;
                    end else begin                                   // MISS -> fill the row in <=BMAX sub-bursts
                        fillbeat<=8'd0; bts<=B_REQ;
                    end
                end
                B_REQ: begin                                        // set up the next sub-burst from fillbeat
                    b_addr     <= {9'd0, req_row, 7'd0} + {18'd0, fillbeat};   // beat_base + beats already filled
                    b_burstlen <= ((8'd128 - fillbeat) > BMAX) ? BMAX : (8'd128 - fillbeat);
                    b_start    <= 1'b1; bts <= B_FILL;
                end
                B_FILL: begin
                    if (b_rd_valid) begin
                        rc[fillbeat[6:0]] <= b_rdata;
                        fillbeat <= fillbeat + 8'd1;
                    end
                    if (b_done) begin                               // sub-burst complete
                        b_start <= 1'b0;
                        if (fillbeat >= 8'd128) begin rc_valid<=1'b1; rc_row<=req_row; bts<=B_IDLE; end
                        else bts <= B_REQ;                          // more of the row to fetch
                    end
                end
                B_HIT: begin                                          // rc_q valid now
                    case (rc_rlane)
                        2'd0: scan_data<=rc_q[15:0]; 2'd1: scan_data<=rc_q[31:16];
                        2'd2: scan_data<=rc_q[47:32]; default: scan_data<=rc_q[63:48];
                    endcase
                    scan_ack<=1'b1; bts<=B_WAIT;
                end
                B_WAIT: if (!scan_req) bts<=B_IDLE;   // ONE ack per request: wait for the consumer to drop
                                                      // scan_req before re-arming, else B_IDLE re-detects the
                                                      // still-high scan_req as a 2nd hit -> double-serve ->
                                                      // the next column reads this column's beat (col shift).
                default: bts<=B_IDLE;
            endcase
        end
    end

    // ================= C: W-THRU2 fb beat write-combine =======================================
    // The blitter fb stream previously rode the 16-bit sd channel: EVERY pixel cost a
    // full-beat RMW pair (~25 clk/px effective) -- the dominant term in the measured frame
    // budget (median attract frame 179k px vs 1.755M cycles). Blit rows are sx-sequential
    // (either direction), so 4 entries/beat combine naturally: FULL beats write with NO
    // RMW read (be=FF, the bridge-safe full-beat pattern, cf. the dl path); partial beats
    // (row edges) RMW. Ordering: the CPU sd lane is gated on a drained combiner (L2 below);
    // a 1-deep own-write forward covers C's partial-flush-after-flush hazard; A's fwd_beat
    // is invalidated on any C write (A must never merge a CPU RMW into a stale copy).
    logic [16:0] wc_beat;      // entry[18:2]
    logic [3:0]  wc_mask;
    logic [63:0] wc_data;
    logic [7:0]  wc_idle;
    localparam [7:0] FB_WFLUSH_IDLE = 8'd64;
    logic        fb_we_d;
    logic        fb_pend;    // held request the combiner could not accept at its edge
    wire  [16:0] fb_beat = fb_addr[18:2];
    wire         fb_same = (wc_mask != 4'd0) && (fb_beat == wc_beat);
    wire         fb_new  = fb_we & ~fb_we_d;          // dma holds fb_we until fb_ack
    wire         fb_req  = fb_new | fb_pend;          // live request (edge or parked)
    // a pending CPU sd op (a_start) FORCES a drain and parks new fb accepts for its
    // duration — without this the sustained fb stream never leaves the combiner empty
    // and the CPU lane starves (contention-gate DEADLOCK, caught 2026-07-10).
    wire         wc_flush_req = (wc_mask != 4'd0) &&
                                ((fb_req && !fb_same) || (wc_idle >= FB_WFLUSH_IDLE) || a_start);
    logic        c_start, c_wr;                        // C-lane request to L2
    logic [25:0] c_addr;
    logic [63:0] c_wdata;
    logic [7:0]  c_be;
    logic        c_done, c_rd_valid;                   // driven by L2
    logic [63:0] c_rdata;                              // driven by L2
    logic [63:0] c_fwd;  logic [16:0] c_fwd_beat;  logic c_fwd_v;   // 1-deep own-write forward
    logic [3:0]  cf_mask;  logic [63:0] cf_data;  logic [16:0] cf_beat;  // latched flush job
    localparam [2:0] C_IDLE=3'd0, C_RD=3'd1, C_MRG=3'd2, C_WR=3'd3, C_BURST=3'd4;
    logic [2:0] cst;
    // WRITE FIFO: completed beats {mask,beat,data} queue here so the combiner (and the blitter's
    // per-pixel fb_ack) never wait on the flush round-trip (combiner->L2->agent->arb->DDR3->back,
    // ~12 clk, the measured 23% write stall). The cst FSM drains the FIFO in the background; the
    // blit only stalls if the FIFO fills (drain can't keep up = truly bandwidth-bound, which the
    // idealized-DDR3 experiment says we are NOT). Sequential blit rows never revisit a beat, so
    // FIFO entries are distinct beats -> a partial-beat RMW never reads a beat still queued.
    localparam int WF_DEPTH = 16;                      // holds a burst's worth (SCAN_MAX=8) + slack; 16:1
    localparam int WF_AW    = 4;                       // muxes vs 32:1 keeps the FIFO off the clk_sys crit path
    logic [3:0]  wf_mask [0:WF_DEPTH-1];
    logic [16:0] wf_beat [0:WF_DEPTH-1];
    logic [63:0] wf_data [0:WF_DEPTH-1];
    logic [WF_AW:0] wf_wptr, wf_rptr;                  // +1 bit for full/empty disambiguation
    wire wf_empty = (wf_wptr == wf_rptr);
    wire wf_full  = (wf_wptr[WF_AW-1:0] == wf_rptr[WF_AW-1:0]) && (wf_wptr[WF_AW] != wf_rptr[WF_AW]);
    wire c_busy = (cst != C_IDLE) || (wc_mask != 4'd0) || !wf_empty;
    // -------- POSTED-WRITE SETTLE (2026-07-11, DIAG_FLIP verdict = Candidate B) --------------------
    // The DDRAM (HPS f2h_sdram) bus has NO write-response: writes are fire-and-forget POSTED. The
    // agent clears tst_busy on the bridge ACCEPTING a beat (ddram_we && !ddram_busy), NOT on the beat
    // LANDING in DRAM (stv_vram_ddr_agent ST_WR/ST_WRB). So c_busy above falls when the last beat is
    // ACCEPTED -- the blit-done handshake (wr_busy -> wolf_dma busy_r -> DMACTRL bit15) then lets the
    // game flip DPYSTRT and scanout read the back buffer BEFORE the posted writes have drained ->
    // incomplete frame (the cab "no characters / partial backgrounds"). The DIAG_FLIP overlay proved
    // this exactly: raced=0 (the game DOES wait for busy) + busy_ever=1 (blit_busy pulses) -> the wait
    // is honored but ENDS TOO EARLY. Fix: after the write path goes idle, hold wr_busy PW_SETTLE
    // clk_sys(96 MHz) cycles so the posted-write FIFO drains to DRAM before the flip is allowed.
    // Ordering-ROBUST: waits for physical drain, independent of the bridge's read-after-write ordering
    // (which the DDRAM port does not expose and the bug itself shows is not strict). ~21 us is 0.13%
    // of a 16.6 ms frame -- negligible vs the game's own blit-wait self-throttle, >> the f2h drain.
    // NOTE: c_busy (internal CPU-lane arbitration gate, line ~510) is intentionally NOT extended --
    // the settle affects ONLY the blit-done handshake we are fixing.
    localparam int PW_SETTLE = 2048;             // ~21 us @ 96 MHz; single-localparam tuning knob
    logic [11:0] pw_cnt;                          // 12 bits: holds 0..PW_SETTLE
    always_ff @(posedge clk) begin
        if (rst)                  pw_cnt <= 12'd0;
        else if (c_busy)          pw_cnt <= PW_SETTLE[11:0];   // reload while writes are in flight
        else if (pw_cnt != 12'd0) pw_cnt <= pw_cnt - 12'd1;    // count down the drain-settle after last accept
    end
    assign wr_busy = c_busy || (pw_cnt != 12'd0);  // blit "done" waits for writes to LAND (accept + posted-drain settle)
    function automatic [63:0] lane_merge(input [63:0] base, input [63:0] neu, input [3:0] m);
        lane_merge = {m[3] ? neu[63:48] : base[63:48], m[2] ? neu[47:32] : base[47:32],
                      m[1] ? neu[31:16] : base[31:16], m[0] ? neu[15:0]  : base[15:0]};
    endfunction
    wire [WF_AW-1:0] wf_wp = wf_wptr[WF_AW-1:0];
    wire [WF_AW-1:0] wf_rp = wf_rptr[WF_AW-1:0];
    wire same_or_empty = (wc_mask == 4'd0) || fb_same;
    // ---- BURST DRAIN: drain a consecutive full-beat run as ONE Avalon burst so the (high-latency,
    // real f2h) bridge round-trip is paid once per run, not per beat. The blit keeps pushing to the
    // FIFO during the burst (decoupled) -> combines the FIFO's no-stall with burst amortization.
    // (reuses the module-level BMAX=32 — the scanout-proven cab-safe A-side burst cap)
    logic        c_is_burst;                           // current C flush is a multi-beat burst
    logic [7:0]  c_blen;                               // burst length in beats
    logic [25:0] c_burst_addr;                         // burst base (LOWEST) beat address
    logic        c_dir;                                // burst DATA order: 0=ascending(rp up), 1=descending(rp+len-1 down)
    logic [WF_AW-1:0] c_bp;                            // burst data-read index (FWFT; steps +/-1 per beat)
    logic [7:0]  wf_idle;                              // cycles since the last FIFO push (drain-timeout)
    wire  [WF_AW:0] wf_occ = wf_wptr - wf_rptr;         // FIFO occupancy
    wire  [63:0] c_burst_data = wf_data[c_bp];          // streamed head (ascending or descending order)
    wire         c_burst_next;                          // agent accepted a burst beat
    // BIDIRECTIONAL consecutive FULL-beat run from the head. UMK3 flips sprites (dst sx DESCENDS,
    // wolf_dma:614/658/686) so a mirrored row pushes DESCENDING beats -> must be detected + bursted
    // (streamed reversed) too, else half of MK's sprites never burst. Ascending Avalon burst always
    // starts at the LOWEST beat.
    wire head_full = (wf_mask[wf_rp] == 4'hF);
    wire pair_asc  = (wf_occ >= 2) && head_full && (wf_mask[wf_rp+1'b1]==4'hF) && (wf_beat[wf_rp+1'b1]==wf_beat[wf_rp]+17'd1);
    wire pair_desc = (wf_occ >= 2) && head_full && (wf_mask[wf_rp+1'b1]==4'hF) && (wf_beat[wf_rp+1'b1]==wf_beat[wf_rp]-17'd1);
    localparam int SCAN_MAX = 8;                        // max sub-burst = consecutive full beats from the head
    logic [7:0]          run_len;
    logic [SCAN_MAX-1:0] cons;                          // cons[k]=1: beat rp+k is full AND consecutive (head +/- k)
    integer k;
    // TIMING (2026-07-11): the run detector must NOT be a serialized `run_len==rk` chain — that made a
    // wf_rptr -> run_len -> drain-decision -> c_addr path of 16.18ns on clk_sys (-6.432 setup, measured).
    // Compute each offset's consecutive-flag INDEPENDENTLY (parallel), then take the leading-1 count with
    // a small priority encoder. Bit-exact-identical run_len to the serial form, ~1/5 the logic depth.
    // (casez pattern width is tied to SCAN_MAX=8 — update both together.)
    always_comb begin
        for (k = 0; k < SCAN_MAX; k = k + 1)
            cons[k] = (k < wf_occ) && (wf_mask[wf_rp + k[WF_AW-1:0]] == 4'hF) &&
                      ( pair_asc  ? (wf_beat[wf_rp + k[WF_AW-1:0]] == (wf_beat[wf_rp] + k[16:0])) :
                        pair_desc ? (wf_beat[wf_rp + k[WF_AW-1:0]] == (wf_beat[wf_rp] - k[16:0])) :
                                    (k == 0) );
        casez (cons)                                    // leading-consecutive-ones count (find first 0 from LSB)
            8'b???????0: run_len = 8'd0;                // head not a full beat
            8'b??????01: run_len = 8'd1;
            8'b?????011: run_len = 8'd2;
            8'b????0111: run_len = 8'd3;
            8'b???01111: run_len = 8'd4;
            8'b??011111: run_len = 8'd5;
            8'b?0111111: run_len = 8'd6;
            8'b01111111: run_len = 8'd7;
            default:     run_len = 8'd8;                // all SCAN_MAX consecutive (cons==8'hFF)
        endcase
    end
    // LAZY drain: for a run, wait until it's sealed (a non-consecutive beat follows) or the FIFO is
    // near full or the blit paused -> long bursts (whole rows) that amortize the bridge round-trip.
    wire wf_nearfull = (wf_occ >= (WF_DEPTH-4));
    // PIPELINE the FIFO-head read (timing 2026-07-11): the drain FSM consumes REGISTERED head fields,
    // not live 16:1 muxes off wf_rptr. That turned the wf_rptr->c_wdata path (14.66ns, -4.2 setup) into
    // hd_data(reg)->c_wdata(reg). hd_valid stalls the drain the ONE cycle after a pop / push-into-empty
    // while hd_*/run_len_r re-settle (wf_rptr changed, or the FIFO was empty last cycle).
    logic [63:0] hd_data;  logic [16:0] hd_beat;  logic [3:0] hd_mask;
    logic [7:0]  run_len_r;  logic pair_asc_r, pair_desc_r;
    logic [WF_AW:0] wf_rptr_q;  logic wf_ne_q;
    wire hd_full    = (hd_mask == 4'hF);
    wire hd_valid   = !wf_empty && (wf_rptr == wf_rptr_q) && wf_ne_q;
    wire drain_go_r = hd_full ? ((run_len_r < wf_occ) || wf_nearfull || (wf_idle >= FB_WFLUSH_IDLE) || a_start) : 1'b1;
    always_ff @(posedge clk) begin
        if (rst) begin
            wc_beat<=17'd0; wc_mask<=4'd0; wc_data<=64'd0; wc_idle<=8'd0;
            fb_we_d<=1'b0; fb_ack<=1'b0; fb_pend<=1'b0;
            c_start<=1'b0; c_wr<=1'b0; c_addr<=26'd0; c_wdata<=64'd0; c_be<=8'd0;
            c_fwd<=64'd0; c_fwd_beat<=17'd0; c_fwd_v<=1'b0;
            cf_mask<=4'd0; cf_data<=64'd0; cf_beat<=17'd0; cst<=C_IDLE;
            wf_wptr<=0; wf_rptr<=0;
            c_is_burst<=1'b0; c_blen<=8'd1; c_burst_addr<=26'd0; c_dir<=1'b0; c_bp<=0; wf_idle<=8'd0;
            hd_data<=64'd0; hd_beat<=17'd0; hd_mask<=4'd0; run_len_r<=8'd0;
            pair_asc_r<=1'b0; pair_desc_r<=1'b0; wf_rptr_q<=0; wf_ne_q<=1'b0;
        end else begin
            fb_ack  <= 1'b0;
            fb_we_d <= fb_we;
            // pipeline registers: continuously track the FIFO head + its run detection (1-cycle lag)
            hd_data <= wf_data[wf_rp];  hd_beat <= wf_beat[wf_rp];  hd_mask <= wf_mask[wf_rp];
            run_len_r <= run_len;  pair_asc_r <= pair_asc;  pair_desc_r <= pair_desc;
            wf_rptr_q <= wf_rptr;  wf_ne_q <= !wf_empty;
            if (wc_mask != 4'd0 && wc_idle != 8'hFF) wc_idle <= wc_idle + 8'd1;
            if (wf_idle != 8'hFF) wf_idle <= wf_idle + 8'd1;   // reset on any FIFO push below
            if (fb_new) fb_pend <= 1'b1;                 // default: park a fresh request (accept clears it)
            // ---- combiner: accept pixel and/or PUSH the completed beat to the write FIFO ----
            if (fb_req && !a_start && same_or_empty) begin        // same-beat merge / start-into-empty
                fb_pend <= 1'b0; fb_ack <= 1'b1; wc_idle <= 8'd0;
                wc_beat <= fb_beat;
                wc_mask[fb_addr[1:0]] <= 1'b1;
                wc_data[fb_addr[1:0]*16 +: 16] <= fb_wdata;
            end else if (fb_req && !a_start && (wc_mask != 4'd0) && !fb_same && !wf_full) begin
                // different beat + FIFO room: PUSH the old beat, START a fresh combiner with this pixel
                wf_mask[wf_wp] <= wc_mask;  wf_beat[wf_wp] <= wc_beat;  wf_data[wf_wp] <= wc_data;
                wf_wptr <= wf_wptr + 1'b1;  wf_idle <= 8'd0;
                fb_pend <= 1'b0; fb_ack <= 1'b1; wc_idle <= 8'd0;
                wc_beat <= fb_beat;
                wc_mask <= (4'd1 << fb_addr[1:0]);
                wc_data[fb_addr[1:0]*16 +: 16] <= fb_wdata;
            end else if ((wc_mask != 4'd0) && !wf_full && ((wc_idle >= FB_WFLUSH_IDLE) || a_start)) begin
                // idle-timeout / CPU-op drain: PUSH the lingering beat, no pixel accepted this cycle
                wf_mask[wf_wp] <= wc_mask;  wf_beat[wf_wp] <= wc_beat;  wf_data[wf_wp] <= wc_data;
                wf_wptr <= wf_wptr + 1'b1;  wf_idle <= 8'd0;
                wc_mask <= 4'd0;
            end
            // ---- drain the FIFO: BURST a consecutive run (asc or desc), else single-beat write / RMW ----
            if ((cst == C_IDLE) && hd_valid && drain_go_r) begin
                if (hd_full) begin                                         // FULL beat at head (registered)
                    if (run_len_r >= 8'd2) begin                           // BURST the run (pay the round-trip ONCE)
                        c_blen <= run_len_r;  c_is_burst <= 1'b1;  c_wr <= 1'b1;  c_start <= 1'b1;  cst <= C_BURST;
                        c_fwd_v <= 1'b0;                                    // burst writes many beats -> drop the 1-deep fwd
                        if (pair_asc_r) begin                              // ascending: stream rp -> up, base = head
                            c_dir <= 1'b0;  c_bp <= wf_rp;
                            c_burst_addr <= {9'd0, hd_beat};
                        end else begin                                     // descending (flipped): stream rp+len-1 -> down
                            c_dir <= 1'b1;  c_bp <= wf_rp + run_len_r[WF_AW-1:0] - 1'b1;
                            // base = LOWEST beat = head - (run_len-1); zero-extend run_len_r to 17b.
                            c_burst_addr <= {9'd0, (hd_beat - ({9'd0, run_len_r} - 17'd1))};
                        end
                        // wf_rptr pops the whole run at C_BURST completion (NOT per-beat)
                    end else begin                                         // lone full beat -> single-beat write
                        wf_rptr <= wf_rptr + 1'b1;
                        c_addr <= {9'd0, hd_beat};  c_wdata <= hd_data;  c_be <= 8'hFF;
                        c_wr <= 1'b1;  c_start <= 1'b1;  cst <= C_WR;
                        c_fwd <= hd_data;  c_fwd_beat <= hd_beat;  c_fwd_v <= 1'b1;
                    end
                end else if (c_fwd_v && (c_fwd_beat == hd_beat)) begin     // PARTIAL: own-write fwd
                    cf_mask <= hd_mask;  cf_data <= hd_data;  cf_beat <= hd_beat;
                    wf_rptr <= wf_rptr + 1'b1;
                    c_wdata <= lane_merge(c_fwd, hd_data, hd_mask);
                    c_addr <= {9'd0, hd_beat};  c_be <= 8'hFF;
                    c_wr <= 1'b1;  c_start <= 1'b1;  cst <= C_WR;
                    c_fwd <= lane_merge(c_fwd, hd_data, hd_mask);  c_fwd_beat <= hd_beat;
                end else begin                                             // PARTIAL: RMW read first
                    cf_mask <= hd_mask;  cf_data <= hd_data;  cf_beat <= hd_beat;
                    wf_rptr <= wf_rptr + 1'b1;
                    c_addr <= {9'd0, hd_beat};  c_wr <= 1'b0;  c_start <= 1'b1;  cst <= C_RD;
                end
            end
            case (cst)
                C_RD: begin
                    if (c_rd_valid) c_wdata <= lane_merge(c_rdata, cf_data, cf_mask);
                    if (c_done) begin c_start <= 1'b0; cst <= C_MRG; end
                end
                C_MRG: begin                               // issue the merged full-beat write
                    c_addr <= {9'd0, cf_beat};  c_be <= 8'hFF;  c_wr <= 1'b1;  c_start <= 1'b1;
                    c_fwd <= c_wdata;  c_fwd_beat <= cf_beat;  c_fwd_v <= 1'b1;
                    cst <= C_WR;
                end
                C_WR: if (c_done) begin c_start <= 1'b0; c_wr <= 1'b0; cst <= C_IDLE; end
                C_BURST: begin
                    if (c_burst_next) c_bp <= c_dir ? (c_bp - 1'b1) : (c_bp + 1'b1);  // stream next beat
                    if (c_done) begin
                        c_start <= 1'b0; c_wr <= 1'b0; c_is_burst <= 1'b0;
                        wf_rptr <= wf_rptr + {1'b0, c_blen[WF_AW-1:0]};   // pop the whole run at once
                        cst <= C_IDLE;
                    end
                end
                default: ;
            endcase
        end
    end

    // ================= L2 arbiter: A (single beat) vs B (128-beat burst) -> agent =============
    logic        tst_wr_req, tst_rd_req;
    logic [25:0] tst_addr;
    logic [63:0] tst_wdata_lat, tst_rdata;             // latched single-beat write value
    wire  [63:0] tst_wdata;                            // agent write data: live FIFO head during a burst
    wire         tst_wnext;                            // agent: a burst beat was accepted
    logic [ 7:0] tst_be, tst_burstcnt;
    logic        tst_rd_valid, tst_busy;

    logic [1:0] l_gnt;   // 0=A, 1=B, 2=C (fb write-combine + burst drain)
    localparam [1:0] L_IDLE=2'd0, L_ACCEPT=2'd1, L_RUN=2'd2, L_DONE=2'd3;
    logic [1:0] ls;
    assign tst_wdata    = (l_gnt==2'd2 && c_is_burst) ? c_burst_data : tst_wdata_lat;
    assign c_burst_next = (l_gnt==2'd2 && c_is_burst && ls==L_RUN) && tst_wnext;
    always_ff @(posedge clk) begin
        if (rst) begin
            ls<=L_IDLE; l_gnt<=2'd0; tst_rd_req<=1'b0; tst_wr_req<=1'b0;
            tst_addr<=26'd0; tst_wdata_lat<=64'd0; tst_be<=8'd0; tst_burstcnt<=8'd1;
            a_done<=1'b0; b_done<=1'b0;
        end else begin
            tst_rd_req<=1'b0; tst_wr_req<=1'b0; a_done<=1'b0; b_done<=1'b0; c_done<=1'b0;
            case (ls)
                // Gate acceptance on the agent actually being IDLE. The agent runs on sdram_por while
                // A/B/L2 run on core rst (P0022 split): a core_rst pulse mid-burst snaps L2 to L_IDLE
                // while the agent keeps draining its pre-reset transaction. Without this guard L2 would
                // pulse a req the busy agent ignores, then mistake the OLD transaction's tst_busy for
                // its own acceptance and fabricate a completion for an access that never issued
                // ([[lessons_gate_fsm_not_output]] — never sequence on a busy you do not own). Waiting
                // for !tst_busy makes the orphaned burst drain (its beats are dropped: a_rd_valid/
                // b_rd_valid are gated on ls==L_RUN) before any fresh command is issued.
                L_IDLE: if (!tst_busy) begin
                    if (b_start) begin                       // scanout sub-burst = priority (deadline)
                        l_gnt<=2'd1; tst_addr<=b_addr; tst_burstcnt<=b_burstlen; tst_rd_req<=1'b1; ls<=L_ACCEPT;
                    end else if (a_rmw_lock) begin            // ATOMIC RMW: only A may issue; C locked out
                        if (a_start) begin                    // (until A's merged write-back is accepted)
                            l_gnt<=2'd0; tst_addr<=a_addr; tst_burstcnt<=8'd1;
                            if (a_wr) begin tst_wdata_lat<=a_wdata; tst_be<=a_be; tst_wr_req<=1'b1; end
                            else            tst_rd_req<=1'b1;
                            ls<=L_ACCEPT;
                        end
                    end else if (c_start) begin              // C-lane flush: burst run OR single-beat/RMW
                        l_gnt<=2'd2;
                        if (c_is_burst) begin                // multi-beat burst: addr+len once, stream data
                            tst_addr<=c_burst_addr; tst_burstcnt<=c_blen; tst_be<=8'hFF; tst_wr_req<=1'b1;
                        end else begin
                            tst_addr<=c_addr; tst_burstcnt<=8'd1;
                            if (c_wr) begin tst_wdata_lat<=c_wdata; tst_be<=c_be; tst_wr_req<=1'b1; end
                            else            tst_rd_req<=1'b1;
                        end
                        ls<=L_ACCEPT;
                    end else if (a_start && !c_busy) begin   // CPU sd op: only on a DRAINED combiner
                        l_gnt<=2'd0; tst_addr<=a_addr; tst_burstcnt<=8'd1;
                        if (a_wr) begin tst_wdata_lat<=a_wdata; tst_be<=a_be; tst_wr_req<=1'b1; end
                        else            tst_rd_req<=1'b1;
                        ls<=L_ACCEPT;
                    end
                end
                L_ACCEPT: if (tst_busy) ls<=L_RUN;            // agent accepted the transaction
                L_RUN: if (!tst_busy) begin                  // transaction complete
                        if (l_gnt==2'd1) b_done<=1'b1; else if (l_gnt==2'd2) c_done<=1'b1; else a_done<=1'b1;
                        ls<=L_DONE;
                    end
                L_DONE: ls<=L_IDLE;                           // bubble: requester clears its start level before re-arbitrate
                default: ls<=L_IDLE;
            endcase
        end
    end
    // route read beats to the granted consumer
    assign a_rd_valid = (l_gnt==2'd0) && (ls==L_RUN) && tst_rd_valid;
    assign b_rd_valid = (l_gnt==2'd1) && (ls==L_RUN) && tst_rd_valid;
    assign c_rd_valid = (l_gnt==2'd2) && (ls==L_RUN) && tst_rd_valid;
    assign a_rdata = tst_rdata;
    assign b_rdata = tst_rdata;
    assign c_rdata = tst_rdata;

    stv_vram_ddr_agent #(.VRAM_DDR_BASE(VRAM_DDR_BASE)) u_agent (
        .clk(clk), .sdram_por(sdram_por),
        .tst_wr_req(tst_wr_req), .tst_rd_req(tst_rd_req), .tst_addr(tst_addr),
        .tst_wdata(tst_wdata), .tst_be(tst_be), .tst_burstcnt(tst_burstcnt),
        .tst_rdata(tst_rdata), .tst_rd_valid(tst_rd_valid), .tst_busy(tst_busy), .tst_wnext(tst_wnext),
        .ddram_addr(ddram_addr), .ddram_burstcnt(ddram_burstcnt), .ddram_rd(ddram_rd), .ddram_we(ddram_we),
        .ddram_din(ddram_din), .ddram_be(ddram_be),
        .ddram_busy(ddram_busy), .ddram_dout(ddram_dout), .ddram_dout_ready(ddram_dout_ready) );
endmodule
`default_nettype wire
