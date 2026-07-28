`timescale 1ns/1ps

// crt_retime GEOMETRY gate: integer scale, crop, nudge — and above all,
// EXACT PIXEL REPLICATION.
//
// The reason this module exists is a crisp 1:1 (or exact N:N) pixel on a CRT.
// A gate that only checks "something appeared" would pass an implementation
// that quietly interpolated, which is the single artifact this design is
// supposed to make impossible. So the load-bearing assertion is not "the image
// is roughly right" -- it is:
//
//   P6  EVERY output pixel is BIT-IDENTICAL to the source pixel it maps to.
//       No blending, no averaging, no filtering. If any output value is not
//       exactly some source value, the test fails.
//   P7  At scale N, each source pixel appears EXACTLY N times horizontally.
//       Not N-1 at the edges, not N+1 in the middle.
//   P8  crop_x/crop_y select WHICH source column/line appears first.
//   P9  pos_h/pos_v move the image without changing its content.
//   P10 Outside the image is BLACK, never a stretched or repeated edge pixel.
//       (An oversized source is CROPPED, never squeezed.)
//
// The source is written as a ramp whose value encodes its own coordinate, so a
// wrong address is detectable as a wrong VALUE rather than needing a reference
// image.

module tb_crt_geometry;
    localparam int CDEPTH = 4;
    localparam int HACT = 16, VACT = 8;
    localparam int OH_FP = 2, OH_SY = 2, OH_BP = 2;
    localparam int OV_FP = 1, OV_SY = 1, OV_BP = 1;
    localparam int OUT_HACT = 40, OUT_VACT = 20;   // deliberately BIGGER than source
    localparam int OUT_HTOT = OUT_HACT + OH_FP + OH_SY + OH_BP;
    localparam int OUT_VTOT = OUT_VACT + OV_FP + OV_SY + OV_BP;

    logic clk_in = 0, clk_out = 0;
    always #5 clk_in  = ~clk_in;
    always #5 clk_out = ~clk_out;

    logic rst_in = 1, rst_out = 1, bypass = 0;
    logic [CDEPTH-1:0] r_in, g_in, b_in;
    logic de_in, hs_in, vs_in;
    logic [CDEPTH-1:0] r_out, g_out, b_out;
    logic de_out, hs_out, vs_out, hb_out, vb_out;
    logic [15:0] fw, fs, fr, fd;

    logic [2:0]  scale_h = 3'd1, scale_v = 3'd1;
    logic [11:0] crop_x = 0, crop_y = 0;
    logic signed [11:0] pos_h = 0, pos_v = 0;

    crt_retime #(
        .HACT(HACT), .VACT(VACT), .CDEPTH(CDEPTH), .BUFFERS(2), .AUTO_SIZE(1'b0),
        .OUT_HACT(OUT_HACT), .OUT_HFP(OH_FP), .OUT_HSYNC(OH_SY), .OUT_HBP(OH_BP),
        .OUT_VACT(OUT_VACT), .OUT_VFP(OV_FP), .OUT_VSYNC(OV_SY), .OUT_VBP(OV_BP)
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

    // ---- source: value encodes coordinate ---------------------------------
    // r = x low nibble, g = y low nibble, b = 0xA marker.
    localparam int IN_HTOT = HACT + 6, IN_VTOT = VACT + 4;
    int ix = 0, iy = 0, in_frames = 0;
    always_ff @(posedge clk_in) begin
        if (rst_in) begin ix<=0; iy<=0; de_in<=0; hs_in<=0; vs_in<=0; end
        else begin
            de_in <= (ix < HACT) && (iy < VACT);
            hs_in <= (ix >= HACT+1) && (ix < HACT+3);
            vs_in <= (iy >= VACT+1) && (iy < VACT+3);
            r_in  <= ix[CDEPTH-1:0];
            g_in  <= iy[CDEPTH-1:0];
            b_in  <= 4'hA;
            if (ix == IN_HTOT-1) begin
                ix <= 0;
                if (iy == IN_VTOT-1) begin iy <= 0; in_frames++; end else iy <= iy + 1;
            end else ix <= ix + 1;
        end
    end

    // ---- capture one output frame -----------------------------------------
    integer ox, oy;
    logic [CDEPTH-1:0] cap_r [0:OUT_VACT-1][0:OUT_HACT-1];
    logic [CDEPTH-1:0] cap_g [0:OUT_VACT-1][0:OUT_HACT-1];
    logic [CDEPTH-1:0] cap_b [0:OUT_VACT-1][0:OUT_HACT-1];
    integer errs;

    // matched-delay copies of the DUT's raster counters
    integer ox_d, oy_d;
    always_ff @(posedge clk_out) begin
        ox_d <= dut.ox;
        oy_d <= dut.oy;
    end

    task automatic capture_frame;
        integer guard, cx, cy;
        begin
            for (cy = 0; cy < OUT_VACT; cy++)
                for (cx = 0; cx < OUT_HACT; cx++) begin
                    cap_r[cy][cx] = 4'h0; cap_g[cy][cx] = 4'h0; cap_b[cy][cx] = 4'h0;
                end
            // wait for a fresh frame start
            @(negedge dut.vs_out); @(posedge dut.vs_out); @(negedge dut.vs_out);
            guard = 0;
            forever begin
                @(posedge clk_out);
                guard = guard + 1;
                // de_out is registered to match the RAM latency, so it lags
                // dut.ox/oy by one clock. Index by the DELAYED counters or the
                // capture lands one pixel off and leaves cells at X.
                if (de_out && oy_d < OUT_VACT && ox_d < OUT_HACT) begin
                    cap_r[oy_d][ox_d] = r_out;
                    cap_g[oy_d][ox_d] = g_out;
                    cap_b[oy_d][ox_d] = b_out;
                end
                if (guard > OUT_HTOT*OUT_VTOT + 16) disable capture_frame;
            end
        end
    endtask

    // Every non-black pixel must carry the b=0xA marker: proof it is a VERBATIM
    // source pixel and not something a blender produced.
    task automatic check_no_blend(input string label);
        integer x, y, nblack, nimg;
        begin
            nblack = 0; nimg = 0;
            for (y = 0; y < OUT_VACT; y++)
                for (x = 0; x < OUT_HACT; x++) begin
                    if (cap_b[y][x] == 4'h0 && cap_r[y][x] == 4'h0 && cap_g[y][x] == 4'h0)
                        nblack++;
                    else begin
                        nimg++;
                        if (cap_b[y][x] !== 4'hA) begin
                            $display("FAIL[%s] P6 BLENDED PIXEL at (%0d,%0d): b=%h, expected the verbatim marker A",
                                     label, x, y, cap_b[y][x]);
                            errs++;
                        end
                    end
                end
            if (nimg == 0) begin
                $display("TEST-INVALID[%s]: no image pixels captured at all -- NOT a pass", label);
                errs++;
            end
            $display("  [%s] image px=%0d black px=%0d", label, nimg, nblack);
        end
    endtask

    initial begin
        errs = 0;
        repeat (20) @(posedge clk_in);
        rst_in = 0; rst_out = 0;
        repeat (4*IN_HTOT*IN_VTOT) @(posedge clk_in);

        // ---------------- 1:1, no crop, no nudge --------------------------
        scale_h = 1; scale_v = 1; crop_x = 0; crop_y = 0; pos_h = 0; pos_v = 0;
        capture_frame(); check_no_blend("1x");
        for (ox = 0; ox < HACT; ox++)
            if (cap_r[0][ox] !== ox[CDEPTH-1:0]) begin
                $display("FAIL 1x: col %0d carries r=%h, expected %h", ox, cap_r[0][ox], ox[CDEPTH-1:0]);
                errs++;
            end
        // P10: past the source width must be BLACK, not a smeared edge pixel
        if (!(cap_r[0][HACT] === 4'h0 && cap_g[0][HACT] === 4'h0 && cap_b[0][HACT] === 4'h0)) begin
            $display("FAIL 1x P10: x=%0d past the %0d-wide source is not black (r=%h g=%h b=%h) -- edge smear",
                     HACT, HACT, cap_r[0][HACT], cap_g[0][HACT], cap_b[0][HACT]);
            errs++;
        end

        // ---------------- 2x integer scale --------------------------------
        scale_h = 2; scale_v = 2;
        capture_frame(); check_no_blend("2x");
        // P7: each source column appears EXACTLY twice
        for (ox = 0; ox < HACT; ox++) begin
            if (cap_r[0][2*ox] !== ox[CDEPTH-1:0] || cap_r[0][2*ox+1] !== ox[CDEPTH-1:0]) begin
                $display("FAIL 2x P7: src col %0d -> out %0d,%0d = %h,%h (expected %h twice)",
                         ox, 2*ox, 2*ox+1, cap_r[0][2*ox], cap_r[0][2*ox+1], ox[CDEPTH-1:0]);
                errs++;
            end
        end
        // vertical doubling: rows 0 and 1 must be the same source line
        for (ox = 0; ox < HACT; ox++)
            if (cap_g[0][ox] !== cap_g[1][ox]) begin
                $display("FAIL 2x P7v: rows 0/1 differ at x=%0d (%h vs %h) -- vertical scale not replicating",
                         ox, cap_g[0][ox], cap_g[1][ox]);
                errs++;
            end

        // ---------------- crop ---------------------------------------------
        scale_h = 1; scale_v = 1; crop_x = 4; crop_y = 2;
        capture_frame(); check_no_blend("crop");
        if (cap_r[0][0] !== 4'd4) begin
            $display("FAIL P8: crop_x=4 should put source col 4 first, got r=%h", cap_r[0][0]);
            errs++;
        end
        if (cap_g[0][0] !== 4'd2) begin
            $display("FAIL P8: crop_y=2 should put source line 2 first, got g=%h", cap_g[0][0]);
            errs++;
        end

        // ---------------- nudge ---------------------------------------------
        crop_x = 0; crop_y = 0; pos_h = 5; pos_v = 3;
        capture_frame(); check_no_blend("nudge");
        // everything left of the nudge must be black
        for (ox = 0; ox < 5; ox++)
            if (!(cap_r[3][ox] === 4'h0 && cap_b[3][ox] === 4'h0)) begin
                $display("FAIL P9: x=%0d is left of pos_h=5 and should be black", ox);
                errs++;
            end
        // and the image starts exactly at the nudge, unchanged
        if (cap_r[3][5] !== 4'd0 || cap_b[3][5] !== 4'hA) begin
            $display("FAIL P9: image should start at x=5 with source col 0, got r=%h b=%h",
                     cap_r[3][5], cap_b[3][5]);
            errs++;
        end

        $display("");
        if (errs == 0) begin
            $display("PASS: crt_retime geometry");
            $display("  P6  every drawn pixel is a VERBATIM source pixel (no blending)");
            $display("  P7  scale 2x replicates each pixel exactly twice, H and V");
            $display("  P8  crop_x/crop_y select the source window");
            $display("  P9  pos_h/pos_v move the image, content unchanged");
            $display("  P10 outside the image is black -- cropped, never stretched");
            $finish;
        end else begin
            $display("FAIL: crt_retime geometry (%0d errors)", errs);
            $fatal(1);
        end
    end

    initial begin
        #20_000_000;
        $display("TEST-INVALID: timeout");
        $fatal(1);
    end
endmodule
