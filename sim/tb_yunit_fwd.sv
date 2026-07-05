// tb_yunit_fwd.sv — run the fast-forwarded boot (real gfx) PAST the custom-chip
// test and watch how far the self-test / attract sequence progresses. Reports
// max committed PC, detects long delay loops / stalls, flags the self-test error
// path and the jump into main game code (FFE0Fxxx), and dumps VRAM at the end.
`timescale 1ns/1ps
module tb_yunit_fwd;
  import tms34010_pkg::*;
  int MAX_CYCLES = 20000000;
  logic clk=0, rst=1; always #5 clk=~clk;
  logic mem_req, mem_we; logic [ADDR_WIDTH-1:0] mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size; logic [DATA_WIDTH-1:0] mem_wdata, mem_rdata; logic mem_ack;
  core_state_t state_w; logic [ADDR_WIDTH-1:0] pc_w; instr_word_t instr_w; logic illegal_w;
  logic src_req; logic [23:0] src_addr; logic [7:0] src_data; logic src_ack; logic blit_busy, blit_int1;

  localparam int GFXN = 32'h180000;
  logic [7:0] gfxsrc [0:GFXN-1];
  initial begin for (int i=0;i<GFXN;i++) gfxsrc[i]=8'h00; $readmemh("build/smashtv_gfx.hex", gfxsrc); end
  always_ff @(posedge clk) begin
    src_ack  <= src_req;
    src_data <= (src_addr < GFXN) ? gfxsrc[src_addr] : 8'h00;
  end

  tms34010_core u_core (.clk(clk), .rst(rst), .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w), .lint1_in(blit_int1));
  yunit_memsys #(.ROM_HEX("build/smashtv_maindata_ffwd.hex")) u_sys (.clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack), .src_req(src_req), .src_addr(src_addr),
    .src_data(src_data), .src_ack(src_ack), .inputs(64'hFFFF_FFFF_FFFF_FFFF), .blit_busy(blit_busy), .int1(blit_int1));

  int cyc=0; logic done=0;
  logic [31:0] pc_prev, max_pc=0; int same_pc_cyc=0; int n_blit=0;
  int wr_since=0; int last_cyc_report=0; logic busy_prev=0;
  always @(posedge clk) if(!rst) begin
    if (pc_w[31:24]==8'hFF && pc_w > max_pc) max_pc <= pc_w;
    // tight-loop / delay-loop detector: PC not changing
    if (pc_w == pc_prev) same_pc_cyc <= same_pc_cyc + 1; else same_pc_cyc <= 0;
    // memory-write activity (distinguishes productive loops from pure delays)
    if (mem_ack && mem_we) wr_since <= wr_since + 1;
    if (u_sys.u_dma.fb_we) wr_since <= wr_since + 1;
    if (blit_busy && !busy_prev) n_blit <= n_blit + 1;
    busy_prev <= blit_busy;
    // self-test error path (prints a *BAD* message)
    if ((pc_w==32'hFFF48250 || pc_w==32'hFFF48C80) && pc_prev!=pc_w)
      $display("[%0d] *** SELF-TEST ERROR PATH pc=%08x (a BAD message)", cyc, pc_w);
    // jump into main game code (FFE0xxxx) after self-test
    if (pc_w[31:20]==12'hFFE && pc_prev[31:20]!=12'hFFE && cyc>1600000)
      $display("[%0d] >>> entered MAIN CODE region pc=%08x", cyc, pc_w);
    pc_prev <= pc_w;
  end

  always @(posedge clk) if(!rst && !done) begin
    if (cyc - last_cyc_report >= 500000) begin
      $display("[%0d] progress: pc=%08x max_pc=%08x blits=%0d writes/500k=%0d", cyc, pc_w, max_pc, n_blit, wr_since);
      last_cyc_report <= cyc; wr_since <= 0;
    end
    if (same_pc_cyc > 300000) begin
      $display("[%0d] *** TIGHT LOOP: pc=%08x held >300k cyc (delay loop or hang), max_pc=%08x blits=%0d", cyc, pc_w, max_pc, n_blit);
      done <= 1'b1;
    end
  end

  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    repeat (6) @(posedge clk); rst <= 1'b0;
    while (cyc < MAX_CYCLES && !done) @(posedge clk);
    repeat (20) @(posedge clk);
    $display("==== FWD SUMMARY ==== cyc=%0d max_pc=%08x cur_pc=%08x blits=%0d", cyc, max_pc, pc_w, n_blit);
    $writememh("build/vram_dump.hex", u_sys.u_mem.vram);
    $writememh("build/pal_dump.hex",  u_sys.u_mem.pal);
    begin int nz; nz=0; for (int i=0;i<32'h40000;i++) if (u_sys.u_mem.vram[i]!==16'h0) nz++;
      $display("VRAM nonzero pixels=%0d (dumped build/vram_dump.hex + pal_dump.hex)", nz); end
    $finish;
  end
  always @(posedge clk) if(!rst) cyc<=cyc+1;
  initial begin #900000000; $display("HARD TIMEOUT cyc=%0d pc=%08x", cyc, pc_w); $finish; end
endmodule
