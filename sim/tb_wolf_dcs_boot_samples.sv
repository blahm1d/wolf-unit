`timescale 1ns/1ps

// WHAT DOES THE DCS DSP ACTUALLY PUSH AT BOOT?
//
// Cabinet report (all seven Wolf titles, 2026-07-27): a loud DIGITAL NOISE BLIP
// when the DCS comes online -- described as "not an actual sample... like
// plugging into an amp and getting brief feedback". A noise burst, not a click.
//
// TWO LAYERS CAN PRODUCE THAT AND THEY NEED DIFFERENT FIXES:
//   (a) OUTPUT STAGE -- the de-click envelope expires during the silent boot
//       (startup_gain advances on every pcm_pop, not every audible sample), so
//       the first real audio publishes unramped. Fix belongs in wolf_dcs_board.
//   (b) THE DSP ITSELF -- the ADSP2105 computes and pushes garbage samples
//       during boot. Then they are LEGITIMATE dcs_sample values, the envelope
//       faithfully ramps garbage, and ANY output-stage fix is cosmetic. Fix
//       belongs upstream, in the boot path.
//
// An envelope change cannot distinguish these; only looking at what is PUSHED
// can. This bench logs the first pushed samples with their push index and
// reports the distribution, taking NO position on which layer is at fault.
//
// Refuted before writing this: pcm_pop is already gated on (pcm_used != 0)
// (wolf_dcs_board.sv:161), so an empty-FIFO read of uninitialised BRAM is NOT
// the mechanism.

module tb_wolf_dcs_boot_samples;
    localparam integer CLK_HZ  = 80000000;
    localparam integer NLOG    = 64;      // first N pushes to print
    localparam integer NWATCH  = 4096;    // pushes to characterise

    reg clk = 1'b0;
    always #6.25 clk = ~clk;

    reg rst = 1'b1;
    wire rom_req;
    wire [18:0] rom_addr;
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

    integer pushes, nonzero, big, i;
    reg signed [15:0] s;
    reg signed [31:0] peak;

    // VALIDATE THE INSTRUMENT BEFORE TRUSTING ITS VERDICT. A silence result is
    // meaningless unless the firmware actually reached the DUT: dcs_mem.sv:307
    // $fopen's ../rom/u{2..5}.bin and SILENTLY CONTINUES if they are absent, and
    // DCS_PMFILE here is a stub. Print what the DUT can actually see.
    integer nz_rom, b;
    initial begin
        pushes = 0; nonzero = 0; big = 0; peak = 0;
        #1;
        nz_rom = 0;
        for (b = 0; b < 4096; b = b + 1)
            if (dut.u_adsp.u_mem.rom_byte(b[21:0]) !== 8'h00) nz_rom = nz_rom + 1;
        $display("ROM-LOAD CHECK: %0d of first 4096 sound-ROM bytes are non-zero", nz_rom);
        $display("  u2[0..7] = %02x %02x %02x %02x %02x %02x %02x %02x",
                 dut.u_adsp.u_mem.rom_byte(0), dut.u_adsp.u_mem.rom_byte(1),
                 dut.u_adsp.u_mem.rom_byte(2), dut.u_adsp.u_mem.rom_byte(3),
                 dut.u_adsp.u_mem.rom_byte(4), dut.u_adsp.u_mem.rom_byte(5),
                 dut.u_adsp.u_mem.rom_byte(6), dut.u_adsp.u_mem.rom_byte(7));
        if (nz_rom == 0) begin
            $display("TEST-INVALID: sound ROM is ALL ZERO -- ../rom/u2.bin did not load.");
            $display("  Any silence verdict from this run is VACUOUS, not evidence.");
            $fatal(1);
        end
        repeat (200) @(posedge clk);
        rst = 1'b0;
    end

    always @(posedge clk) begin
        if (!rst && dut.dcs_sample_we) begin
            s = $signed(dut.dcs_sample);
            pushes = pushes + 1;
            if (s !== 16'sh0000) nonzero = nonzero + 1;
            if ((s > 16'sh0800) || (s < -16'sh0800)) big = big + 1;
            if ((s > peak) || (-s > peak)) peak = (s > 0) ? s : -s;
            if (pushes <= NLOG)
                $display("PUSH %0d sample=%0d (0x%04x)", pushes, s, s);
            if (pushes == NWATCH) begin
                $display("");
                $display("=== FIRST %0d PUSHED SAMPLES ===", NWATCH);
                $display("nonzero: %0d of %0d", nonzero, NWATCH);
                $display("|sample| > 0x0800: %0d", big);
                $display("peak magnitude: %0d", peak);
                $display("");
                if (nonzero == 0) begin
                    $display("VERDICT: DSP pushes PURE SILENCE at boot.");
                    $display("  => the blip is an OUTPUT-STAGE artifact (layer a).");
                    $display("     The de-click envelope is the right place to fix it.");
                end else if (big > (NWATCH / 10)) begin
                    $display("VERDICT: DSP pushes LARGE NON-SILENT samples at boot.");
                    $display("  => the blip is REAL DSP OUTPUT (layer b). An output-stage");
                    $display("     envelope would only attenuate garbage, not fix it.");
                    $display("     Chase the boot path, not wolf_dcs_board.");
                end else begin
                    $display("VERDICT: MIXED -- some non-silence, not a sustained burst.");
                    $display("  => inconclusive between layers; widen NWATCH or compare");
                    $display("     against MAME's DCS output over the same window.");
                end
                $finish;
            end
        end
    end

    initial begin
        #500_000_000;
        $display("TEST-INVALID: only %0d pushes before timeout (wanted %0d).", pushes, NWATCH);
        $display("  A low push count is NOT a verdict -- the DSP may not have booted.");
        $fatal(1);
    end
endmodule
