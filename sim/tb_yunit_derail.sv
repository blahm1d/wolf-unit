// tb_yunit_derail.sv — pinpoint where the boot derails after the custom-chip test.
// Keeps a ring of the last distinct aligned in-ROM PCs and stops at the first
// illegal opcode (the core's own derail signal) or a sustained misaligned PC,
// printing the PC history so the last-good instruction -> bad-jump is visible.
`timescale 1ns/1ps
module tb_yunit_derail;
  import tms34010_pkg::*;
  int MAX_CYCLES = 6000000;
  logic clk=0, rst=1; always #5 clk=~clk;
  logic mem_req, mem_we; logic [ADDR_WIDTH-1:0] mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size; logic [DATA_WIDTH-1:0] mem_wdata, mem_rdata; logic mem_ack;
  core_state_t state_w; logic [ADDR_WIDTH-1:0] pc_w; instr_word_t instr_w; logic illegal_w;
  logic src_req; logic [23:0] src_addr; logic [7:0] src_data; logic src_ack; logic blit_busy;

  localparam int GFXN = 32'h180000;
  logic [7:0] gfxsrc [0:GFXN-1];
  initial begin for (int i=0;i<GFXN;i++) gfxsrc[i]=8'h00; $readmemh("build/smashtv_gfx.hex", gfxsrc); end
  always_ff @(posedge clk) begin src_ack <= src_req; src_data <= (src_addr < GFXN) ? gfxsrc[src_addr] : 8'h00; end

  tms34010_core u_core (.clk(clk), .rst(rst), .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w));
  yunit_memsys #(.ROM_HEX("build/smashtv_maindata_ffwd.hex")) u_sys (.clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack), .src_req(src_req), .src_addr(src_addr),
    .src_data(src_data), .src_ack(src_ack), .blit_busy(blit_busy));

  int cyc=0; logic done=0;
  logic [31:0] ring [0:23]; logic [31:0] r_sp[0:23], r_a0[0:23], r_a1[0:23], r_a7[0:23];
  int rp=0; logic [31:0] pc_prev;
  int misalign_cnt=0;
  task automatic dump_ring(input string why);
    int k;
    $display("==== DERAIL: %s at cyc=%0d ====", why, cyc);
    $display("last distinct aligned in-ROM PCs (oldest->newest)  pc / SP / A0 / A1 / A7:");
    for (int i=0;i<24;i++) begin
      k = (rp+i)%24;
      if (ring[k]!==32'h0)
        $display("   %08x  SP=%08x A0=%08x A1=%08x A7=%08x", ring[k], r_sp[k], r_a0[k], r_a1[k], r_a7[k]);
    end
    $display("current pc=%08x illegal=%0b state=%0d SP=%08x", pc_w, illegal_w, state_w, u_core.rf_sp);
  endtask

  logic main_captured=0;
  always @(posedge clk) if(!rst && !done) begin
    // one-shot capture of ALL regs at main-code entry FFE0F8A0 (diff vs MAME)
    if (pc_w==32'hFFE0F8A0 && !main_captured && cyc>1400000) begin
      main_captured <= 1'b1;
      $display("== MAIN-ENTRY (our sim) cyc=%0d ==", cyc);
      for (int i=0;i<15;i++) $write("A%0d=%08x ", i, u_core.u_regfile.a_regs[i]); $display("");
      for (int i=0;i<15;i++) $write("B%0d=%08x ", i, u_core.u_regfile.b_regs[i]); $display(" SP=%08x", u_core.rf_sp);
    end
    // record distinct aligned in-ROM PCs + register snapshot
    if (pc_w!=pc_prev && pc_w[3:0]==4'h0 && pc_w[31:24]==8'hFF) begin
      ring[rp] <= pc_w;
      r_sp[rp] <= u_core.rf_sp;         r_a0[rp] <= u_core.u_regfile.a_regs[0];
      r_a1[rp] <= u_core.u_regfile.a_regs[1]; r_a7[rp] <= u_core.u_regfile.a_regs[7];
      rp <= (rp+1)%24;
    end
    // derail signals (only after the custom-chip test region, cyc>1.55M)
    if (cyc>1550000) begin
      if (illegal_w)              begin dump_ring("ILLEGAL OPCODE"); done<=1; end
      else if (pc_w[3:0]!=4'h0)   misalign_cnt <= misalign_cnt+1;
      if (misalign_cnt>200)       begin dump_ring("SUSTAINED MISALIGNED PC"); done<=1; end
    end
    pc_prev <= pc_w;
  end

  initial begin
    if ($value$plusargs("MAX_CYCLES=%d", MAX_CYCLES)) ;
    for (int i=0;i<24;i++) ring[i]=32'h0;
    repeat (6) @(posedge clk); rst <= 1'b0;
    while (cyc < MAX_CYCLES && !done) @(posedge clk);
    if (!done) $display("NO DERAIL detected within %0d cyc (cur pc=%08x)", MAX_CYCLES, pc_w);
    repeat (5) @(posedge clk);
    $finish;
  end
  always @(posedge clk) if(!rst) cyc<=cyc+1;
  initial begin #700000000; $display("HARD TIMEOUT"); $finish; end
endmodule
