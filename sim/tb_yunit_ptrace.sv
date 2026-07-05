// tb_yunit_ptrace.sv — PC-trace one slice-B (DI 0x11A branch, entry ffe0e310) and
// one per-frame render call (ffeaefc0) mid-run (~frame 90), 100 fetches each.
`timescale 1ns/1ps
module tb_yunit_ptrace;
  import tms34010_pkg::*;
  int MAX_CYCLES = 9500000;
  logic clk=0, rst=1; always #5 clk=~clk;
  logic mem_req, mem_we; logic [ADDR_WIDTH-1:0] mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size; logic [DATA_WIDTH-1:0] mem_wdata, mem_rdata; logic mem_ack;
  core_state_t state_w; logic [ADDR_WIDTH-1:0] pc_w; instr_word_t instr_w; logic illegal_w;
  logic src_req; logic [23:0] src_addr; logic [7:0] src_data; logic src_ack; logic blit_busy, blit_int1;
  localparam int GFXN = 32'h180000;
  logic [7:0] gfxsrc [0:GFXN-1];
  initial begin for (int i=0;i<GFXN;i++) gfxsrc[i]=8'h00; $readmemh("build/smashtv_gfx.hex", gfxsrc); end
  always_ff @(posedge clk) begin src_ack <= src_req; src_data <= (src_addr < GFXN) ? gfxsrc[src_addr] : 8'h00; end
  logic [15:0] in0=16'hFFFF, in1=16'hFFFF, in2=16'hFFFF, dsw=16'hFFFF;
  tms34010_core u_core (.clk(clk), .rst(rst), .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w), .lint1_in(blit_int1));
  yunit_memsys #(.ROM_HEX("build/smashtv_maindata_ffwd.hex")) u_sys (.clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack), .src_req(src_req), .src_addr(src_addr),
    .src_data(src_data), .src_ack(src_ack), .inputs({dsw,in2,in1,in0}), .blit_busy(blit_busy), .int1(blit_int1));
  int cyc=0; core_state_t sf;
  int tb_trace=0, tr_trace=0; logic done_b=0, done_r=0;
  always @(posedge clk) if(!rst) cyc<=cyc+1;
  always @(posedge clk) if(!rst) begin
    sf<=state_w;
    if (state_w==CORE_FETCH && sf!=CORE_FETCH) begin
      if (pc_w==32'hFFE0E310 && cyc>8500000 && !done_b) begin done_b<=1; tb_trace<=100; $display("== SLICE-B TRACE (cyc=%0d) =="); end
      if (pc_w==32'hFFEAEFC0 && cyc>8500000 && !done_r && done_b && tb_trace==0) begin done_r<=1; tr_trace<=100; $display("== RENDER TRACE (cyc=%0d) =="); end
      if (tb_trace>0) begin $display("B %08x %04x", pc_w, instr_w); tb_trace<=tb_trace-1; end
      else if (tr_trace>0) begin $display("R %08x %04x", pc_w, instr_w); tr_trace<=tr_trace-1; end
    end
  end
  initial begin
    repeat (6) @(posedge clk); rst<=1'b0;
    while (cyc<MAX_CYCLES && !(done_r && tr_trace==0)) @(posedge clk);
    $display("== PTRACE DONE (b=%0b r=%0b) ==", done_b, done_r);
    $finish;
  end
  initial begin #(64'd4000000000); $display("HARD TIMEOUT"); $finish; end
endmodule
