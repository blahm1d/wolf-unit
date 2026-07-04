// tb_yunit_ramtest.sv — measure the boot RAM test's PROGRESSION vs MAME.
//
// The boot "stall" at 0xfff4ec10..f150 is (per MAME) the power-on RAM/VRAM test:
// it walks a table of ~23 descriptors, each fills a region with an LFSR pattern
// (writes climbing *A8+) then reads it back to verify. It is FINITE and passes in
// MAME. This TB proves our core+yunit_mem march through the SAME descriptors by
// logging every fill-write "sweep" (a run of ascending write addresses) and its
// [start..end] bounds + count. Compare the sweep START addresses to MAME's golden
// A12 sequence: 01800008, 01800000, 18, 10, 08, 00, 1C, 14, 0C, 04, 18, ... , 01000000...
//
// Requires Questa (same as tb_yunit_boot). Override the cycle cap with
//   +MAX_CYCLES=<n>   (default 1_200_000 ~ enough to clear the two palette descriptors)

`timescale 1ns/1ps

module tb_yunit_ramtest;
  import tms34010_pkg::*;

  localparam logic [31:0] RESET_PC_EXPECTED = 32'hFFE0_F5C0;

  int MAX_CYCLES = 1_200_000;

  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;

  logic                        mem_req, mem_we;
  logic [ADDR_WIDTH-1:0]       mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size;
  logic [DATA_WIDTH-1:0]       mem_wdata, mem_rdata;
  logic                        mem_ack;

  core_state_t                 state_w;
  logic [ADDR_WIDTH-1:0]       pc_w;
  instr_word_t                 instr_w;
  logic                        illegal_w;

  tms34010_core u_core (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w)
  );

  yunit_mem #(.ROM_HEX("build/smashtv_maindata.hex")) u_mem (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .fb_we(1'b0), .fb_addr('0), .fb_wdata(16'h0), .inputs(64'hFFFF_FFFF_FFFF_FFFF), .dma_palette(16'h0)
  );

  int  cyc = 0;

  // ---- write-sweep tracker ------------------------------------------------
  logic        ack_d = 1'b0;
  logic [31:0] sweep_start = 32'h0;
  logic [31:0] last_wr     = 32'h0;
  logic [31:0] prev_wr     = 32'h0;   // for stride
  int          sweep_cnt   = 0;
  int          nsweeps     = 0;
  logic        in_sweep    = 1'b0;
  int          total_wr    = 0;
  int          sweep_size  = 0;       // mem_size at the sweep's first write
  int          sweep_stride= 0;       // measured addr delta between writes

  task automatic close_sweep;
    if (in_sweep && sweep_cnt > 0) begin
      nsweeps = nsweeps + 1;
      $display("SWEEP %0d: start=%08x end=%08x writes=%0d (0x%0h) fld=%0d stride=%0d",
               nsweeps, sweep_start, last_wr, sweep_cnt, sweep_cnt, sweep_size, sweep_stride);
    end
  endtask

  always @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;
    ack_d <= mem_ack;

    // an acked WRITE transaction (rising ack, write, not an instruction fetch)
    if (mem_ack && !ack_d && mem_we) begin
      total_wr <= total_wr + 1;
      if (!in_sweep) begin
        sweep_start <= mem_addr; last_wr <= mem_addr; sweep_cnt <= 1; in_sweep <= 1'b1;
        sweep_size <= mem_size; sweep_stride <= 0;
      end else if (mem_addr >= last_wr && (mem_addr - last_wr) <= 32'h80) begin
        // continuing the ascending run (allow small stride gaps)
        if (sweep_cnt == 1) sweep_stride <= mem_addr - last_wr;  // first measured delta
        last_wr <= mem_addr; sweep_cnt <= sweep_cnt + 1;
      end else begin
        // discontinuity -> a new sweep (new descriptor fill, or verify restart)
        close_sweep;
        sweep_start <= mem_addr; last_wr <= mem_addr; sweep_cnt <= 1;
        sweep_size <= mem_size; sweep_stride <= 0;
      end
    end

    // heartbeat
    if (cyc % 200000 == 0 && cyc > 0)
      $display("... cyc=%0d pc=%08x writes=%0d cur_wr=%08x", cyc, pc_w, total_wr, last_wr);
  end

  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES))
      $display("MAX_CYCLES override = %0d", MAX_CYCLES);
    repeat (6) @(posedge clk);
    rst <= 1'b0;
    while (cyc < MAX_CYCLES) @(posedge clk);
    close_sweep;
    $display("----");
    $display("DONE cyc=%0d final_pc=%08x total_writes=%0d sweeps=%0d", cyc, pc_w, total_wr, nsweeps);
    $display("Compare sweep START addrs to MAME golden A12 list:");
    $display("  01800008 01800000 00000018 00000010 00000008 00000000 0000001C ...");
    $finish;
  end

  initial begin #1200000000; $display("GLOBAL TIMEOUT"); $finish; end
endmodule
