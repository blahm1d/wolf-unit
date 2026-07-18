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
        .DCS_PMFILE("sim/dcs_empty_pm.hex")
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

        // Feed one internal burst sample and wait for the next external 31.25 kHz
        // slot. The wrapper must hold audio at the popped signed sample.
        @(negedge clk);
        force dut.dcs_sample = 16'h8123;
        force dut.dcs_sample_we = 1'b1;
        @(posedge clk);
        #1;
        release dut.dcs_sample_we;
        release dut.dcs_sample;
        repeat (DAC_DIV + 1) @(posedge clk);
        check("FIFO paced audio", audio, 16'h8123);

        if (fails == 0) $display("PASS wolf_dcs_board");
        else $display("FAIL wolf_dcs_board errors=%0d", fails);
        $finish;
    end
endmodule
