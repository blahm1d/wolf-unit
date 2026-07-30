`timescale 1ns/1ps

// THE "LOUD POP WHEN DCS COMES ONLINE" (cabinet-reported, all seven Wolf
// titles, 2026-07-27).
//
// wolf_dcs_board has a 1024-sample startup de-click envelope, and it does not
// cover the event. `startup_gain` advances on EVERY pcm_pop -- i.e. on every
// 31.25 kHz DAC slot -- starting at board reset. The DCS spends far longer than
// 1024 slots (32.768 ms) booting and emitting SILENCE, so the envelope reaches
// full gain long before the DSP produces its first audible sample. When audio
// finally arrives it is published unramped: a full-scale step from silence.
//
// THE PROPERTY: after a long silent boot, the first audible output must not
// jump to full scale in one DAC slot. Measured as the largest single-slot delta
// on `audio` once real samples begin.
//
// This bench holds silence for well past the envelope, then presents full-scale
// samples, and FAILS if the first step exceeds a de-click bound. It is written
// to fail on the CURRENT design; reverting the fix must bring the failure back.

module tb_wolf_dcs_online_pop;
    localparam integer CLK_HZ  = 80000000;
    localparam integer DAC_DIV = CLK_HZ / 31250;
    // Silence long enough that a reset-anchored 1024-sample envelope is fully
    // expired before any audible sample appears.
    localparam integer SILENT_SLOTS = 4096;
    localparam integer FULL_SCALE   = 16'sh6000;
    // A de-click envelope should spread the onset over many slots. One slot of
    // a full-scale step is the pop; allow a generous fraction of full scale.
    localparam integer MAX_STEP     = FULL_SCALE / 8;

    reg clk = 1'b0;
    always #6.25 clk = ~clk;

    reg rst = 1'b1;
    wire rom_req;
    wire [19:0] rom_addr;
    wire signed [15:0] audio;
    wire rom_rdy = rom_req;
    reg [63:0] rom_q;
    integer qi;
    always @* begin
        rom_q = 64'd0;
        for (qi = 0; qi < 8; qi = qi + 1)
            rom_q[8*qi +: 8] = dut.u_adsp.u_mem.rom_byte({rom_addr, 3'b000} + qi);
    end

    wolf_dcs_board #(
        .CLK_HZ(CLK_HZ),
        .DCS_CORE_HZ(32000000),
        .DCS_PMFILE("sim/dcs_empty_pm.hex")
    ) dut (
        .clk(clk), .rst(rst), .host_reset(1'b0),
        .host_cmd_wr(1'b0), .host_cmd_data(8'h00),
        .host_resp_rd(1'b0), .host_resp_data(), .host_status(),
        .rom_req(rom_req), .rom_addr(rom_addr),
        .rom_rdy(rom_rdy), .rom_q(rom_q),
        .audio(audio),
        .dbg_valid(), .dbg_unimpl(), .dbg_pcm_push(), .dbg_pc()
    );

    // Drive the board's PCM FIFO directly: silence for SILENT_SLOTS, then full
    // scale. This models "the DSP booted quietly, then started playing".
    integer slot;
    reg signed [15:0] prev_audio;
    reg signed [31:0] step, worst_step;
    reg audible;

    initial begin
        worst_step = 0; audible = 1'b0; prev_audio = 16'sh0000;
        repeat (200) @(posedge clk);
        rst = 1'b0;
        repeat (200) @(posedge clk);

        for (slot = 0; slot < SILENT_SLOTS + 512; slot = slot + 1) begin
            // one DAC slot
            force dut.pcm_head = (slot < SILENT_SLOTS) ? 16'sh0000 : FULL_SCALE;
            force dut.pcm_pop  = 1'b1;
            @(posedge clk);
            force dut.pcm_pop  = 1'b0;
            repeat (DAC_DIV - 1) @(posedge clk);

            if (slot >= SILENT_SLOTS) begin
                audible = 1'b1;
                step = (audio > prev_audio) ? (audio - prev_audio)
                                            : (prev_audio - audio);
                if (step > worst_step) worst_step = step;
            end
            prev_audio = audio;
        end
        release dut.pcm_head;
        release dut.pcm_pop;

        $display("MEASURED worst single-slot step after %0d silent slots: %0d (bound %0d, full scale %0d)",
                 SILENT_SLOTS, worst_step, MAX_STEP, FULL_SCALE);
        if (!audible) begin
            $display("TEST-INVALID: never reached the audible phase -- NOT a pass");
            $fatal(1);
        end else if (worst_step > MAX_STEP) begin
            $display("FAIL: DCS ONLINE POP -- output jumped %0d in ONE DAC slot.",
                     worst_step);
            $display("      The startup de-click envelope expired during the silent");
            $display("      boot (it advances on every pcm_pop, not on every AUDIBLE");
            $display("      sample), so the first real audio is published unramped.");
            $fatal(1);
        end else begin
            $display("PASS: onset de-clicked (worst step %0d <= %0d)", worst_step, MAX_STEP);
        end
        $finish;
    end

    initial begin
        #200_000_000;
        $display("TEST-INVALID: timeout before the audible phase completed");
        $fatal(1);
    end
endmodule
