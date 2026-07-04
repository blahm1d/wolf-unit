// tb_yunit_boot.sv — integrated boot test: the real TMS34010 core + yunit_mem.
//
// REQUIRES QUESTA (Icarus 12 cannot compile the core — SV struct assignment
// patterns). Run with sim/questa_boot.do, or:
//   vlib work
//   vlog -sv ../rtl/tms34010/rtl/tms34010_pkg.sv \
//            $(ls ../rtl/tms34010/rtl/core/*.sv ../rtl/tms34010/rtl/io/*.sv \
//                 ../rtl/tms34010/rtl/video/*.sv) \
//            ../rtl/pkg/yunit_pkg.sv ../rtl/yunit/yunit_mem.sv tb_yunit_boot.sv
//   vsim -c -do "run -all; quit -f" tb_yunit_boot
//
// Depends on the P0001 reset-vector patch (rtl/tms34010/PATCHES.md). Without it
// the core boots at PC=0 and this test fails at the reset-vector check.
//
// Gate (Smash T.V. rev 8.00):
//   1. Out of reset, PC loads the reset vector = 0xFFE0F5C0.
//   2. The first instruction fetch is from 0xFFE0F5C0.
//   3. The PC then advances into real code (not stuck, no illegal-opcode storm).
//   4. Logs the first N fetch addresses for eyeball cross-check vs
//      `mame smashtv -debug` (bpset on the reset vector, single-step).

`timescale 1ns/1ps

module tb_yunit_boot;
  import tms34010_pkg::*;

  localparam logic [31:0] RESET_PC_EXPECTED = 32'hFFE0_F5C0;
  localparam int MAX_CYCLES = 100000;    // fast regression
  localparam int LOG_FETCHES = 24;

  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;

  // core <-> memory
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

  // ---- observation --------------------------------------------------------
  int  errors = 0;
  int  cyc = 0;
  int  nfetch = 0;
  int  distinct_pc = 0;
  logic [ADDR_WIDTH-1:0] last_fetch = '1;
  logic pc_hit_vector = 1'b0;
  logic first_fetch_ok = 1'b0;
  logic saw_illegal = 1'b0;
  logic escaped_loop = 1'b0;
  logic int_enabled  = 1'b0;   // set when the boot first enables a maskable interrupt
  logic [31:0] max_pc = 32'h0; // highest fetch address reached
  int gfx_reads = 0;           // (declared before use; 25.1std is strict)

  // Diagnostic: catch the moment the boot arms interrupts (INTENB!=0 & ST.IE).
  always @(posedge clk) if (!rst) begin
    if (state_w == CORE_FETCH && mem_req && mem_ack && mem_addr > max_pc) max_pc <= mem_addr;
    if (!int_enabled && u_core.io_intenb != 16'h0 && u_core.st_value[21]) begin
      int_enabled <= 1'b1;
      $display("INTERRUPTS ENABLED: INTENB=%04x at pc=%08x cyc=%0d", u_core.io_intenb, pc_w, cyc);
    end
    // Does the boot read the GFX ROM region (0x02000000-0x05FFFFFF)? A boot
    // self-test checksums it; if so, stubbing it to 0 would fail the test.
    if (mem_req && mem_ack && !mem_we && state_w != CORE_FETCH
        && mem_addr >= 32'h02000000 && mem_addr < 32'h06000000) begin
      gfx_reads <= gfx_reads + 1;
      if (gfx_reads < 6) $display("GFX RD @ %08x = %08x", mem_addr, mem_rdata);
    end
  end

  // A fetch = the cycle the core is in CORE_FETCH with an acked read.
  always @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;
    if (illegal_w) saw_illegal <= 1'b1;

    if (pc_w == RESET_PC_EXPECTED) pc_hit_vector <= 1'b1;

    if (state_w == CORE_FETCH && mem_req && mem_ack) begin
      if (nfetch < LOG_FETCHES)
        $display("fetch[%0d] @ %08x  (instr=%04x)", nfetch, mem_addr, mem_rdata[15:0]);
      if (nfetch == 0 && mem_addr == RESET_PC_EXPECTED) first_fetch_ok <= 1'b1;
      if (mem_addr != last_fetch) distinct_pc <= distinct_pc + 1;
      // The boot's first delay loop sits at 0xfff47c9x; confirm we run well past it.
      if (mem_addr > 32'hfff47d00 && !escaped_loop) begin
        escaped_loop <= 1'b1;
        $display("escaped boot delay loop -> @ %08x at fetch %0d, cyc %0d", mem_addr, nfetch, cyc);
      end
      last_fetch <= mem_addr;
      nfetch <= nfetch + 1;
    end
  end

  initial begin
    repeat (6) @(posedge clk);
    rst <= 1'b0;

    // run to the cycle cap (long enough to expire a boot delay loop)
    while (cyc < MAX_CYCLES) @(posedge clk);

    $display("----");
    $display("cycles=%0d fetches=%0d distinct_pcs=%0d final_pc=%08x", cyc, nfetch, distinct_pc, pc_w);
    // Phase-2 diagnostic: what interrupt did the boot arm and is it waiting on?
    $display("INTENB=%04x [X1(LINT1)=%b X2=%b HI=%b DI(DPYINT)=%b WV=%b]  INTPEND=%04x  ST.IE=%b  int_req=%b",
             u_core.io_intenb, u_core.io_intenb[1], u_core.io_intenb[2], u_core.io_intenb[9],
             u_core.io_intenb[10], u_core.io_intenb[11], u_core.io_intpend,
             u_core.st_value[21], u_core.int_req);
    $display("max_pc reached=%08x  int_enabled_during_run=%b  gfx_reads=%0d", max_pc, int_enabled, gfx_reads);

    if (!pc_hit_vector) begin
      $display("FAIL: PC never reached the reset vector %08x (P0001 applied?)", RESET_PC_EXPECTED);
      errors = errors + 1;
    end
    if (!first_fetch_ok) begin
      $display("FAIL: first instruction fetch was not from %08x", RESET_PC_EXPECTED);
      errors = errors + 1;
    end
    if (distinct_pc < 3) begin
      $display("FAIL: PC did not advance into code (distinct fetch PCs = %0d)", distinct_pc);
      errors = errors + 1;
    end
    if (saw_illegal) begin
      $display("FAIL: illegal-opcode asserted during boot");
      errors = errors + 1;
    end
    if (!escaped_loop) begin
      $display("FAIL: never ran past the boot delay loop (stuck?)");
      errors = errors + 1;
    end

    if (errors == 0) $display("PASS: tb_yunit_boot (booted to %08x, ran %0d instrs past the delay loop, no illegal ops)",
                              RESET_PC_EXPECTED, nfetch);
    else             $display("RESULT: %0d error(s)", errors);
    $finish;
  end

  initial begin #250000000; $display("FAIL: global timeout"); $finish; end

endmodule
