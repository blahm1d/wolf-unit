`timescale 1ns/1ps

// crt_fb_ddr round-trip gate.
//
// The frame lives in DDR3 because it cannot live on-chip (400x254 12bpp double
// buffered = 239 M10K blocks against 139 free). That makes this module the
// single point where a frame can be silently corrupted: pack 4 pixels into a
// 64-bit beat, burst a line out, burst it back, unpack into a line buffer.
// Every one of those steps can be off by a lane or a beat and still produce a
// picture that "looks like something".
//
// So the assertion is PIXEL-IDENTICAL round-trip, not "a line came back":
//
//   P1  every pixel written comes back with its EXACT value, at its EXACT x
//   P2  a line is fetched ONCE per source line (vertical scaling must not
//       multiply DDR3 traffic) -- dbg_rd_lines counts fetches, not replays
//   P3  dbg_late_lines stays 0 when the bus is uncontended: a late line here
//       would mean the sequencer cannot keep up even with no competition
//   P4  the two DDR3 frame buffers are DISTINCT -- writing frame N+1 must not
//       disturb the frame being read
//
// Pixel values encode their own coordinates, so a wrong address shows up as a
// wrong VALUE rather than needing a reference image.

module tb_crt_fb_ddr;
    localparam int HACT = 32, VACT = 8, CDEPTH = 4;
    localparam [28:0] FB_BASE = 29'h6400000;

    logic clk = 0;  always #5 clk = ~clk;
    logic clk_rd = 0; always #7 clk_rd = ~clk_rd;   // deliberately unrelated
    logic rst = 1;

    logic [CDEPTH-1:0] r_in, g_in, b_in;
    logic de_in, vs_in, frame_done;
    logic trace_seams;
    logic capture_en = 1'b1;
    logic line_req = 0, line_frame_start = 0, line_ready;
    logic [11:0] line_num = 0;
    logic line_buf_sel = 0;
    logic [11:0] rd_x = 0;
    logic rd_buf_sel = 0;
    logic [15:0] rd_data;

    wire [28:0] ddr_addr; wire [7:0] ddr_burstcnt;
    wire ddr_rd, ddr_we; wire [63:0] ddr_din; wire [7:0] ddr_be;
    wire ddr_busy; wire [63:0] ddr_dout; wire ddr_dout_ready;
    wire [15:0] dbg_wr_lines, dbg_rd_lines, dbg_late_lines;

    // BUFSTRIDE is sized for the TEST geometry, not production. The default
    // 0x100000 is correct for 400x254 (203,200 bytes/frame) but puts buffer 1
    // outside this model's 1 MB window, so frame B's writes were dropped and
    // its reads returned frame A -- a config error that LOOKED like a
    // buffer-swap bug.
    crt_fb_ddr #(.HACT(HACT), .VACT(VACT), .CDEPTH(CDEPTH), .FB_BASE(FB_BASE),
                 .BUFSTRIDE(32'h8000))
    dut (
        .clk(clk), .rst(rst), .capture_en(capture_en), .ce_in(1'b1),
        .r_in(r_in), .g_in(g_in), .b_in(b_in), .de_in(de_in), .vs_in(vs_in),
        .frame_done(frame_done),
        .line_req(line_req), .line_frame_start(line_frame_start),
        .line_num(line_num), .line_buf_sel(line_buf_sel),
        .line_ready(line_ready),
        .clk_rd(clk_rd), .rd_x(rd_x), .rd_buf_sel(rd_buf_sel), .rd_data(rd_data),
        .ddr_addr(ddr_addr), .ddr_burstcnt(ddr_burstcnt),
        .ddr_rd(ddr_rd), .ddr_we(ddr_we), .ddr_din(ddr_din), .ddr_be(ddr_be),
        .ddr_busy(ddr_busy), .ddr_dout(ddr_dout), .ddr_dout_ready(ddr_dout_ready),
        .dbg_wr_lines(dbg_wr_lines), .dbg_rd_lines(dbg_rd_lines),
        .dbg_late_lines(dbg_late_lines)
    );

    ddr3_avalon_model #(.BASE(FB_BASE), .SW(20)) u_ddrm (
        .clk(clk), .rst(rst), .addr(ddr_addr), .burstcnt(ddr_burstcnt),
        .rd(ddr_rd), .we(ddr_we), .din(ddr_din), .be(ddr_be),
        .busy(ddr_busy), .dout(ddr_dout), .dout_ready(ddr_dout_ready),
        .cfg_busy(8'd2), .cfg_rlat(8'd3), .cfg_maxburst(8'd0), .cfg_gapevery(8'd0),
        .cfg_ignore_be(1'b0), .cfg_write_lat(8'd0), .err_count());

    // ---- write one frame; pixel value encodes its coordinate --------------
    integer wx, wy;
    task automatic write_frame;
        input integer tag;
        reg [CDEPTH-1:0] tag_v;
        begin
            tag_v = tag[CDEPTH-1:0];
            for (wy = 0; wy < VACT; wy++) begin
                @(negedge clk);
                de_in = 1;
                for (wx = 0; wx < HACT; wx++) begin
                    r_in = wx[CDEPTH-1:0];
                    g_in = wy[CDEPTH-1:0];
                    b_in = tag_v;
                    @(negedge clk);
                end
                de_in = 0;
                repeat (40) @(negedge clk);      // let the line burst drain
                if (trace_seams)
                    $display("  [dbg] after line %0d: wr_lines=%0d dut.wy=%0d pending=%b",
                             wy, dbg_wr_lines, dut.wy, dut.line_pending);
            end
            vs_in = 1; @(negedge clk); @(negedge clk); vs_in = 0;
            repeat (60) @(negedge clk);
        end
    endtask

    integer errs, guard, x, wr_before;
    logic [15:0] got;

    // iverilog: no `string` in a task port list, and no bit-select on an
    // integer argument -- convert through locals.
    task automatic fetch_and_check;
        input integer ln;
        input integer bufsel;  // NOT `buf` -- that is a Verilog gate primitive
        input integer tag;
        input integer label;
        input integer newframe;
        reg [11:0] ln_v; reg [3:0] tag_v, lnl_v; reg buf_v;
        begin
            ln_v  = ln[11:0]; tag_v = tag[3:0]; lnl_v = ln[3:0]; buf_v = bufsel[0];
            @(negedge clk);
            line_num = ln_v; line_buf_sel = buf_v;
            line_frame_start = (newframe != 0); line_req = 1;
            @(negedge clk); line_req = 0; line_frame_start = 0;
            guard = 0;
            while (!line_ready && guard < 20000) begin @(posedge clk); guard++; end
            if (guard >= 20000) begin
                $display("TEST-INVALID[case %0d]: line %0d never returned -- the sequencer", label, ln);
                $display("  never completed a fetch, so nothing was verified.");
                errs++; disable fetch_and_check;
            end
            rd_buf_sel = buf_v;
            for (x = 0; x < HACT; x++) begin
                rd_x = x[11:0];
                @(posedge clk_rd); @(posedge clk_rd);   // 1-clk RAM + settle
                got = rd_data;
                if (got[3:0] !== tag_v || got[7:4] !== lnl_v || got[11:8] !== x[3:0]) begin
                    $display("FAIL[case %0d] P1 line %0d x %0d: got %04h (b=%h g=%h r=%h), expected r=%h g=%h b=%h",
                             label, ln, x, got, got[3:0], got[7:4], got[11:8],
                             x[3:0], lnl_v, tag_v);
                    errs++;
                    if (errs > 8) disable fetch_and_check;
                end
            end
        end
    endtask

    // read-path trace: how many beats actually arrive per fetch?
    integer nbeat;
    initial nbeat = 0;
    always @(posedge clk) if (trace_seams && !rst && dut.rd_active && ddr_dout_ready) begin
        nbeat = nbeat + 1;
        $display("  [rdbeat #%0d] fill_x=%0d dout=%016h", nbeat, dut.fill_x, ddr_dout);
    end
    always @(posedge clk) if (trace_seams && !rst && ddr_rd)
        $display("  [rdreq] addr=%08h burstcnt=%0d", ddr_addr, ddr_burstcnt);

    // Write-side BRAM/FWFT trace. Keep this deliberately at the protocol seam:
    // it shows which registered beat the agent presents, which BRAM address is
    // in flight, and exactly when the agent accepts that beat.
    integer nwreq, nwnext;
    initial begin nwreq = 0; nwnext = 0; end
    always @(posedge clk) if (trace_seams && !rst && dut.a_wr_req) begin
        nwreq = nwreq + 1;
        $display("  [wrreq #%0d] y=%0d stage=%0d addr=%0d wbeat_q=%016h",
                 nwreq, dut.pending_y, dut.dstage, dut.wline_raddr,
                 dut.wbeat_q);
    end
    always @(posedge clk) if (trace_seams && !rst && dut.a_wnext) begin
        nwnext = nwnext + 1;
        $display("  [wnext #%0d] agent_beat=%0d src_beat=%0d raddr=%0d wbeat_q=%016h din=%016h",
                 nwnext, dut.u_agent.beat, dut.wbeat, dut.wline_raddr,
                 dut.wbeat_q, ddr_din);
    end

    // edge-detector trace: is de_fall firing once per line?
    integer nfall;
    initial nfall = 0;
    always @(posedge clk) if (trace_seams && !rst && dut.de_fall) begin
        nfall = nfall + 1;
        $display("  [de_fall #%0d] t=%0t wsub=%0d wx=%0d", nfall, $time, dut.wsub, dut.wx);
    end

    initial begin
        trace_seams = $test$plusargs("TRACE_SEAMS");
        errs = 0; de_in = 0; vs_in = 0; r_in = 0; g_in = 0; b_in = 0;
        repeat (20) @(posedge clk); rst = 0;
        repeat (20) @(posedge clk);

        // ---- frame A ----------------------------------------------------
        write_frame(3);
        if (dbg_wr_lines < VACT[15:0]) begin
            $display("TEST-INVALID: only %0d of %0d lines were staged for write --",
                     dbg_wr_lines, VACT);
            $display("  the write side never saw a full frame. NOT a pass.");
            $fatal(1);
        end
        fetch_and_check(0, 0, 3, 0, 1);
        fetch_and_check(5, 1, 3, 1, 0);

        // ---- P2: a repeated fetch of the SAME line is a new DDR3 read, but
        // replaying it from the line buffer is not. Confirm the counter tracks
        // fetches so the "vertical scale is free" claim is measurable.
        begin
            integer before_rd;
            before_rd = dbg_rd_lines;
            for (x = 0; x < HACT; x++) begin
                rd_x = x[11:0]; @(posedge clk_rd);
            end
            if (dbg_rd_lines !== before_rd[15:0]) begin
                $display("FAIL P2: replaying a line from the buffer issued %0d extra DDR3 fetch(es)",
                         dbg_rd_lines - before_rd);
                $display("  -> vertical scaling would multiply DDR3 traffic");
                errs++;
            end
        end

        // ---- P4: write frame B, then re-read a frame-A line ---------------
        write_frame(6);
        fetch_and_check(2, 0, 6, 2, 1);

        // ---- P5: a source-frame completion during an output frame must not
        // change the reader's frame until the next explicit frame_start.
        write_frame(9);
        fetch_and_check(3, 1, 6, 3, 0);
        fetch_and_check(3, 0, 9, 4, 1);

        // ---- P6: native bypass must not spend frame-store bandwidth -------
        wr_before = dbg_wr_lines;
        capture_en = 1'b0;
        write_frame(12);
        if (dbg_wr_lines != wr_before) begin
            $display("FAIL P6: capture disabled but write lines changed %0d -> %0d",
                     wr_before, dbg_wr_lines);
            errs++;
        end

        // ---- P3 ------------------------------------------------------------
        if (dbg_late_lines !== 16'd0) begin
            $display("FAIL P3: %0d late line(s) on an UNCONTENDED bus", dbg_late_lines);
            errs++;
        end

        $display("");
        $display("wr_lines=%0d rd_lines=%0d late=%0d", dbg_wr_lines, dbg_rd_lines, dbg_late_lines);
        if (errs == 0) begin
            $display("PASS: crt_fb_ddr round-trip");
            $display("  P1 every pixel returns bit-identical at its exact x");
            $display("  P2 replay from the line buffer costs NO extra DDR3 fetch");
            $display("  P3 no late lines on an uncontended bus");
            $display("  P4 the two DDR3 frame buffers are distinct");
            $display("  P5 source publication cannot splice frames mid-output");
            $display("  P6 native bypass generates no CRT framebuffer writes");
            $finish;
        end else begin
            $display("FAIL: crt_fb_ddr (%0d errors)", errs);
            $fatal(1);
        end
    end

    initial begin
        #40_000_000;
        $display("TEST-INVALID: timeout -- no verdict reached");
        $fatal(1);
    end
endmodule
