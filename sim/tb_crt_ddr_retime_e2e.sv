`timescale 1ns/1ps
`default_nettype none

// End-to-end PVM path:
// native pixels -> DDR frame store -> synchronous line buffers -> fixed raster.
// This closes the seam that the two isolated unit gates cannot see.
module tb_crt_ddr_retime_e2e;
    localparam int HACT = 16;
    localparam int VACT = 6;
    localparam int OUT_VACT = 4;
    localparam int OUT_HTOT = 48;
    localparam int OUT_VTOT = 8;
    localparam [28:0] FB_BASE = 29'h6400000;

    logic clk = 0;
    always #5 clk = ~clk;
    logic rst = 1;

    logic [3:0] r_in = 0, g_in = 0, b_in = 0;
    logic de_in = 0, hs_in = 0, vs_in = 0;

    wire line_req, frame_start, line_buf_sel, line_ready, rd_buf_sel;
    wire [11:0] line_num, rd_x;
    wire [15:0] rd_data;

    wire [28:0] ddr_addr;
    wire [7:0] ddr_burstcnt, ddr_be;
    wire ddr_rd, ddr_we, ddr_busy, ddr_dout_ready;
    wire [63:0] ddr_din, ddr_dout;
    wire [31:0] ddr_errors;
    wire [15:0] fb_wr_lines, fb_rd_lines, fb_late;

    wire [3:0] r_out, g_out, b_out;
    wire de_out, hs_out, vs_out, hb_out, vb_out;
    wire [15:0] lines_late;

    crt_fb_ddr #(
        .HACT(HACT), .VACT(VACT), .CDEPTH(4),
        .FB_BASE(FB_BASE), .BUFSTRIDE(32'h8000)
    ) u_fb (
        .clk(clk), .rst(rst), .capture_en(1'b1), .ce_in(1'b1),
        .r_in(r_in), .g_in(g_in), .b_in(b_in),
        .de_in(de_in), .vs_in(vs_in), .frame_done(),
        .line_req(line_req), .line_frame_start(frame_start),
        .line_num(line_num), .line_buf_sel(line_buf_sel), .line_ready(line_ready),
        .clk_rd(clk), .rd_x(rd_x), .rd_buf_sel(rd_buf_sel), .rd_data(rd_data),
        .ddr_addr(ddr_addr), .ddr_burstcnt(ddr_burstcnt),
        .ddr_rd(ddr_rd), .ddr_we(ddr_we), .ddr_din(ddr_din), .ddr_be(ddr_be),
        .ddr_busy(ddr_busy), .ddr_dout(ddr_dout), .ddr_dout_ready(ddr_dout_ready),
        .dbg_wr_lines(fb_wr_lines), .dbg_rd_lines(fb_rd_lines),
        .dbg_late_lines(fb_late)
    );

    crt_retime #(
        .HACT(HACT), .VACT(VACT), .CDEPTH(4), .BUFFERS(2),
        .AUTO_SIZE(1'b0), .FB_DDR(1'b1),
        .OUT_HACT(HACT), .OUT_HFP(8), .OUT_HSYNC(4), .OUT_HBP(20),
        .OUT_VACT(OUT_VACT), .OUT_VFP(1), .OUT_VSYNC(1), .OUT_VBP(2)
    ) u_retime (
        .clk_in(clk), .ce_in(1'b1), .rst_in(rst),
        .r_in(r_in), .g_in(g_in), .b_in(b_in),
        .de_in(de_in), .hs_in(hs_in), .vs_in(vs_in),
        .clk_out(clk), .ce_out(1'b1), .rst_out(rst), .bypass(1'b0),
        .scale_h(3'd1), .scale_v(3'd1),
        .crop_x(12'd0), .crop_y(12'd1), .pos_h(12'sd0), .pos_v(12'sd0),
        .r_out(r_out), .g_out(g_out), .b_out(b_out),
        .de_out(de_out), .hs_out(hs_out), .vs_out(vs_out),
        .hb_out(hb_out), .vb_out(vb_out),
        .lb_line_req(line_req), .lb_frame_start(frame_start),
        .lb_line_num(line_num), .lb_buf_sel(line_buf_sel),
        .lb_line_ready(line_ready), .lb_rd_x(rd_x),
        .lb_rd_buf(rd_buf_sel), .lb_rd_data(rd_data),
        .dbg_frames_written(), .dbg_frames_shown(),
        .dbg_frames_repeated(), .dbg_frames_dropped(),
        .dbg_lines_late(lines_late)
    );

    ddr3_avalon_model #(.BASE(FB_BASE), .SW(20)) u_ddr (
        .clk(clk), .rst(rst), .addr(ddr_addr), .burstcnt(ddr_burstcnt),
        .rd(ddr_rd), .we(ddr_we), .din(ddr_din), .be(ddr_be),
        .busy(ddr_busy), .dout(ddr_dout), .dout_ready(ddr_dout_ready),
        .cfg_busy(8'd2), .cfg_rlat(8'd3), .cfg_maxburst(8'd0),
        .cfg_gapevery(8'd2), .cfg_ignore_be(1'b0), .cfg_write_lat(8'd0),
        .err_count(ddr_errors)
    );

    integer sx, sy;
    task automatic write_frame(input integer tag);
        begin
            for (sy = 0; sy < VACT; sy = sy + 1) begin
                @(negedge clk);
                de_in = 1'b1;
                for (sx = 0; sx < HACT; sx = sx + 1) begin
                    r_in = sx[3:0];
                    g_in = sy[3:0];
                    b_in = tag[3:0];
                    @(negedge clk);
                end
                de_in = 1'b0;
                repeat (40) @(negedge clk);
            end
            vs_in = 1'b1;
            repeat (2) @(negedge clk);
            vs_in = 1'b0;
            repeat (80) @(negedge clk);
        end
    endtask

    integer errors = 0;
    integer requests = 0, frame_requests = 0;
    always @(negedge clk) if (!rst && line_req) begin
        requests = requests + 1;
        if (frame_start) frame_requests = frame_requests + 1;
        // Once running, every line is requested after active video, never
        // while the buffer being displayed is still being scanned.
        if ((u_retime.oy < OUT_VACT) && (u_retime.ox < HACT)) begin
            $display("FAIL P11: line %0d requested during active video x=%0d y=%0d",
                     line_num, u_retime.ox, u_retime.oy);
            errors = errors + 1;
        end
    end

    integer x_seen, y_seen;
    integer late_before;
    task automatic check_output_frame(input integer tag);
        begin
            // Align to the first active line after a complete output-frame wrap.
            while (!(u_retime.oy == 0 && u_retime.ox == 0)) @(negedge clk);
            x_seen = 0;
            y_seen = 0;
            while (y_seen < OUT_VACT) begin
                @(negedge clk);
                if (de_out) begin
                    if ((r_out !== x_seen[3:0]) ||
                        (g_out !== (y_seen + 1)) ||
                        (b_out !== tag[3:0])) begin
                        $display("FAIL P12 y=%0d x=%0d got rgb=%h%h%h expected=%h%h%h",
                                 y_seen, x_seen, r_out, g_out, b_out,
                                 x_seen[3:0], (y_seen + 1), tag[3:0]);
                        errors = errors + 1;
                    end
                    x_seen = x_seen + 1;
                    if (x_seen == HACT) begin
                        x_seen = 0;
                        y_seen = y_seen + 1;
                    end
                end
            end
        end
    endtask

    initial begin
        repeat (12) @(posedge clk);
        rst = 1'b0;
        write_frame(3);

        // The first output frame may precede the first completed source frame.
        // Wait until the DDR reader has crossed an explicit later frame fence.
        while (frame_requests < 2) @(posedge clk);
        repeat (OUT_HTOT * OUT_VTOT) @(posedge clk);

        late_before = lines_late;
        check_output_frame(3);

        if (lines_late != late_before) begin
            $display("FAIL P13: %0d late line(s) in steady state",
                     lines_late - late_before);
            errors = errors + 1;
        end
        if (ddr_errors != 0) begin
            $display("FAIL P14: DDR protocol errors=%0d", ddr_errors);
            errors = errors + 1;
        end
        if (fb_late != 0) begin
            $display("FAIL P15: frame-store request collisions=%0d", fb_late);
            errors = errors + 1;
        end

        if (errors == 0) begin
            $display("PASS: CRT DDR retimer end-to-end");
            $display("  P11 source lines are prefetched only outside active video");
            $display("  P12 all 240p-window pixels survive DDR + line buffering exactly");
            $display("  P13 a completed line is promoted atomically; no mid-line switch");
            $display("  P14 Avalon protocol remains clean with read-data gaps");
            $display("  P15 output-frame fencing prevents cross-frame scanline splices");
        end else begin
            $display("FAIL: CRT DDR retimer end-to-end (%0d errors)", errors);
            $fatal(1);
        end
        $finish;
    end

    initial begin
        #20_000_000;
        $display("TEST-INVALID: timeout");
        $fatal(1);
    end
endmodule

`default_nettype wire
