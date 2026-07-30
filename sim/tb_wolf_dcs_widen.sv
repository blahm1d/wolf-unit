`timescale 1ns/1ps

// DCS download-window widening gate (4 MB -> 8 MB, 2026-07-30).
//
// THE BUG THIS GATE PINS DOWN: community five-chip DCS sets (NBA Jam TE SE
// 5.0.5, U2-U6 = 5 MB) overflowed the old 22-bit download window -- U6's bytes
// wrapped to offset 0 and OVERWROTE U2's ADSP boot page, so the DCS never
// synced. The fix widens the byte address to 23 bits (8 MB, chip select
// [22:20], sockets U2..U9) through the whole path:
//   ioctl push -> wolf_gfxdl_fifo -> wolf_dcs_ddr_top -> DDR3 window
//   and back out through the rom_req/rom_addr beat port.
//
// THREE PHASES, each a distinct claim:
//   A. FIVE-CHIP DOWNLOAD: beat-aligned runs across the 8 MB range (incl. the
//      exact old wrap boundary 0x400000 and the 8 MB top 0x7FF000) land at
//      distinct DDR addresses -- the low window (U2 boot page) SURVIVES a
//      5 MB download. Under the old wrap this readback fails at run 0.
//   B. HIGH READBACK: the rom beat port returns byte-exact data for
//      addresses >= 4 MB (bank bit 10 reaches the ROM, chips U6+).
//   C. FOUR-CHIP IDENTITY (regression): with a <= 4 MB stream, EVERY accepted
//      DDR write address equals DCS_DDR_BASE + byte>>3 and stays inside the
//      old 4 MB window -- bit-identical to the pre-widening mapping, so
//      MK3/UMK3/Hangtime/Max-Hangtime images are untouched by this change.
//
// The DDR3 slave is the faithful cab-proven oracle (ddr3_avalon_model) with
// backpressure, read latency and posted writes enabled -- not a charitable
// zero-latency array.

module tb_wolf_dcs_widen;
    localparam [28:0] DCS_BASE = 29'h6c00000;   // must match wolf_dcs_ddr_top default

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg sdram_por = 1'b1;

    // ---- push side (emulates dcs_download & ioctl_wr at the emu top) --------
    reg         push = 1'b0;
    reg  [22:0] push_a = 23'd0;
    reg  [7:0]  push_d = 8'd0;
    wire        fifo_wait, fifo_idle;

    wire        dl_wr, dl_ack;
    wire [24:0] dl_addr;
    wire [7:0]  dl_data;

    wolf_gfxdl_fifo u_fifo (
        .clk(clk), .sdram_por(sdram_por),
        .push(push), .push_addr({2'b00, push_a}), .push_data(push_d),
        .wait_o(fifo_wait), .idle_o(fifo_idle),
        .dl_wr(dl_wr), .dl_addr(dl_addr), .dl_data(dl_data), .dl_ack(dl_ack),
        .dbg_pushes());

    // ---- DUT: the widened DCS DDR3 store ------------------------------------
    reg         rom_req = 1'b0;
    reg  [19:0] rom_addr = 20'd0;
    wire        rom_rdy;
    wire [63:0] rom_q;
    wire        dl_busy;

    wire [28:0] dd_addr;  wire [7:0] dd_bc;  wire dd_rd, dd_we;
    wire [63:0] dd_din;   wire [7:0] dd_be;  wire dd_busy;
    wire [63:0] dd_dout;  wire dd_dready;

    wolf_dcs_ddr_top u_dut (
        .clk(clk), .sdram_por(sdram_por),
        .dl_wr(dl_wr), .dl_addr(dl_addr[22:0]), .dl_data(dl_data),
        .dl_ack(dl_ack), .dl_busy(dl_busy),
        .rom_req(rom_req), .rom_addr(rom_addr), .rom_rdy(rom_rdy), .rom_q(rom_q),
        .ddram_addr(dd_addr), .ddram_burstcnt(dd_bc),
        .ddram_rd(dd_rd), .ddram_we(dd_we), .ddram_din(dd_din), .ddram_be(dd_be),
        .ddram_busy(dd_busy), .ddram_dout(dd_dout), .ddram_dout_ready(dd_dready));

    wire [31:0] ddr_errs;
    ddr3_avalon_model #(.BASE(DCS_BASE), .SW(20), .INIT_MEM(1)) u_ddr (
        .clk(clk), .rst(sdram_por),
        .addr(dd_addr), .burstcnt(dd_bc), .rd(dd_rd), .we(dd_we),
        .din(dd_din), .be(dd_be),
        .busy(dd_busy), .dout(dd_dout), .dout_ready(dd_dready),
        .cfg_busy(8'd2), .cfg_rlat(8'd3),
        .cfg_maxburst(8'd0), .cfg_gapevery(8'd0),
        .cfg_ignore_be(1'b0), .cfg_write_lat(8'd2),
        .err_count(ddr_errs));

    // ---- per-address pattern (salted so phases can't alias each other) ------
    reg [7:0] salt;
    function [7:0] pat(input [22:0] a);
        pat = a[7:0] ^ a[15:8] ^ {1'b0, a[22:16]} ^ salt;
    endfunction

    // ---- Phase C write-address identity snoop -------------------------------
    // Every accepted single-beat write is checked against the expected queue
    // (built from the pushed byte stream): addr == BASE + byte>>3, in order.
    reg         idcheck_en;
    reg  [28:0] exp_beat [0:262143];    // up to 2 MB of pushed beats
    integer     exp_wp, exp_rp;
    integer     id_errs;
    always @(posedge clk) begin
        if (idcheck_en && dd_we && !dd_busy) begin
            if (exp_rp >= exp_wp) begin
                id_errs = id_errs + 1;
                $display("FAIL[C]: unexpected extra DDR write at %h", dd_addr);
            end else begin
                if (dd_addr !== exp_beat[exp_rp]) begin
                    id_errs = id_errs + 1;
                    $display("FAIL[C]: write addr %h != legacy mapping %h", dd_addr, exp_beat[exp_rp]);
                end
                if (dd_addr >= DCS_BASE + 29'h80000) begin
                    id_errs = id_errs + 1;
                    $display("FAIL[C]: 4-chip write %h escaped the old 4 MB window", dd_addr);
                end
                exp_rp = exp_rp + 1;
            end
        end
    end

    // ---- push helper: one byte, honoring HWM backpressure -------------------
    task push_byte(input [22:0] a);
        begin
            while (fifo_wait) @(posedge clk);
            push   <= 1'b1;
            push_a <= a;
            push_d <= pat(a);
            if (idcheck_en && a[2:0] == 3'b111) begin
                exp_beat[exp_wp] = DCS_BASE + {9'd0, a[22:3]};
                exp_wp = exp_wp + 1;
            end
            @(posedge clk);
            push <= 1'b0;
        end
    endtask

    task push_run(input [22:0] base, input integer nbytes);
        integer i;
        begin
            for (i = 0; i < nbytes; i = i + 1)
                push_byte(base + i[22:0]);
        end
    endtask

    task wait_drain;
        begin
            @(posedge clk);
            while (!fifo_idle || dl_busy) @(posedge clk);
            repeat (8) @(posedge clk);
        end
    endtask

    // ---- beat readback vs expected pattern ----------------------------------
    integer rd_errs;
    task check_run(input [22:0] base, input integer nbytes, input [127:0] tag);
        integer b, lane;
        reg [22:0] a;
        begin
            for (b = 0; b < nbytes/8; b = b + 1) begin
                rom_addr <= base[22:3] + b[19:0];
                rom_req  <= 1'b1;
                @(posedge clk);
                while (!rom_rdy) @(posedge clk);
                for (lane = 0; lane < 8; lane = lane + 1) begin
                    a = {base[22:3] + b[19:0], 3'b000} + lane[22:0];
                    if (rom_q[8*lane +: 8] !== pat(a)) begin
                        rd_errs = rd_errs + 1;
                        if (rd_errs < 20)
                            $display("FAIL[%0s]: byte %h got %02x want %02x",
                                     tag, a, rom_q[8*lane +: 8], pat(a));
                    end
                end
                rom_req <= 1'b0;
                @(posedge clk);
            end
        end
    endtask

    integer phase_a_errs;
    initial begin
        salt = 8'h5A; idcheck_en = 1'b0; exp_wp = 0; exp_rp = 0;
        id_errs = 0; rd_errs = 0; phase_a_errs = 0;
        repeat (10) @(posedge clk);
        sdram_por <= 1'b0;
        repeat (10) @(posedge clk);

        // ================= Phase A: five-chip-style download =================
        // Runs cover: U2 boot page, U2/U3 seam, the OLD WRAP BOUNDARY (4 MB),
        // the five-chip tail (5 MB region), and the top of the 8 MB window.
        push_run(23'h000000, 4096);          // U2 boot page
        push_run(23'h0FF000, 8192);          // U2/U3 seam
        push_run(23'h3FF000, 8192);          // old 4 MB wrap boundary (U5/U6 seam)
        push_run(23'h4FF000, 4096);          // inside U6 (five-chip tail)
        push_run(23'h7FF000, 4096);          // top of the 8 MB window (U9 tail)
        wait_drain;

        // Readback EVERYTHING, low window first: under the old 22-bit wrap the
        // 0x400000+ runs would have landed on 0x000000+ and this fails at once.
        check_run(23'h000000, 4096, "A:U2");
        check_run(23'h0FF000, 8192, "A:U2/U3");
        check_run(23'h3FF000, 8192, "B:4MB");
        check_run(23'h4FF000, 4096, "B:U6");
        check_run(23'h7FF000, 4096, "B:top");
        phase_a_errs = rd_errs;
        if (phase_a_errs == 0)
            $display("PHASE A+B OK: 5-chip download lands distinct, >=4 MB readback byte-exact");

        // ================= Phase C: four-chip identity =======================
        sdram_por <= 1'b1; repeat (6) @(posedge clk);
        sdram_por <= 1'b0; repeat (10) @(posedge clk);
        salt = 8'hC3; idcheck_en = 1'b1; exp_wp = 0; exp_rp = 0;
        push_run(23'h000000, 262144);        // linear 256 KB head (as a real MRA streams)
        push_run(23'h3FF000, 4096);          // top of the legacy 4 MB image
        wait_drain;
        if (exp_rp != exp_wp) begin
            id_errs = id_errs + 1;
            $display("FAIL[C]: %0d beats pushed but only %0d DDR writes accepted", exp_wp, exp_rp);
        end
        idcheck_en = 1'b0;
        check_run(23'h000000, 4096,  "C:head");
        check_run(23'h3FF000, 4096,  "C:tail");
        if (id_errs == 0 && rd_errs == phase_a_errs)
            $display("PHASE C OK: %0d accepted writes all match legacy BASE+byte>>3 inside 4 MB", exp_rp);

        if (ddr_errs !== 32'd0) begin
            $display("FAIL: ddr3_avalon_model flagged %0d protocol/window violations", ddr_errs);
            $fatal(1);
        end
        if (rd_errs != 0 || id_errs != 0) begin
            $display("FAIL: %0d readback errors, %0d identity errors", rd_errs, id_errs);
            $fatal(1);
        end
        $display("PASS wolf_dcs_widen");
        $finish;
    end

    initial begin
        #80_000_000;   // 80 ms wall guard
        $display("TEST-INVALID: timeout");
        $fatal(1);
    end
endmodule
