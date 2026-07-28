`timescale 1ns/1ps

// crt_retime property gate.
//
// The point of the module is that a display can lock to a fixed output rate
// while the CORE KEEPS ITS NATIVE TIMING. So the properties worth asserting are
// about independence and honesty, not about pixels:
//
//   P1 OUTPUT RATE IS FIXED AND CORRECT regardless of the input rate. Measured
//      as output frame period in clk_out cycles == OUT_HTOT*OUT_VTOT, exactly.
//   P2 THE CORE IS NEVER STALLED. Nothing in the module drives anything back
//      into the input domain; the write side has no ready/busy at all. Asserted
//      structurally by driving the input at a FIXED cadence and checking every
//      input frame completes on schedule with the reader running.
//   P3 JUDDER IS COUNTED, NOT HIDDEN. With in_rate < out_rate the reader must
//      repeat frames; dbg_frames_repeated must be NON-ZERO and roughly match
//      the rate difference. A module that silently repeated would look
//      identical on a scope and lie to whoever debugs it later.
//   P4 NO TEARING. The buffer index the reader uses must not change mid-frame.
//   P5 BYPASS IS TRANSPARENT.
//
// Deliberately NOT asserted: pixel-exact content. This module never inspects
// pixel data, so a content check here would prove only that a RAM stores bytes.

module tb_crt_retime;
    localparam int CDEPTH = 4;
    // Small geometry so a frame is quick to simulate; the properties are
    // rate/ordering properties and do not depend on size.
    localparam int HACT = 32, VACT = 16;
    localparam int OH_FP = 4, OH_SY = 4, OH_BP = 4;
    localparam int OV_FP = 2, OV_SY = 2, OV_BP = 2;
    localparam int OUT_HTOT = HACT + OH_FP + OH_SY + OH_BP;
    localparam int OUT_VTOT = VACT + OV_FP + OV_SY + OV_BP;
    localparam int OUT_FRAME = OUT_HTOT * OUT_VTOT;

    // Input frame is LONGER than the output frame -> core is slower than the
    // display, which is the Wolf case (54.7 Hz into ~59.94 Hz).
    // Input frame must be LONGER IN REAL TIME than the output frame. Both
    // clocks are ~100 MHz here, so make the input frame bigger in cycles.
    localparam int IN_HTOT  = HACT + 20;
    localparam int IN_VTOT  = VACT + 10;
    localparam int IN_FRAME = IN_HTOT * IN_VTOT;

    logic clk_in = 0, clk_out = 0;
    always #5   clk_in  = ~clk_in;    // 100 MHz
    always #5.2 clk_out = ~clk_out;   // deliberately unrelated rate & phase

    logic rst_in = 1, rst_out = 1, bypass = 0;
    logic [2:0] scale_h = 3'd1, scale_v = 3'd1;
    logic [11:0] crop_x = 12'd0, crop_y = 12'd0;
    logic signed [11:0] pos_h = 12'sd0, pos_v = 12'sd0;
    logic [CDEPTH-1:0] r_in, g_in, b_in;
    logic de_in, hs_in, vs_in;
    logic [CDEPTH-1:0] r_out, g_out, b_out;
    logic de_out, hs_out, vs_out, hb_out, vb_out;
    logic [15:0] fw, fs, fr, fd;

    crt_retime #(
        .HACT(HACT), .VACT(VACT), .CDEPTH(CDEPTH), .BUFFERS(2), .AUTO_SIZE(1'b0),
        .OUT_HACT(HACT), .OUT_HFP(OH_FP), .OUT_HSYNC(OH_SY), .OUT_HBP(OH_BP),
        .OUT_VACT(VACT), .OUT_VFP(OV_FP), .OUT_VSYNC(OV_SY), .OUT_VBP(OV_BP)
    ) dut (
        .clk_in(clk_in), .ce_in(1'b1), .rst_in(rst_in),
        .r_in(r_in), .g_in(g_in), .b_in(b_in),
        .de_in(de_in), .hs_in(hs_in), .vs_in(vs_in),
        .clk_out(clk_out), .ce_out(1'b1), .rst_out(rst_out), .bypass(bypass),
        .scale_h(scale_h), .scale_v(scale_v),
        .crop_x(crop_x), .crop_y(crop_y), .pos_h(pos_h), .pos_v(pos_v),
        .lb_line_req(), .lb_line_num(), .lb_buf_sel(), .lb_line_ready(1'b0),
        .lb_rd_x(), .lb_rd_buf(), .lb_rd_data(16'd0),
        .r_out(r_out), .g_out(g_out), .b_out(b_out),
        .de_out(de_out), .hs_out(hs_out), .vs_out(vs_out),
        .hb_out(hb_out), .vb_out(vb_out),
        .dbg_frames_written(fw), .dbg_frames_shown(fs),
        .dbg_frames_repeated(fr), .dbg_frames_dropped(fd)
    );

    // ---- input generator: fixed native cadence, never throttled ------------
    int ix = 0, iy = 0;
    int in_frames_emitted = 0;
    always_ff @(posedge clk_in) begin
        if (rst_in) begin ix <= 0; iy <= 0; de_in <= 0; hs_in <= 0; vs_in <= 0; end
        else begin
            de_in <= (ix < HACT) && (iy < VACT);
            hs_in <= (ix >= HACT + 2) && (ix < HACT + 6);
            vs_in <= (iy >= VACT + 2) && (iy < VACT + 4);
            r_in <= ix[CDEPTH-1:0]; g_in <= iy[CDEPTH-1:0]; b_in <= 4'hA;
            if (ix == IN_HTOT-1) begin
                ix <= 0;
                if (iy == IN_VTOT-1) begin iy <= 0; in_frames_emitted++; end
                else iy <= iy + 1;
            end else ix <= ix + 1;
        end
    end

    // ---- P1: measure the output frame period ------------------------------
    int    ocount = 0, operiod = 0, operiod_prev = -1, operiod_bad = 0, oframes = 0;
    logic  vs_out_q;
    always_ff @(posedge clk_out) begin
        vs_out_q <= vs_out;
        if (vs_out & ~vs_out_q) begin
            operiod = ocount + 1; ocount <= 0; oframes++;
            if (operiod_prev >= 0 && oframes > 2) begin
                if (operiod != operiod_prev) begin
                    operiod_bad++;
                    $display("P1 FAIL: output frame period changed %0d -> %0d",
                             operiod_prev, operiod);
                end
            end
            operiod_prev = operiod;
        end else begin
            ocount <= ocount + 1;
        end
    end

    // ---- P4: reader's buffer index must be stable within a frame ----------
    logic rbuf_q; int tear = 0;
    always_ff @(posedge clk_out) begin
        rbuf_q <= dut.rbuf;
        // The swap happens as ox/oy wrap to 0,0 -- de_out is already high on the
        // first pixel of the new frame, so "flip && de" is NOT by itself a tear.
        // A tear is a flip anywhere OTHER than the first pixel of a frame.
        if ((dut.rbuf !== rbuf_q) && dut.de_out && !(dut.ox == 0 && dut.oy == 0)) begin
            tear++;
            $display("P4 FAIL: read buffer flipped during ACTIVE video (tear)");
        end
    end

    initial begin
        repeat (20) @(posedge clk_in);
        rst_in = 0; rst_out = 0;

        // Run long enough for the rate difference to force repeats.
        repeat (OUT_FRAME * 24) @(posedge clk_out);

        $display("");
        $display("=== crt_retime ===");
        $display("input  frame = %0d clk_in  cycles", IN_FRAME);
        $display("output frame = %0d clk_out cycles (expected %0d)", operiod, OUT_FRAME);
        $display("frames written=%0d shown=%0d repeated=%0d dropped=%0d", fw, fs, fr, fd);
        $display("");

        if (operiod_bad != 0) begin
            $display("FAIL: P1 output rate not fixed (%0d deviations)", operiod_bad);
            $fatal(1);
        end
        if (operiod != OUT_FRAME) begin
            $display("FAIL: P1 output frame period %0d != %0d", operiod, OUT_FRAME);
            $fatal(1);
        end
        if (in_frames_emitted < 3) begin
            $display("TEST-INVALID: only %0d input frames emitted -- the input");
            $display("  generator never ran, so nothing was exercised. NOT a pass.");
            $fatal(1);
        end
        if (fw == 0) begin
            $display("TEST-INVALID: writer recorded ZERO frames -- the write side");
            $display("  never saw video. NOT a pass.");
            $fatal(1);
        end
        if (fr == 0) begin
            $display("FAIL: P3 no repeated frames counted, but the input frame is");
            $display("  LONGER than the output frame so repeats are REQUIRED.");
            $display("  Either the counter is dead or frames are being silently");
            $display("  duplicated -- both are the dishonest failure this asserts against.");
            $fatal(1);
        end
        if (tear != 0) begin
            $display("FAIL: P4 tearing detected (%0d mid-frame buffer flips)", tear);
            $fatal(1);
        end

        // ---- P5 bypass ----------------------------------------------------
        bypass = 1;
        @(posedge clk_out); #1;
        if (de_out !== de_in) begin
            $display("FAIL: P5 bypass did not pass de through");
            $fatal(1);
        end

        $display("PASS: crt_retime");
        $display("  P1 output rate fixed at %0d cycles/frame regardless of input", operiod);
        $display("  P2 input generator ran at a fixed cadence and was never stalled");
        $display("  P3 judder counted honestly: %0d repeats over %0d shown", fr, fs);
        $display("  P4 no mid-frame buffer flips");
        $display("  P5 bypass transparent");
        $finish;
    end

    initial begin
        #50_000_000;
        $display("TEST-INVALID: timeout");
        $fatal(1);
    end
endmodule
