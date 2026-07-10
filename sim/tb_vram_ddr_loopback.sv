// tb_vram_ddr_loopback.sv — Phase 0 gate for the VRAM->DDR3 migration.
// Proves stv_vram_ddr_agent round-trips through a FAITHFUL behavioral HPS f2h_sdram1
// Avalon model (ddr3_avalon_model.sv), covering the 9 contract assertions. Also MUTATION-
// TESTS the oracle: a second model instance is driven by deliberately-broken masters
// (command mutated during BUSY, base-0 write) and MUST report violations — otherwise the
// oracle is charitable and the whole gate is worthless (DESIGN-RULES.md §5 coverage-check).
//   iverilog -g2012 -o tbddr.vvp rtl/sdram/stv_vram_ddr_agent.sv sim/ddr3_avalon_model.sv sim/tb_vram_ddr_loopback.sv && vvp tbddr.vvp
`timescale 1ns/1ps
`default_nettype none
module tb_vram_ddr_loopback;
    localparam [28:0] BASE = 29'h6400000;

    reg clk = 0; always #5 clk = ~clk;   // 100 MHz-ish; frequency irrelevant (handshake-driven)
    reg sdram_por = 1;

    // ---- agent (DUT) request interface ----
    reg         tst_wr_req = 0, tst_rd_req = 0;
    reg  [25:0] tst_addr   = 0;
    reg  [63:0] tst_wdata  = 0;
    reg  [ 7:0] tst_be     = 8'hFF;
    reg  [ 7:0] tst_burstcnt = 8'd1;

    // ---- agent <-> main model wires ----
    wire [28:0] a_addr;  wire [7:0] a_burst;  wire a_rd, a_we;  wire [63:0] a_din;  wire [7:0] a_be;
    wire        m_busy;  wire [63:0] m_dout;  wire m_dout_ready; wire [31:0] m_err;
    wire [63:0] t_rdata; wire t_rd_valid, t_busy;

    reg [7:0] cfg_busy = 8'd1, cfg_rlat = 8'd2;

    stv_vram_ddr_agent #(.VRAM_DDR_BASE(BASE)) dut (
        .clk(clk), .sdram_por(sdram_por),
        .tst_wr_req(tst_wr_req), .tst_rd_req(tst_rd_req), .tst_addr(tst_addr),
        .tst_wdata(tst_wdata), .tst_be(tst_be), .tst_burstcnt(tst_burstcnt),
        .tst_rdata(t_rdata), .tst_rd_valid(t_rd_valid), .tst_busy(t_busy),
        .ddram_addr(a_addr), .ddram_burstcnt(a_burst), .ddram_rd(a_rd), .ddram_we(a_we),
        .ddram_din(a_din), .ddram_be(a_be),
        .ddram_busy(m_busy), .ddram_dout(m_dout), .ddram_dout_ready(m_dout_ready) );

    ddr3_avalon_model #(.BASE(BASE), .SW(18)) u_model (
        .clk(clk), .rst(sdram_por), .addr(a_addr), .burstcnt(a_burst), .rd(a_rd), .we(a_we),
        .din(a_din), .be(a_be), .busy(m_busy), .dout(m_dout), .dout_ready(m_dout_ready),
        .cfg_busy(cfg_busy), .cfg_rlat(cfg_rlat), .cfg_maxburst(8'd0), .cfg_gapevery(8'd0),
        .cfg_ignore_be(1'b0), .cfg_write_lat(8'd0), .err_count(m_err) );

    // ---- second model driven directly by adversarial masters (oracle mutation test) ----
    reg  [28:0] x_addr = 0;  reg [7:0] x_burst = 8'd1;  reg x_rd = 0, x_we = 0;
    reg  [63:0] x_din = 0;   reg [7:0] x_be = 8'hFF;
    wire        x_busy;      wire [63:0] x_dout;  wire x_dout_ready;  wire [31:0] x_err;
    ddr3_avalon_model #(.BASE(BASE), .SW(18)) mut_model (
        .clk(clk), .rst(1'b0), .addr(x_addr), .burstcnt(x_burst), .rd(x_rd), .we(x_we),
        .din(x_din), .be(x_be), .busy(x_busy), .dout(x_dout), .dout_ready(x_dout_ready),
        .cfg_busy(8'd6), .cfg_rlat(8'd2), .cfg_maxburst(8'd0), .cfg_gapevery(8'd0),
        .cfg_ignore_be(1'b0), .cfg_write_lat(8'd0), .err_count(x_err) );

    integer tb_err = 0;

    // (assertion 9) agent must never assert RD and WE the same cycle
    always @(posedge clk) if (!sdram_por && a_rd && a_we) begin
        tb_err = tb_err + 1; $display("[tb] ERROR: agent asserted RD and WE in the same cycle"); end

    // ---- read collection: buffer beats on tst_rd_valid + count DOUT_READY pulses ----
    reg         collecting = 0;
    integer     rdn = 0, drdy_cnt = 0;
    reg  [63:0] rdbuf [0:15];
    always @(posedge clk) if (collecting) begin
        if (t_rd_valid)     begin rdbuf[rdn] = t_rdata; rdn = rdn + 1; end
        if (m_dout_ready)   drdy_cnt = drdy_cnt + 1;
    end

    task do_write(input [25:0] a, input [63:0] d, input [7:0] bemask);
        begin
            @(negedge clk); tst_addr=a; tst_wdata=d; tst_be=bemask; tst_wr_req=1;
            @(negedge clk); tst_wr_req=0;
            wait (t_busy == 1'b0);            // agent raised busy on accept; wait for completion
            @(negedge clk);
        end
    endtask

    // issue a burst read of `bc` beats from `a`; results land in rdbuf[0..bc-1], drdy_cnt=#pulses
    task do_read(input [25:0] a, input [7:0] bc);
        begin
            rdn = 0; drdy_cnt = 0; collecting = 1;
            @(negedge clk); tst_addr=a; tst_burstcnt=bc; tst_rd_req=1;
            @(negedge clk); tst_rd_req=0;
            wait (t_busy == 1'b0);
            @(posedge clk);                  // agent's tst_rd_valid lags model dout_ready by 1 cyc:
            @(negedge clk); collecting = 0;  // keep collecting through the last beat's capture posedge
        end
    endtask

    // run the full write/readback suite at the current cfg_busy/cfg_rlat; returns via readbacks
    reg [63:0] P0 = 64'hDEADBEEF_CAFEF00D;
    reg [63:0] P1 = 64'h0123456789ABCDEF;
    reg [63:0] P2 = 64'hFFFFFFFF_00000000;
    reg [63:0] P3 = 64'hA5A5A5A5_5A5A5A5A;

    task run_suite(input [255:0] tag);
        begin
            // (1) single write + bit-exact readback
            do_write(26'h00055, P0, 8'hFF);
            do_read (26'h00055, 8'd1);
            if (drdy_cnt !== 1)      begin tb_err=tb_err+1; $display("[tb] %0s FAIL: single read DOUT_READY count=%0d (want 1)", tag, drdy_cnt); end
            if (rdbuf[0] !== P0)     begin tb_err=tb_err+1; $display("[tb] %0s FAIL: readback %h (want %h)", tag, rdbuf[0], P0); end
            // (5) read data must be a real value, never X (would mean captured on a non-ready cycle)
            if (^rdbuf[0] === 1'bx)  begin tb_err=tb_err+1; $display("[tb] %0s FAIL: readback is X (latched off a non-DOUT_READY cycle)", tag); end

            // (4) burst read beat count + ordering: 4 consecutive beats
            do_write(26'h00100, P0, 8'hFF);
            do_write(26'h00101, P1, 8'hFF);
            do_write(26'h00102, P2, 8'hFF);
            do_write(26'h00103, P3, 8'hFF);
            do_read (26'h00100, 8'd4);
            if (drdy_cnt !== 4)      begin tb_err=tb_err+1; $display("[tb] %0s FAIL: burst DOUT_READY count=%0d (want 4)", tag, drdy_cnt); end
            if (rdn !== 4)           begin tb_err=tb_err+1; $display("[tb] %0s FAIL: burst captured %0d beats (want 4)", tag, rdn); end
            if (rdbuf[0]!==P0||rdbuf[1]!==P1||rdbuf[2]!==P2||rdbuf[3]!==P3) begin
                tb_err=tb_err+1; $display("[tb] %0s FAIL: burst order %h %h %h %h", tag, rdbuf[0],rdbuf[1],rdbuf[2],rdbuf[3]); end

            // byte-enable: write only low 2 bytes over a known word, verify masking
            do_write(26'h00200, 64'hFFFFFFFF_FFFFFFFF, 8'hFF);
            do_write(26'h00200, 64'h00000000_0000BEEF, 8'h03);   // only bytes 0,1
            do_read (26'h00200, 8'd1);
            if (rdbuf[0] !== 64'hFFFFFFFF_FFFFBEEF) begin
                tb_err=tb_err+1; $display("[tb] %0s FAIL: byte-enable readback %h (want FFFFFFFFFFFFBEEF)", tag, rdbuf[0]); end
        end
    endtask

    // ---- adversarial drive of mut_model (prove the oracle traps the bug classes) ----
    task mutate_command_during_busy;
        begin
            @(negedge clk); x_addr = BASE + 29'h00010; x_din = 64'h11; x_be = 8'hFF; x_burst = 8'd1; x_we = 1;
            repeat (2) @(negedge clk);                 // busy is high (cfg_busy=6)
            x_addr = BASE + 29'h00020;                 // ILLEGAL: mutate ADDR while BUSY
            repeat (8) @(negedge clk);                 // let backpressure elapse / commit
            x_we = 0; @(negedge clk);
        end
    endtask

    task write_base0;
        begin
            @(negedge clk); x_addr = 29'h0000000; x_din = 64'h22; x_be = 8'hFF; x_burst = 8'd1; x_we = 1;
            repeat (8) @(negedge clk);                 // ILLEGAL: base-0 address
            x_we = 0; @(negedge clk);
        end
    endtask

    integer err_before;
    initial begin
        // power-on reset
        sdram_por = 1; repeat (4) @(negedge clk); sdram_por = 0; repeat (2) @(negedge clk);

        // ---- (8) latency tolerance: identical readback at two profiles ----
        cfg_busy = 8'd1; cfg_rlat = 8'd2; run_suite("cfg{busy=1,rlat=2}");
        cfg_busy = 8'd6; cfg_rlat = 8'd6; run_suite("cfg{busy=6,rlat=6}");

        // ---- (7) reset mid-transaction: agent must return to IDLE cleanly ----
        @(negedge clk); tst_addr=26'h003AA; tst_wdata=64'hCC; tst_be=8'hFF; tst_burstcnt=8'd1; tst_wr_req=1;
        @(negedge clk); tst_wr_req=0;
        @(negedge clk);                        // mid write handshake
        sdram_por = 1; @(negedge clk); @(negedge clk); sdram_por = 0; @(negedge clk);
        if (t_busy !== 1'b0) begin tb_err=tb_err+1; $display("[tb] FAIL: agent busy after sdram_por reset"); end
        if (a_rd || a_we)    begin tb_err=tb_err+1; $display("[tb] FAIL: agent driving RD/WE after reset"); end
        // agent must still work after reset
        do_write(26'h003AB, 64'h1234, 8'hFF); do_read(26'h003AB, 8'd1);
        if (rdbuf[0] !== 64'h1234) begin tb_err=tb_err+1; $display("[tb] FAIL: post-reset readback %h (want 1234)", rdbuf[0]); end

        // burstcnt=0 hardening: agent must treat 0 as 1 beat and NOT hang (else timeout)
        do_write(26'h003C0, 64'h00000000_000000BB, 8'hFF); do_read(26'h003C0, 8'd0);
        if (rdn !== 1 || rdbuf[0] !== 64'h00000000_000000BB) begin
            tb_err=tb_err+1; $display("[tb] FAIL: burstcnt=0 guard (rdn=%0d rdbuf0=%h, want 1/BB)", rdn, rdbuf[0]); end
        else $display("[tb] ok: burstcnt=0 treated as 1 beat (no hang)");

        // ---- main-path oracle must have flagged NOTHING (agent is correct) ----
        if (m_err !== 0) begin tb_err=tb_err+1; $display("[tb] FAIL: main model reported %0d violations on the correct agent", m_err); end

        // ---- (2/1/6) MUTATION TESTS: the oracle MUST catch these ----
        err_before = x_err;
        mutate_command_during_busy;
        if (x_err <= err_before) begin tb_err=tb_err+1; $display("[tb] FAIL(coverage): oracle did NOT catch command-mutation-during-BUSY"); end
        else $display("[tb] ok: oracle caught command-mutation-during-BUSY (err %0d->%0d)", err_before, x_err);

        err_before = x_err;
        write_base0;
        if (x_err <= err_before) begin tb_err=tb_err+1; $display("[tb] FAIL(coverage): oracle did NOT catch base-0 write"); end
        else $display("[tb] ok: oracle caught base-0 write (err %0d->%0d)", err_before, x_err);

        // ---- verdict ----
        if (tb_err == 0) $display("RESULT: PASS -- P0 DDR3 loopback verified (9 assertions + oracle mutation coverage).");
        else             $display("RESULT: FAIL -- %0d error(s).", tb_err);
        $finish;
    end
    initial begin #2000000; $display("RESULT: FAIL -- TIMEOUT"); $finish; end
endmodule
`default_nettype wire
