// tb_yunit_ffwd2.sv — the real TMS34010 core booting through yunit_memsys
// (yunit_mem + yunit_dma integrated), confirming the blitter integration is a
// drop-in replacement for the bare yunit_mem in the real integrated path.
// Same gate as tb_yunit_boot: reset vector, escape the delay loop, no illegal ops.
// Requires Questa. `sim/run_questa_memsys.sh` or the manual flow in run_questa.sh.

`timescale 1ns/1ps
module tb_yunit_ffwd2;
  import tms34010_pkg::*;

  localparam logic [31:0] RESET_PC_EXPECTED = 32'hFFE0_F5C0;
  int MAX_CYCLES = 3000000;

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

  // gfx source stub (not exercised before the boot checksum; drive it valid).
  logic        src_req;
  logic [23:0] src_addr;
  logic  [7:0] src_data;
  logic        src_ack;
  logic        blit_busy;
  always_ff @(posedge clk) begin src_ack <= src_req; src_data <= src_addr[7:0]; end

  tms34010_core u_core (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w)
  );

  yunit_memsys #(.ROM_HEX("build/smashtv_maindata_ffwd.hex")) u_sys (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .inputs(64'hFFFF_FFFF_FFFF_FFFF), .blit_busy(blit_busy)
  );

  int  errors = 0, cyc = 0, nfetch = 0, distinct_pc = 0;
  logic [ADDR_WIDTH-1:0] last_fetch = '1;
  logic pc_hit_vector = 0, first_fetch_ok = 0, saw_illegal = 0, escaped_loop = 0;
  logic [31:0] max_pc = 0;

  always @(posedge clk) if (!rst) begin
    cyc <= cyc + 1;
    if (illegal_w) saw_illegal <= 1'b1;
    if (pc_w == RESET_PC_EXPECTED) pc_hit_vector <= 1'b1;
    if (state_w == CORE_FETCH && mem_req && mem_ack) begin
      if (mem_addr > max_pc) max_pc <= mem_addr;
      if (nfetch == 0 && mem_addr == RESET_PC_EXPECTED) first_fetch_ok <= 1'b1;
      if (mem_addr != last_fetch) distinct_pc <= distinct_pc + 1;
      if (mem_addr > 32'hfff47d00 && !escaped_loop) begin
        escaped_loop <= 1'b1;
        $display("escaped boot delay loop -> @ %08x cyc %0d", mem_addr, cyc);
      end
      last_fetch <= mem_addr;
      nfetch <= nfetch + 1;
    end
  end

  int blit_count=0, ndrav=0; logic busy_d=0; logic [31:0] pcmax_lo=32'hffffffff;
  always @(posedge clk) if (!rst) begin
    busy_d <= u_sys.blit_busy; if (u_sys.blit_busy && !busy_d) blit_count<=blit_count+1;
    if (cyc % 500000 == 0 && cyc>0) $display("  hb cyc=%0d pc=%08x blits=%0d", cyc, pc_w, blit_count);
    if (cyc>1000000 && state_w==CORE_FETCH && mem_req && mem_ack && mem_addr==32'hfff4fa70 && ndrav<12) begin
      $display("  LOOP A0=%08x A1=%08x A2=%08x ST=%08x", u_core.u_regfile.a_regs[0], u_core.u_regfile.a_regs[1], u_core.u_regfile.a_regs[2], u_core.st_value); ndrav<=ndrav+1; end
  end

  initial begin
    if ($value$plusargs("MAX_CYCLES=%d",MAX_CYCLES)) ;
    repeat (6) @(posedge clk); rst <= 1'b0;
    while (cyc < MAX_CYCLES) @(posedge clk);
    $display("---- cyc=%0d fetches=%0d distinct=%0d final_pc=%08x max_pc=%08x",
             cyc, nfetch, distinct_pc, pc_w, max_pc);
    if (!pc_hit_vector) begin $display("FAIL: never hit reset vector"); errors++; end
    if (!first_fetch_ok) begin $display("FAIL: first fetch not %08x", RESET_PC_EXPECTED); errors++; end
    if (distinct_pc < 3)  begin $display("FAIL: PC didn't advance"); errors++; end
    if (saw_illegal)      begin $display("FAIL: illegal opcode"); errors++; end
    if (!escaped_loop)    begin $display("FAIL: stuck in delay loop"); errors++; end
    begin int nz; nz=0; for (int i=0;i<32'h40000;i++) if (u_sys.u_mem.vram[i]!==16'h0) nz++;
      $display("FINAL pc=%08x max_pc=%08x blits=%0d VRAM_nonzero=%0d", pc_w, max_pc, blit_count, nz); end
    if (errors == 0) $display("PASS: tb_yunit_ffwd2 (real CPU boots through yunit_memsys, %0d instrs, no illegal ops)", nfetch);
    else             $display("RESULT: %0d error(s)", errors);
    $finish;
  end
  initial begin #250000000; $display("FAIL: global timeout"); $finish; end
endmodule
