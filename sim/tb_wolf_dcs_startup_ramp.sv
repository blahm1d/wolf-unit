`timescale 1ns/1ps

// Production-default startup de-click envelope. Keep this separate from the
// compact N=3 board test so the real 1024-sample duration and bypass boundary
// cannot regress unnoticed.
module tb_wolf_dcs_startup_ramp;
    localparam integer CLK_HZ = 80000000;
    localparam integer DAC_DIV = CLK_HZ / 31250;

    reg clk = 1'b0;
    always #5 clk = ~clk;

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
            rom_q[8*qi +: 8] =
                dut.u_adsp.u_mem.rom_byte({rom_addr, 3'b000} + qi);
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

    integer fails = 0;
    integer sample_index;
    integer pop_count = 0;

    always @(posedge clk)
        if (!rst && dut.pcm_pop)
            pop_count = pop_count + 1;

    task automatic check(input [255:0] name,
                         input [15:0] got,
                         input [15:0] exp);
        if (got !== exp) begin
            $display("FAIL %0s got=%04x expected=%04x", name, got, exp);
            fails = fails + 1;
        end else
            $display("ok   %0s = %04x", name, got);
    endtask

    initial begin
        repeat (3) @(posedge clk);
        rst = 1'b0;
        if (dut.STARTUP_RAMP_BITS != 10) begin
            $display("FAIL production ramp parameter=%0d expected=10",
                     dut.STARTUP_RAMP_BITS);
            fails = fails + 1;
        end

        // Fill all 1024 FIFO entries before the first 31.25 kHz slot. After
        // sample one pops, add sample 1025 into the newly freed entry.
        @(negedge clk);
        force dut.dcs_sample = 16'h4000;
        force dut.dcs_sample_we = 1'b1;
        repeat (1024) @(posedge clk);
        #1;
        release dut.dcs_sample_we;
        release dut.dcs_sample;
        check("production FIFO fill", dut.pcm_used, 16'd1024);

        repeat (DAC_DIV + 1) @(posedge clk);
        check("production sample 1 muted", audio, 16'h0000);
        check("production gain after sample 1", dut.startup_gain, 16'd1);

        @(negedge clk);
        force dut.dcs_sample = 16'h4000;
        force dut.dcs_sample_we = 1'b1;
        @(posedge clk);
        #1;
        release dut.dcs_sample_we;
        release dut.dcs_sample;

        for (sample_index = 2; sample_index <= 1025;
             sample_index = sample_index + 1) begin
            repeat (DAC_DIV) @(posedge clk);
            case (sample_index)
                2:
                    check("production sample 2", audio, 16'h0010);
                513:
                    check("production sample 513", audio, 16'h2000);
                1024: begin
                    check("production sample 1024", audio, 16'h3ff0);
                    check("production full gain boundary",
                          dut.startup_gain, 16'd1024);
                end
                1025: begin
                    check("production sample 1025 exact bypass",
                          audio, 16'h4000);
                    check("production gain stays full",
                          dut.startup_gain, 16'd1024);
                end
                default: ;
            endcase
        end

        check("production consumed samples", pop_count, 16'd1025);
        if (fails == 0) $display("PASS wolf_dcs_startup_ramp");
        else $display("FAIL wolf_dcs_startup_ramp errors=%0d", fails);
        $finish;
    end
endmodule
