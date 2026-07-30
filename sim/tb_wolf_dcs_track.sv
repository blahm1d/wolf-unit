`timescale 1ns/1ps

// Exercises the integrated wolf_dcs_board with the same real U2-U5 ROM backing
// path shape used in hardware. Unlike tb_wolf_dcs_board, this does not force a
// sample; it injects a real volume+track command sequence and waits for PCM.
module tb_wolf_dcs_track;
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
    wire [19:0] rom_addr;
    wire rom_rdy = rom_req;
    reg [63:0] rom_q;
    wire signed [15:0] audio;

    integer qi;
    always @* begin
        rom_q = 64'd0;
        for (qi = 0; qi < 8; qi = qi + 1)
            rom_q[8*qi +: 8] = dut.u_adsp.u_mem.rom_byte({rom_addr, 3'b000} + qi);
    end

    wolf_dcs_board dut (
        .clk(clk), .rst(rst), .host_reset(host_reset),
        .host_cmd_wr(host_cmd_wr), .host_cmd_data(host_cmd_data),
        .host_resp_rd(host_resp_rd), .host_resp_data(host_resp_data),
        .host_status(host_status),
        .rom_req(rom_req), .rom_addr(rom_addr), .rom_rdy(rom_rdy), .rom_q(rom_q),
        .audio(audio)
    );

    integer n = 0;
    always @(posedge clk) if (!rst && dut.dcs_valid) n <= n + 1;

    integer pcm_count = 0;
    integer nonzero_count = 0;
    integer audio_min = 0;
    integer audio_max = 0;
    integer audio_peak_abs = 0;
    integer audio_value;
    integer audio_abs;
    reg signed [15:0] last_audio = 16'sh0;
    always @(posedge clk) if (!rst) begin
        audio_value = $signed(audio);
        audio_abs = (audio_value < 0) ? -audio_value : audio_value;
        if (audio_value < audio_min) audio_min = audio_value;
        if (audio_value > audio_max) audio_max = audio_value;
        if (audio_abs > audio_peak_abs) audio_peak_abs = audio_abs;
        if (audio !== last_audio) begin
            pcm_count <= pcm_count + 1;
            if (audio != 16'sh0) nonzero_count <= nonzero_count + 1;
            last_audio <= audio;
        end
    end

    task automatic send_byte(input [7:0] b);
        begin
            @(negedge clk);
            host_cmd_data = b;
            host_cmd_wr = 1'b1;
            @(negedge clk);
            host_cmd_wr = 1'b0;
        end
    endtask

    task automatic wait_retired(input integer target);
        begin
            while (n < target) @(posedge clk);
        end
    endtask

    task automatic pulse_host_reset;
        begin
            @(negedge clk);
            host_reset = 1'b1;
            @(negedge clk);
            host_reset = 1'b0;
        end
    endtask

    initial begin
        repeat (8) @(posedge clk);
        rst = 1'b0;

        // Reproduce the board stimulus captured in the bit-exact MAME trace.
        // These events establish the same command-ready firmware state used by
        // the standalone F19 acceptance run.
        wait_retired(37);
        pulse_host_reset();
        wait_retired(1043886);
        pulse_host_reset();
        wait_retired(1075988);
        send_byte(8'h00);
        wait_retired(1076027);
        send_byte(8'h00);

        // Let the DCS firmware boot and settle, then send:
        //   55 AA FF 00 = master volume 255
        //   04 6A       = known UMK3 track command from the DCS core gate.
        wait_retired(2700000);
        send_byte(8'h55);
        wait_retired(2720000);
        send_byte(8'hAA);
        wait_retired(2740000);
        send_byte(8'hFF);
        wait_retired(2760000);
        send_byte(8'h00);
        wait_retired(2800000);
        send_byte(8'h04);
        wait_retired(2820000);
        send_byte(8'h6A);

        repeat (5000000) @(posedge clk);
        $display("SUMMARY retired=%0d status=%04x pcm_changes=%0d nonzero_changes=%0d audio=%04x min=%0d max=%0d peak=%0d",
                 n, host_status, pcm_count, nonzero_count, audio,
                 audio_min, audio_max, audio_peak_abs);
        if (nonzero_count != 0) $display("PASS wolf_dcs_track");
        else begin
            $display("FAIL wolf_dcs_track: no nonzero audio");
            $finish;
        end
        $finish;
    end
endmodule
