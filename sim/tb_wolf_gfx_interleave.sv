// tb_wolf_gfx_interleave.sv — verify wolf_gfx_interleave.sv against the ALREADY-VERIFIED
// interleaved gfx ROM (sim/build/umk3_gfx.hex, byte-exact vs MAME's live "video" memregion,
// per run_wolf_dma_realpixels.sh etc.): for a sample of linear MRA-stream addresses, does the
// RTL transform's dest_addr land on the SAME byte value the golden interleaved hex already
// has there?
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_gfx_interleave;
  localparam int NLIN = 32'h1400000;   // 20MB linear input
  localparam int NGFX = 32'h2000000;   // 32MB interleaved reference

  logic [7:0] lin  [0:NLIN-1];
  logic [7:0] gfx  [0:NGFX-1];
  initial $readmemh("sim/build/umk3_gfx_linear.hex", lin);
  initial $readmemh("sim/build/umk3_gfx.hex", gfx);

  logic [24:0] lin_addr;
  wire  [24:0] dest_addr;
  wolf_gfx_interleave dut (.lin_addr(lin_addr), .dest_addr(dest_addr));

  int errs=0, checked=0;
  int i;
  logic [31:0] seed, addr;   // UNSIGNED: signed `int` LCG overflow/modulo went negative

  initial begin
    #1; // after readmemh

    // exhaustive-ish sample: every chip boundary +/- a few bytes, plus pseudo-random coverage
    // across the full 20MB range (dense enough to catch a group/lane/off-by-one bug, cheap
    // enough to run instantly since this is pure combinational logic, no clock needed).
    for (i = 0; i < 20; i = i + 1) begin
      addr = i * 32'h100000;
      lin_addr = addr[24:0]; #1;
      checked = checked + 1;
      if (gfx[dest_addr] !== lin[addr]) begin
        errs = errs + 1;
        $display("FAIL chip-boundary addr=%0h dest=%0h got=%02x exp=%02x", addr, dest_addr, gfx[dest_addr], lin[addr]);
      end
      addr = i * 32'h100000 + 32'hFFFFF;  // last byte of the chip
      lin_addr = addr[24:0]; #1;
      checked = checked + 1;
      if (gfx[dest_addr] !== lin[addr]) begin
        errs = errs + 1;
        $display("FAIL chip-end addr=%0h dest=%0h got=%02x exp=%02x", addr, dest_addr, gfx[dest_addr], lin[addr]);
      end
    end

    seed = 32'hFEED1234;
    for (i = 0; i < 5000; i = i + 1) begin
      seed = seed*1103515245 + 12345;
      addr = seed % NLIN;
      lin_addr = addr[24:0]; #1;
      checked = checked + 1;
      if (gfx[dest_addr] !== lin[addr]) begin
        errs = errs + 1;
        if (errs < 12) $display("FAIL random addr=%0h dest=%0h got=%02x exp=%02x", addr, dest_addr, gfx[dest_addr], lin[addr]);
      end
    end

    if (errs == 0) $display("RESULT: PASS -- wolf_gfx_interleave matches the verified gfx ROM (%0d checks)", checked);
    else           $display("RESULT: FAIL -- %0d/%0d mismatches", errs, checked);
    $finish;
  end
endmodule
`default_nettype wire
