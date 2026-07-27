`timescale 1ns/1ps

// A Wolf DCS reset is a live board-control event, not necessarily power-on.
// The external DAC must never jump from a non-zero held sample to zero on an
// arbitrary 80 MHz clock.  It may only move at the 31.25 kHz DAC cadence and
// must decay monotonically to silence after the reset request is released.
module tb_wolf_dcs_host_reset_fade;
    localparam integer CLK_HZ = 312500;
    localparam integer DAC_DIV = CLK_HZ / 31250;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg rst = 1'b1;
    reg host_reset = 1'b0;
    wire rom_req;
    wire [18:0] rom_addr;
    wire signed [15:0] audio;
    wire rom_rdy = rom_req;
    reg [63:0] rom_q;
    integer qi;
    always @* begin
        rom_q = 64'd0;
        for (qi = 0; qi < 8; qi = qi + 1)
            rom_q[8*qi +: 8] =
                dut.u_adsp.u_mem.rom_byte({rom_addr, 3'b000} + qi);
    end

    wolf_dcs_board #(
        .CLK_HZ(CLK_HZ),
        .DCS_CORE_HZ(125000),
        .DCS_PMFILE("sim/dcs_empty_pm.hex"),
        .STARTUP_RAMP_BITS(3),
        .RESET_FADE_BITS(3)
    ) dut (
        .clk(clk), .rst(rst), .host_reset(host_reset),
        .host_cmd_wr(1'b0), .host_cmd_data(8'h00),
        .host_resp_rd(1'b0), .host_resp_data(), .host_status(),
        .rom_req(rom_req), .rom_addr(rom_addr),
        .rom_rdy(rom_rdy), .rom_q(rom_q),
        .audio(audio),
        .dbg_valid(), .dbg_unimpl(), .dbg_pcm_push(), .dbg_pc()
    );

    integer fails = 0;
    integer slots = 0;
    reg signed [15:0] prior_audio;
    reg signed [15:0] held_audio;
    reg slot_before_edge;

    task automatic fail(input [511:0] reason);
        begin
            $display("FAIL %0s", reason);
            fails = fails + 1;
        end
    endtask

    initial begin
        repeat (3) @(posedge clk);
        rst = 1'b0;

        // Put a known live sample at full gain on the external DAC.
        @(negedge clk);
        force dut.startup_gain = dut.STARTUP_GAIN_FULL;
        force dut.dcs_sample = 16'h4000;
        force dut.dcs_sample_we = 1'b1;
        @(posedge clk);
        #1;
        release dut.dcs_sample_we;
        release dut.dcs_sample;
        release dut.startup_gain;
        while (!dut.dac_slot_ce) @(posedge clk);
        @(posedge clk);
        #1;
        if (audio !== 16'sh4000)
            fail("could not establish the live pre-reset sample");

        // Assert between DAC slots and release immediately.  A hard cut in the
        // wrapper is observable on this first ordinary clock and is a failure.
        while (dut.dac_slot_ce) @(posedge clk);
        held_audio = audio;
        host_reset = 1'b1;
        @(posedge clk);
        #1;
        if (audio !== held_audio)
            fail("host reset changed audio outside a DAC slot");
        host_reset = 1'b0;

        // The reset mute must continue after the short host-reset pulse,
        // remain monotonic, and reach exact zero in a bounded number of slots.
        prior_audio = held_audio;
        while ((audio != 0) && (slots < 32)) begin
            slot_before_edge = dut.dac_slot_ce;
            @(posedge clk);
            #1;
            if (audio !== prior_audio) begin
                if (!slot_before_edge)
                    fail("reset fade changed audio outside a DAC slot");
                if ((audio < 0) || (audio > prior_audio))
                    fail("reset fade was not a monotonic positive decay");
                prior_audio = audio;
            end
            if (slot_before_edge)
                slots = slots + 1;
        end
        if (audio !== 16'sh0000)
            fail("reset fade did not reach exact silence");
        if (slots == 0)
            fail("reset fade reached silence without a DAC slot");

        if (fails == 0) $display("PASS wolf_dcs_host_reset_fade slots=%0d", slots);
        else $display("FAIL wolf_dcs_host_reset_fade errors=%0d", fails);
        $finish;
    end
endmodule
