`timescale 1ns/1ps

// Board-level glue contract: Hangtime/Open Ice status polarity, command write,
// output-read auto-ack, and FIFO-paced mono DAC output. The ADSP ROM responder
// is deliberately minimal; instruction semantics remain covered by dcs-core's
// F19 replay.
module tb_wolf_dcs_board;
    localparam integer CLK_HZ = 80000000;
    localparam integer DCS_CORE_HZ = 32000000;
    localparam integer DAC_DIV = CLK_HZ / 31250;
    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg rst = 1'b1;
    reg host_reset = 1'b0;
    reg host_cmd_wr = 1'b0;
    reg [7:0] host_cmd_data = 8'h00;
    reg host_resp_rd = 1'b0;
    wire [7:0] host_resp_data;
    wire [15:0] host_status;
    wire rom_req;
    wire [18:0] rom_addr;
    wire signed [15:0] audio;

    // A deterministic one-cycle external beat response is enough for this
    // wrapper test; dcs_mem's own test checks variable-latency cache fills.
    wire rom_rdy = rom_req;
    reg [63:0] rom_q;
    integer qi;
    always @* begin
        rom_q = 64'd0;
        for (qi = 0; qi < 8; qi = qi + 1)
            rom_q[8*qi +: 8] = dut.u_adsp.u_mem.rom_byte({rom_addr, 3'b000} + qi);
    end

    wolf_dcs_board #(
        .CLK_HZ(CLK_HZ), .DCS_CORE_HZ(DCS_CORE_HZ),
        .DCS_PMFILE("sim/dcs_empty_pm.hex"),
        .STARTUP_RAMP_BITS(3),
        .RESET_FADE_BITS(3)
    ) dut (
        .clk(clk), .rst(rst), .host_reset(host_reset),
        .host_cmd_wr(host_cmd_wr), .host_cmd_data(host_cmd_data),
        .host_resp_rd(host_resp_rd), .host_resp_data(host_resp_data),
        .host_status(host_status),
        .rom_req(rom_req), .rom_addr(rom_addr), .rom_rdy(rom_rdy), .rom_q(rom_q),
        .audio(audio)
    );

    integer fails = 0;
    integer ce_count = 0;
    integer slot_count = 0;
    integer stale_pushes = 0;
    task automatic check(input [255:0] name, input [15:0] got, input [15:0] exp);
        if (got !== exp) begin
            $display("FAIL %0s got=%04x expected=%04x", name, got, exp);
            fails = fails + 1;
        end else
            $display("ok   %0s = %04x", name, got);
    endtask

    initial begin
        repeat (3) @(posedge clk);
        rst = 1'b0;
        @(posedge clk);
        check("idle status", host_status, 16'h0c00);

        // Over an integral 1 us window at the fitted 80 MHz clock, the phase
        // accumulator must issue exactly 32 ADSP enables (32 MHz average).
        ce_count = 0;
        repeat (80) begin
            @(posedge clk);
            if (dut.dcs_ce) ce_count = ce_count + 1;
        end
        check("80MHz to 32MHz CE count", ce_count, 16'd32);
        slot_count = 0;
        repeat (2 * DAC_DIV) begin
            @(posedge clk);
            if (dut.dac_slot_ce) slot_count = slot_count + 1;
        end
        check("31.25kHz slots in 5120 clocks", slot_count, 16'd2);

        @(negedge clk);
        host_cmd_data = 8'h12;
        host_cmd_wr = 1'b1;
        @(posedge clk);
        // The wrapper stretches the host pulse to the next ADSP CE edge.
        repeat (4) @(posedge clk);
        #1;
        check("command sets input full", host_status & 16'h0800, 16'h0000);
        @(negedge clk);
        host_cmd_wr = 1'b0;

        // Model an ADSP-populated output latch, then prove the MAIN CPU's real
        // sound read side-effect restores OUTPUT_EMPTY (status bit10).
        dut.u_adsp.output_data = 16'h00a5;
        dut.u_adsp.latch_control = 16'h0000;
        #1 check("response byte", {8'h00, host_resp_data}, 16'h00a5);
        @(negedge clk);
        host_resp_rd = 1'b1;
        @(posedge clk);
        repeat (4) @(posedge clk);
        #1;
        check("response read sets output empty", host_status & 16'h0400, 16'h0400);
        @(negedge clk);
        host_resp_rd = 1'b0;

        // Queue nine identical positive samples. The first eight must rise from
        // zero in exact 1/8 steps; sample nine proves the full-gain bypass is
        // bit-exact after the one-shot startup de-click envelope.
        @(negedge clk);
        force dut.dcs_sample = 16'h4000;
        force dut.dcs_sample_we = 1'b1;
        repeat (9) @(posedge clk);
        #1;
        release dut.dcs_sample_we;
        release dut.dcs_sample;

        repeat (DAC_DIV + 1) @(posedge clk);
        check("startup sample 1 muted", audio, 16'h0000);
        repeat (DAC_DIV) @(posedge clk);
        check("startup sample 2", audio, 16'h0800);
        repeat (DAC_DIV) @(posedge clk);
        check("startup sample 3", audio, 16'h1000);
        repeat (DAC_DIV) @(posedge clk);
        check("startup sample 4", audio, 16'h1800);
        repeat (DAC_DIV) @(posedge clk);
        check("startup sample 5", audio, 16'h2000);
        repeat (DAC_DIV) @(posedge clk);
        check("startup sample 6", audio, 16'h2800);
        repeat (DAC_DIV) @(posedge clk);
        check("startup sample 7", audio, 16'h3000);
        repeat (DAC_DIV) @(posedge clk);
        check("startup sample 8", audio, 16'h3800);
        repeat (DAC_DIV) @(posedge clk);
        check("post-ramp exact audio", audio, 16'h4000);

        // A main-board DCS reset clears internal queued PCM immediately and
        // re-arms the boot envelope, but it must not hard-cut the external
        // held DAC sample between 31.25 kHz slots.
        @(negedge clk);
        host_reset = 1'b1;
        @(posedge clk);
        #1;
        check("host reset holds live DAC sample", audio, 16'h4000);
        check("host reset clears FIFO", dut.pcm_used, 16'h0000);
        check("host reset rearms ramp", dut.startup_gain, 16'h0000);
        @(negedge clk);
        host_reset = 1'b0;
        wait (!dut.reset_fade_active);
        check("host reset fades to silence", audio, 16'h0000);

        // Repeat the envelope with negative PCM. This catches an unsigned
        // multiply or logical right shift while also proving the full-gain
        // bypass remains exact for signed samples.
        @(negedge clk);
        force dut.dcs_sample = 16'hc000;
        force dut.dcs_sample_we = 1'b1;
        repeat (9) @(posedge clk);
        #1;
        release dut.dcs_sample_we;
        release dut.dcs_sample;

        repeat (DAC_DIV + 1) @(posedge clk);
        check("negative startup sample 1", audio, 16'h0000);
        repeat (DAC_DIV) @(posedge clk);
        check("negative startup sample 2", audio, 16'hf800);
        repeat (DAC_DIV) @(posedge clk);
        check("negative startup sample 3", audio, 16'hf000);
        repeat (DAC_DIV) @(posedge clk);
        check("negative startup sample 4", audio, 16'he800);
        repeat (DAC_DIV) @(posedge clk);
        check("negative startup sample 5", audio, 16'he000);
        repeat (DAC_DIV) @(posedge clk);
        check("negative startup sample 6", audio, 16'hd800);
        repeat (DAC_DIV) @(posedge clk);
        check("negative startup sample 7", audio, 16'hd000);
        repeat (DAC_DIV) @(posedge clk);
        check("negative startup sample 8", audio, 16'hc800);
        repeat (DAC_DIV) @(posedge clk);
        check("negative post-ramp exact audio", audio, 16'hc000);

        // Prove reset discards samples that are actually pending, not merely
        // that an already-empty FIFO remains empty.
        @(negedge clk);
        host_reset = 1'b1;
        @(posedge clk);
        @(negedge clk);
        host_reset = 1'b0;
        wait (!dut.reset_fade_active);
        check("second host reset fades to silence", audio, 16'h0000);
        force dut.dcs_sample = 16'h4000;
        force dut.dcs_sample_we = 1'b1;
        repeat (4) @(posedge clk);
        #1;
        release dut.dcs_sample_we;
        release dut.dcs_sample;
        if (dut.pcm_used == 0) begin
            $display("FAIL reset-discard setup FIFO unexpectedly empty");
            fails = fails + 1;
        end else
            $display("ok   reset-discard setup FIFO used = %0d", dut.pcm_used);
        @(negedge clk);
        host_reset = 1'b1;
        @(posedge clk);
        #1;
        check("host reset discards pending PCM", dut.pcm_used, 16'h0000);
        check("host reset mutes pending PCM", audio, 16'h0000);
        @(negedge clk);
        host_reset = 1'b0;

        // Reproduce the cabinet failure mode directly: a live SPORT1 circular
        // buffer and a pending DAC slot exist when the main board resets DCS.
        // The reset contract must quiesce every producer-side state element,
        // not only empty the wrapper FIFO, or stale samples can resume as a
        // persistent tone after reset release.
        @(negedge clk);
        dut.u_adsp.ab_active = 1'b1;
        dut.u_adsp.ab_ireg = 3'd7;
        dut.u_adsp.ab_base = 16'h1230;
        dut.u_adsp.ab_size = 16'h0200;
        dut.u_adsp.ab_incs = 16'h0001;
        dut.u_adsp.ab_drain_cnt = 16'h0100;
        dut.u_adsp.dac_slot_ctr = 16'h0001;
        dut.u_adsp.dac_slot_go = 1'b1;
        dut.u_adsp.ctl_s1_autobuf = 16'h0e82;
        dut.u_adsp.ctl_syscontrol = 16'h0800;
        dut.dac_slot_pending = 1'b1;
        host_reset = 1'b1;
        repeat (16) @(posedge clk);
        #1;
        check("host reset kills SPORT1 active", dut.u_adsp.ab_active, 16'h0000);
        check("host reset clears SPORT1 size", dut.u_adsp.ab_size, 16'h0000);
        check("host reset clears SPORT1 increment", dut.u_adsp.ab_incs, 16'h0000);
        check("host reset clears SPORT1 due flag", dut.u_adsp.dac_slot_go, 16'h0000);
        check("host reset clears S1 control", dut.u_adsp.ctl_s1_autobuf, 16'h0000);
        check("host reset clears SYS control", dut.u_adsp.ctl_syscontrol, 16'h0000);
        check("host reset clears pending DAC slot", dut.dac_slot_pending, 16'h0000);

        @(negedge clk);
        host_reset = 1'b0;
        stale_pushes = 0;
        repeat (4 * DAC_DIV) begin
            @(posedge clk);
            if (dut.dcs_sample_we)
                stale_pushes = stale_pushes + 1;
        end
        check("no stale PCM after reset release", stale_pushes, 16'h0000);
        check("post-reset FIFO remains empty", dut.pcm_used, 16'h0000);
        check("post-reset output remains silent", audio, 16'h0000);

        if (fails == 0) $display("PASS wolf_dcs_board");
        else $display("FAIL wolf_dcs_board errors=%0d", fails);
        $finish;
    end
endmodule
